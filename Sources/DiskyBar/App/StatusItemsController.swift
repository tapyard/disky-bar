import AppKit
import DiskyKit
import Observation
import SwiftUI

// The status-item mechanics are the reference app's `StatusItemController`, generalised from one
// item to N items sharing one popover. Kept: `.applicationDefined`, the three dismissal paths,
// re-anchoring on the next turn and on the button window's notifications, closing on another
// display, the highlight cleared on every close path, the height cap, both mouse buttons.
// Added: one item per watched disk, the popover anchored to the item that was clicked, and a click
// on another item moving the popover there instead of closing it.

@MainActor
final class StatusItemsController: NSObject, StatusItemHosting, NSPopoverDelegate {
    private final class Item {
        let key: String
        let statusItem: NSStatusItem
        var content: GlyphContent?
        var appearanceObservation: NSKeyValueObservation?
        init(key: String, statusItem: NSStatusItem) {
            self.key = key
            self.statusItem = statusItem
        }
    }

    private let model: AppModel
    private let popover = NSPopover()
    private let hostingController: NSHostingController<AnyView>
    private var items: [Item] = []
    private var anchor: Item?
    private var tracker = GlyphTracker()
    private var showCount = 0
    /// When the popover last closed, to tell a genuine reopen from the mouse-up half of the click
    /// that just closed it (`StatusItemToggle`).
    private var lastClosedAt: Date?
    private var outsideClickMonitor: Any?
    private var localEventMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var buttonWindowObservers: [NSObjectProtocol] = []
    private var anchoredScreen: NSScreen?

    var isPanelShown: Bool { popover.isShown }

    init(model: AppModel) {
        self.model = model
        hostingController = NSHostingController(rootView: AnyView(EmptyView()))
        super.init()
        hostingController.sizingOptions = .preferredContentSize
        // Not `.transient`: activating the app to make the panel key brings an open window of ours
        // (Settings) forward, and a transient popover took that key change for a dismissal.
        // Dismissal is ours: a click elsewhere, Escape, the app losing focus.
        popover.behavior = .applicationDefined
        popover.appearance = NSAppearance(named: .vibrantDark)
        popover.contentViewController = hostingController
        popover.delegate = self
        observe()
    }

    // MARK: - The items

    /// Follows the model through Observation: each change re-reads what is shown, and only an item
    /// whose content changed is redrawn.
    private func observe() {
        withObservationTracking {
            sync()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func sync() {
        let entries = model.visibleEntries
        if entries.map(\.key) != items.map(\.key) { rebuildItems(keys: entries.map(\.key)) }
        let scale = Double(NSScreen.main?.backingScaleFactor ?? 2)
        var contents: [String: GlyphContent] = [:]
        for entry in entries {
            contents[entry.key] = DiskGlyph.content(
                for: entry, level: model.levels[entry.key] ?? .ok, style: model.settings.statusItemStyle, scale: scale)
        }
        for key in tracker.changed(contents) {
            guard let item = items.first(where: { $0.key == key }) else { continue }
            item.content = contents[key]
            draw(item)
        }
        // The tooltip carries what the narrow item leaves out (the unit, the total, the percentage); it is
        // cheap, so it follows every refresh rather than only a redraw.
        for entry in entries {
            guard let button = items.first(where: { $0.key == entry.key })?.statusItem.button else { continue }
            button.toolTip = DiskGlyph.tooltip(for: entry)
            button.setAccessibilityLabel(DiskGlyph.accessibilityLabel(for: entry))
        }
    }

    /// The list order is the left-to-right order; the system puts a new item left of the older ones.
    private func rebuildItems(keys: [String]) {
        if let anchor, !keys.contains(anchor.key) { closePanel() }
        items.forEach { NSStatusBar.system.removeStatusItem($0.statusItem) }
        tracker = GlyphTracker()
        items = keys.reversed().map { key in
            let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let item = Item(key: key, statusItem: statusItem)
            if let button = statusItem.button {
                button.target = self
                button.action = #selector(clicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleNone
                // A coloured image is drawn with the menu bar's appearance, so it is drawn again when that changes.
                item.appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                    Task { @MainActor in
                        if let self, let item = self.items.first(where: { $0.key == key }) { self.draw(item) }
                    }
                }
            }
            return item
        }.reversed()
        anchor = anchor.flatMap { old in items.first { $0.key == old.key } }
    }

    private func draw(_ item: Item) {
        guard let button = item.statusItem.button, let content = item.content else { return }
        let image = DiskGlyphRenderer.image(for: content, appearance: button.effectiveAppearance)
        button.image = image
        // The item is exactly as wide as its image: no system padding around it.
        item.statusItem.length = image.size.width + DiskGlyphRenderer.itemPadding
        button.alphaValue = content.dimmed ? 0.4 : 1
    }

    // MARK: - Toggling

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let item = items.first(where: { $0.statusItem.button === sender }) else { return }
        switch StatusItemToggle.decide(isShown: isPanelShown && anchor === item, lastClosedAt: lastClosedAt, now: Date()) {
        case .close: closePanel()
        case .show: showPanel(at: item)
        case .ignore: break
        }
    }

    func closePanel() {
        guard isPanelShown else { return }
        popover.performClose(nil)
        lastClosedAt = Date()
        items.forEach { $0.statusItem.button?.highlight(false) }
    }

    func revealPanel(diskKey: String?) {
        guard let item = items.first(where: { $0.key == diskKey }) ?? items.first else { return }
        if isPanelShown, anchor === item { return }
        showPanel(at: item)
    }

    private func showPanel(at item: Item) {
        guard let button = item.statusItem.button else { return }
        anchor?.statusItem.button?.highlight(false)
        anchor = item
        model.select(diskKey: item.key)
        showCount += 1
        // The identity changes per show, so SwiftUI builds the panel fresh (fresh `@State`).
        hostingController.rootView = AnyView(
            PopoverView(model: model, maxHeight: maxPanelHeight(for: button)).id(showCount))
        // Showing an already shown popover moves it: this is also how a click on another item re-anchors it.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        button.highlight(true)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        installOutsideClickMonitor()
        followButtonWindow(of: button)
        // Clicking the menu bar of another display moves the status item's window there during this
        // very click; a pass on the next turn finds the popover where the button now is, and puts
        // back what a re-show may have torn down.
        anchoredScreen = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPanelShown, self.anchor === item, let button = item.statusItem.button else { return }
            self.reanchor()
            button.highlight(true)
            self.installOutsideClickMonitor()
            self.followButtonWindow(of: button)
            self.anchoredScreen = button.window?.screen
        }
    }

    private func reanchor() {
        guard isPanelShown, let button = anchor?.statusItem.button else { return }
        popover.animates = false
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.animates = true
    }

    private func followButtonWindow(of button: NSStatusBarButton) {
        stopFollowingButtonWindow()
        guard let window = button.window else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            buttonWindowObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.buttonWindowMoved() }
            })
        }
    }

    /// A move on the same display keeps the panel and re-anchors it; a move to another display means
    /// the menu bar there was clicked, and the panel closes rather than jumping across.
    private func buttonWindowMoved() {
        guard let anchoredScreen else { return }
        if let screen = anchor?.statusItem.button?.window?.screen, screen != anchoredScreen {
            closePanel()
        } else {
            reanchor()
        }
    }

    private func stopFollowingButtonWindow() {
        buttonWindowObservers.forEach(NotificationCenter.default.removeObserver)
        buttonWindowObservers = []
    }

    /// Every way the panel is dismissed besides its own commands. A global monitor sees clicks sent to
    /// other apps; a local one sees clicks in our own windows (the status items' windows excluded —
    /// their click is the toggle) and Escape.
    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            nonisolated(unsafe) let event = event
            nonisolated(unsafe) var result: NSEvent? = event
            MainActor.assumeIsolated { result = self?.handleLocal(event) ?? event }
            return result
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }
    }

    private func handleLocal(_ event: NSEvent) -> NSEvent? {
        guard isPanelShown else { return event }
        let panelWindow = popover.contentViewController?.view.window
        if event.type == .keyDown {
            guard event.keyCode == 53, event.window === panelWindow else { return event }
            closePanel()
            return nil
        }
        let onAnItem = items.contains { $0.statusItem.button?.window === event.window }
        if event.window !== panelWindow, !onAnItem { closePanel() }
        return event
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        if let localEventMonitor { NSEvent.removeMonitor(localEventMonitor) }
        localEventMonitor = nil
        if let resignActiveObserver { NotificationCenter.default.removeObserver(resignActiveObserver) }
        resignActiveObserver = nil
    }

    /// Caps the panel on the anchor's own screen, leaving the popover's arrow and margins their room.
    private func maxPanelHeight(for button: NSStatusBarButton) -> CGFloat {
        guard let visibleHeight = (button.window?.screen ?? NSScreen.main)?.visibleFrame.height else {
            return .greatestFiniteMagnitude
        }
        return max(0, visibleHeight - 40)
    }

    // MARK: - NSPopoverDelegate

    func popoverWillClose(_ notification: Notification) {
        items.forEach { $0.statusItem.button?.highlight(false) }
        // Stop here, not on didClose: `isShown` stays true through the close animation, and a window
        // opened by a panel command can move the item in that time.
        stopFollowingButtonWindow()
        removeOutsideClickMonitor()
        anchoredScreen = nil
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
        stopFollowingButtonWindow()
        anchoredScreen = nil
        lastClosedAt = Date()
        items.forEach { $0.statusItem.button?.highlight(false) }
    }
}
