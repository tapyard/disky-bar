import AppKit
import DiskyKit
import SwiftUI

/// The Settings window (R7): the disks, scanning, disky, the menu bar, low space, cleanup categories
/// and starting at login.
struct SettingsView: View {
    let model: AppModel
    @State private var snapshotBytes: UInt64 = 0

    var body: some View {
        Form {
            disksSection
            scanningSection
            diskySection
            menuBarSection
            lowSpaceSection
            cleanupSection
            systemSection
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 680)
        .onAppear { model.refreshDisks() }
        .task { snapshotBytes = await model.snapshotFolderBytes() }
    }

    // MARK: - Disks

    private var disksSection: some View {
        Section {
            ForEach(model.entries) { entry in DiskRow(model: model, entry: entry) }
        } header: {
            Text("Disks")
        } footer: {
            Text("The menu bar shows the watched disks in this order, left to right. A new disk starts off.")
        }
    }

    // MARK: - Scanning

    private var scanningSection: some View {
        Section("Scanning") {
            Picker("Periodic scans", selection: model.binding(\.schedule)) {
                Text("Off").tag(ScanSchedule.off)
                Text("Daily").tag(ScanSchedule.daily)
                Text("Weekly").tag(ScanSchedule.weekly)
            }
            Toggle("Only on the power adapter", isOn: model.binding(\.onlyOnPower))
            Toggle("Size on disk (not logical size)", isOn: model.binding(\.physical))
            Stepper(value: model.binding(\.keepLastScans), in: 2...10) {
                Text("Keep the last \(model.settings.keepLastScans) scans per folder")
            }
            LabeledContent("Stored scans") {
                HStack {
                    Text(Format.bytes(snapshotBytes))
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.snapshotFolder]) }
                }
            }
        }
    }

    // MARK: - disky

    private var diskySection: some View {
        Section {
            LabeledContent("Status") {
                switch model.diskyState {
                case .locating: Text("Looking for disky…").foregroundStyle(.secondary)
                case .ready(let binary):
                    Text("\(binary.url.path) (\(binary.version))").foregroundStyle(.secondary).textSelection(.enabled)
                case .unavailable(let error): Text(error.title).foregroundStyle(.red)
                }
            }
            if case .unavailable(let error) = model.diskyState, !error.detail.isEmpty {
                Text(error.detail).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Choose…", action: chooseDisky)
                Button("Detect again", action: model.redetectDisky)
                if let saved = model.settings.diskyPath {
                    Text(saved).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        } header: {
            Text("disky")
        }
    }

    private func chooseDisky() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose the disky binary")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.updateSettings { $0.diskyPath = url.path }
    }

    // MARK: - Menu bar

    private var menuBarSection: some View {
        Section {
            StatusItemStyleSection(model: model)
            Toggle("Show disks that are not connected", isOn: model.binding(\.showDisconnectedDisks))
        } header: {
            Text("Menu bar")
        } footer: {
            Text("The style applies to every disk's item. The previews show your watched disks as they are now; the width is the first item's.")
        }
    }

    // MARK: - Low space

    private var lowSpaceSection: some View {
        Section {
            ThresholdRow(title: "Warning below", percent: model.binding(\.thresholds.warnFreePercent),
                         bytes: model.binding(\.thresholds.warnFreeBytes))
            ThresholdRow(title: "Critical below", percent: model.binding(\.thresholds.criticalFreePercent),
                         bytes: model.binding(\.thresholds.criticalFreeBytes))
        } header: {
            Text("Low space")
        } footer: {
            Text("Whichever is reached first. One notification when a disk crosses a threshold; the bar turns orange, then red.")
        }
    }

    // MARK: - Cleanup

    private static let categories = ["node_modules", "target", "pycache", "next", "venv", "gradle", "pytest", "dist", "build"]
    private static let mayHoldSources: Set<String> = ["dist", "build"]

    private var cleanupSection: some View {
        Section {
            ForEach(Self.categories, id: \.self) { name in
                Toggle(isOn: Binding(
                    get: { model.settings.cleanupCategories.contains(name) },
                    set: { on in model.updateSettings { if on { $0.cleanupCategories.insert(name) } else { $0.cleanupCategories.remove(name) } } }
                )) {
                    HStack {
                        Text(verbatim: name)
                        if Self.mayHoldSources.contains(name) {
                            Text("may contain sources").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
        } header: {
            Text("Cleanup candidates")
        } footer: {
            Text("What the Cleanup tab looks for. Nothing is removed without a confirmation.")
        }
    }

    // MARK: - System

    private var systemSection: some View {
        Section("System") {
            Toggle("Open at login", isOn: Binding(
                get: { model.loginItemIsEligible && model.settings.launchAtLogin },
                set: { on in model.updateSettings { $0.launchAtLogin = on } }))
                .disabled(!model.loginItemIsEligible)
            if !model.loginItemIsEligible {
                Text("DiskyBar can open at login only when it is in /Applications or ~/Applications. This copy is somewhere else.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if model.loginItemStatus == .requiresApproval {
                Text("Allow DiskyBar in System Settings › General › Login Items.").font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.loginItemError { Text(error).font(.caption).foregroundStyle(.red) }
            LabeledContent("Full Disk Access") {
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Text("Without it, disky skips protected folders (Mail, Photos, other apps' data) and the scans are smaller than the disk's used space.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct DiskRow: View {
    let model: AppModel
    let entry: DiskEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Watch", isOn: Binding(get: { entry.setting.isWatched }, set: { on in model.updateDisk(key: entry.key) { $0.isWatched = on } }))
                    .labelsHidden()
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name).fontWeight(.medium)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Name", text: Binding(get: { entry.setting.shortName }, set: { name in model.updateDisk(key: entry.key) { $0.shortName = name } }))
                    .labelsHidden()
                    .frame(width: 70)
                    .textFieldStyle(.roundedBorder)
                    .help(Text("The short name above the free space in the menu bar"))
                Button { model.moveDisk(key: entry.key, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(model.entries.first?.key == entry.key)
                Button { model.moveDisk(key: entry.key, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(model.entries.last?.key == entry.key)
            }
            if entry.setting.isWatched { roots }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        guard let disk = entry.disk else { return String(localized: "not connected") }
        let kind = disk.isInternal ? String(localized: "Internal") : String(localized: "External")
        return "\(kind) · \(Format.bytes(disk.total))"
    }

    @ViewBuilder private var roots: some View {
        let current = model.scanRoots(for: entry)
        VStack(alignment: .leading, spacing: 3) {
            Text("Folders to scan").font(.caption).foregroundStyle(.secondary)
            ForEach(current, id: \.self) { root in
                HStack {
                    Text(Format.path(root)).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { setRoots(current.filter { $0 != root }) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                Button("Add folder…") { addRoot(to: current) }
                if entry.setting.scanRoots != nil {
                    Button("Use the defaults") { model.updateDisk(key: entry.key) { $0.scanRoots = nil } }
                }
            }
            if current.contains(where: { ["/", "/System/Volumes/Data"].contains($0.path) }) {
                Text("Scanning the whole disk is slow, makes a large snapshot and needs Full Disk Access.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.leading, 28)
    }

    private func setRoots(_ roots: [URL]) {
        model.updateDisk(key: entry.key) { $0.scanRoots = roots.map(\.path) }
    }

    private func addRoot(to current: [URL]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose the folders to scan")
        guard panel.runModal() == .OK else { return }
        let refused = model.addScanRoots(panel.urls, to: entry.key)
        guard !refused.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "These folders were not added")
        alert.informativeText = refused.map {
            String(localized: "\(Format.path($0.root)) overlaps \(Format.path($0.conflict)), which is already scanned on this disk.")
        }.joined(separator: "\n")
        alert.runModal()
    }
}

/// "Warning below [15] % or [30] GB of free space".
private struct ThresholdRow: View {
    let title: LocalizedStringKey
    @Binding var percent: Double
    @Binding var bytes: UInt64

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(Self.percentUnit, value: $percent, format: .number.precision(.fractionLength(0...1)))
                    .frame(width: 50).multilineTextAlignment(.trailing)
                Text(verbatim: Self.percentUnit)
                Text("or").foregroundStyle(.secondary)
                TextField(Self.gigabyteUnit, value: gigabytes, format: .number.precision(.fractionLength(0...1)))
                    .frame(width: 60).multilineTextAlignment(.trailing)
                Text(verbatim: Self.gigabyteUnit)
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private static let percentUnit: String = "%"
    private static let gigabyteUnit: String = "GB"

    private var gigabytes: Binding<Double> {
        Binding(get: { Double(bytes) / 1e9 }, set: { bytes = UInt64(max($0, 0) * 1e9) })
    }
}

/// The status item styles (R1b): six presets, narrowest to widest, each with a live preview drawn by the
/// real renderer, and Custom with its controls under them.
struct StatusItemStyleSection: View {
    let model: AppModel
    @Environment(\.colorScheme) private var scheme

    private var style: StatusItemStyle { model.settings.statusItemStyle }

    var body: some View {
        ForEach(StatusItemPreset.allCases, id: \.self) { preset in
            row(preset)
        }
        controls
    }

    /// The watched disks as they are now; a sample disk when none is.
    private var entries: [DiskEntry] {
        let visible = model.visibleEntries
        return visible.isEmpty ? [Self.sample] : Array(visible.prefix(3))
    }

    private static let sample: DiskEntry = {
        let volume = VolumeInfo(mountPoint: URL(fileURLWithPath: "/"), name: "Macintosh HD", uuid: nil, wholeDisk: "disk3",
                                total: 995_000_000_000, available: 545_000_000_000, isInternal: true, isBrowsable: true,
                                isStartup: true, format: "apfs")
        return DiskEntry(setting: DiskSetting(volumeUUIDs: [], shortName: "HD", isWatched: true),
                         disk: DiskInfo(id: "disk3", name: "Macintosh HD", volumes: [volume], total: 995_000_000_000,
                                        available: 545_000_000_000, isInternal: true, isStartup: true))
    }()

    private func preview(_ style: StatusItemStyle) -> (image: NSImage, width: Int) {
        let contents = entries.map {
            DiskGlyph.content(for: $0, level: model.levels[$0.key] ?? .ok, style: style, scale: 2)
        }
        let strip = DiskGlyphRenderer.strip(contents, dark: scheme == .dark)
        return (strip.image, Int(strip.widths.first ?? 0))
    }

    private func row(_ preset: StatusItemPreset) -> some View {
        var shown = style
        shown.select(preset)  // Custom keeps the current controls; a preset shows its own
        let (image, width) = preview(shown)
        let selected = style.preset == preset
        return Button {
            model.updateSettings { $0.statusItemStyle.select(preset) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(Self.title(preset)).frame(width: 90, alignment: .leading)
                Image(nsImage: image)
                Spacer(minLength: 4)
                Text("\(width) pt").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func title(_ preset: StatusItemPreset) -> LocalizedStringKey {
        switch preset {
        case .barOnly: "Bar only"
        case .numberOnly: "Number only"
        case .compact: "Compact"
        case .vorssaint: "Vorssaint"
        case .text: "Text"
        case .wide: "Wide"
        case .custom: "Custom"
        }
    }

    @ViewBuilder private var controls: some View {
        Toggle("Show bar", isOn: control(\.showBar))
        HStack {
            Text("Bar width: \(style.barWidth) pt")
            Slider(value: Binding(get: { Double(style.barWidth) }, set: { v in
                model.updateSettings { $0.statusItemStyle.customize { $0.barWidth = Int(v.rounded()) } }
            }), in: Double(StatusItemStyle.barWidthRange.lowerBound)...Double(StatusItemStyle.barWidthRange.upperBound), step: 1)
        }
        .disabled(!style.showBar)
        Picker("Name", selection: control(\.name)) {
            Text("None").tag(NamePlacement.none)
            Text("Above the value").tag(NamePlacement.above)
            Text("Vertical, left of the bar").tag(NamePlacement.verticalLeft)
            Text("Inline, left of the value").tag(NamePlacement.inlineLeft)
        }
        Picker("Value", selection: control(\.value)) {
            Text("None").tag(ValueFormat.none)
            Text("Number").tag(ValueFormat.number)
            Text("Number and unit").tag(ValueFormat.numberUnit)
            Text("Percent used").tag(ValueFormat.percentUsed)
        }
    }

    /// One control; changing it makes the style Custom, and the last visible component cannot be switched off.
    private func control<V>(_ keyPath: WritableKeyPath<StatusItemStyle.Controls, V>) -> Binding<V> {
        nonisolated(unsafe) let keyPath = keyPath
        return Binding(get: { StatusItemStyle.Controls(showBar: style.showBar, barWidth: style.barWidth, name: style.name, value: style.value)[keyPath: keyPath] },
                       set: { v in model.updateSettings { $0.statusItemStyle.customize { $0[keyPath: keyPath] = v } } })
    }
}

extension AppModel {
    /// A two-way binding to one setting; a change goes through `updateSettings` (saved, applied).
    func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        nonisolated(unsafe) let keyPath = keyPath
        return Binding(get: { self.settings[keyPath: keyPath] }, set: { value in self.updateSettings { $0[keyPath: keyPath] = value } })
    }
}
