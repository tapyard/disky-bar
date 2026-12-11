import Foundation

/// `AppSettings` as JSON in UserDefaults.
public struct SettingsStore {
    static let key = "settings.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    /// nil on the first launch, or when the saved value cannot be read (then the defaults apply).
    public func load() -> AppSettings? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
    }

    public func save(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
    }
}
