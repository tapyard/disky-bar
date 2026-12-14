import Foundation

public struct AppNotification: Equatable, Sendable {
    /// A repeat with the same id replaces the earlier banner.
    public let id: String
    public let title: String
    public let body: String
    /// The disk whose popover a click opens.
    public let diskKey: String?
    /// The tab the popover opens on; Overview when nil.
    public let tab: PopoverTab?

    public init(id: String, title: String, body: String, diskKey: String?, tab: PopoverTab? = nil) {
        self.tab = tab
        self.id = id
        self.title = title
        self.body = body
        self.diskKey = diskKey
    }
}

@MainActor
public protocol Notifying: AnyObject {
    func post(_ notification: AppNotification)
}

/// The popover's tabs in the tab bar's order. Tabs 2–6 are filled in by T4.
public enum PopoverTab: String, CaseIterable, Sendable {
    case overview, search, folders, files, types, growth, cleanup

    public var symbol: String {
        switch self {
        case .overview: "internaldrive"
        case .search: "magnifyingglass"
        case .folders: "folder"
        case .files: "doc"
        case .types: "square.grid.2x2"
        case .growth: "chart.line.uptrend.xyaxis"
        case .cleanup: "sparkles"
        }
    }
}

/// The status items and their popover as `AppModel` sees them.
@MainActor
public protocol StatusItemHosting: AnyObject {
    func closePanel()
    /// Shows the popover anchored to the item of `diskKey` (the first item when nil or unknown).
    func revealPanel(diskKey: String?)
    var isPanelShown: Bool { get }
}
