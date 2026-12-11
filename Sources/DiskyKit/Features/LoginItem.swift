import Foundation
import ServiceManagement

public enum LoginItemStatus: Equatable, Sendable {
    case enabled, notRegistered
    /// Registered, but the person must allow it in System Settings › Login Items.
    case requiresApproval
    case notFound
}

public protocol LoginItemControlling: Sendable {
    func status() -> LoginItemStatus
    func register() throws
    func unregister() throws
}

public struct MainAppLoginItem: LoginItemControlling {
    public init() {}

    public func status() -> LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        case .notRegistered: .notRegistered
        @unknown default: .notRegistered
        }
    }

    public func register() throws { try SMAppService.mainApp.register() }
    public func unregister() throws { try SMAppService.mainApp.unregister() }
}

public enum LoginItemPolicy {
    /// The app registers itself only from `/Applications` or `~/Applications`, never from a build
    /// folder (a registration would point at a throwaway copy). Symlinks are resolved first: a link
    /// in `/Applications` that points into a build folder is not an installed copy.
    public static func isEligible(appURL: URL, home: URL) -> Bool {
        let path = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix("/Applications/")
            || path.hasPrefix(home.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent("Applications").path + "/")
    }
}
