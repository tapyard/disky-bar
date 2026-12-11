import Foundation

/// Debug-only launch hooks for a controlled run. A Release build never reads them: the names
/// are compiled in under `#if DEBUG` only, and `scripts/macos.sh app` fails if a Release
/// binary holds one.
public struct LaunchOptions: Equatable, Sendable {
    /// `DISKYBAR_DEFAULTS_SUITE`: a UserDefaults suite instead of the standard one.
    public var defaultsSuite: String?
    /// `DISKYBAR_STORE`: the snapshot store's base folder.
    public var storePath: String?
    /// `DISKYBAR_TEST_OPEN_POPOVER`: opens the popover of the n-th status item (1-based) at launch.
    public var openPopoverItem: Int?
    /// `DISKYBAR_SKIP_LOGIN_ITEM=1`: never touches `SMAppService`.
    public var skipLoginItem: Bool

    /// The status button's window is not laid out right after launch; one second later it is.
    public static let openPopoverDelay: Duration = .seconds(1)

    public init(defaultsSuite: String? = nil, storePath: String? = nil, openPopoverItem: Int? = nil,
                skipLoginItem: Bool = false) {
        self.defaultsSuite = defaultsSuite
        self.storePath = storePath
        self.openPopoverItem = openPopoverItem
        self.skipLoginItem = skipLoginItem
    }

    public init(environment: [String: String]) {
        #if DEBUG
        defaultsSuite = environment["DISKYBAR_DEFAULTS_SUITE"]
        storePath = environment["DISKYBAR_STORE"]
        openPopoverItem = environment["DISKYBAR_TEST_OPEN_POPOVER"].flatMap { Int($0) }
        skipLoginItem = environment["DISKYBAR_SKIP_LOGIN_ITEM"] == "1"
        #else
        self.init()
        #endif
    }
}
