import Foundation

/// Where the disk's short name goes in a status item.
public enum NamePlacement: String, Codable, Sendable, CaseIterable {
    case none
    /// A small caption above the value (two lines).
    case above
    /// Left of the bar, one letter under another (Vorssaint's `C`/`P`/`U` look).
    case verticalLeft
    /// On the value's line, left of it: `HD 545`.
    case inlineLeft
}

/// What the item's text says about the free space.
public enum ValueFormat: String, Codable, Sendable, CaseIterable {
    case none
    /// `545`, `7.4` (GB, 10^9, rounded down).
    case number
    /// `545 GB`.
    case numberUnit
    /// `45%`.
    case percentUsed
}

public enum StatusItemPreset: String, Codable, Sendable, CaseIterable {
    /// The six presets, narrowest to widest, then the person's own combination.
    case barOnly, numberOnly, compact, vorssaint, text, wide, custom

    public static var presets: [StatusItemPreset] { allCases.filter { $0 != .custom } }
}

/// How every disk's status item looks (R1b): one global style. The components are the bar, the name
/// and the value; at least one is always visible.
public struct StatusItemStyle: Codable, Sendable, Equatable {
    public static let barWidthRange = 2...8

    public private(set) var preset: StatusItemPreset
    public private(set) var showBar: Bool
    /// Points, 2…8.
    public private(set) var barWidth: Int
    public private(set) var name: NamePlacement
    public private(set) var value: ValueFormat

    /// The default style: Compact.
    public init() { self = Self.make(.compact) }

    private init(_ preset: StatusItemPreset, bar: Bool, width: Int = 3, name: NamePlacement, value: ValueFormat) {
        self.preset = preset
        showBar = bar
        barWidth = width
        self.name = name
        self.value = value
    }

    /// A preset's components (`.custom` is the default style's, as a starting point).
    public static func make(_ preset: StatusItemPreset) -> StatusItemStyle {
        switch preset {
        case .barOnly: StatusItemStyle(.barOnly, bar: true, name: .none, value: .none)
        case .numberOnly: StatusItemStyle(.numberOnly, bar: false, name: .none, value: .number)
        case .compact: StatusItemStyle(.compact, bar: true, name: .above, value: .number)
        case .vorssaint: StatusItemStyle(.vorssaint, bar: true, name: .verticalLeft, value: .number)
        case .text: StatusItemStyle(.text, bar: false, name: .above, value: .numberUnit)
        case .wide: StatusItemStyle(.wide, bar: true, width: 5, name: .inlineLeft, value: .numberUnit)
        case .custom: StatusItemStyle(.custom, bar: true, name: .above, value: .number)
        }
    }

    /// Choosing a preset sets every control to it.
    public mutating func select(_ preset: StatusItemPreset) {
        if preset == .custom { self.preset = .custom } else { self = Self.make(preset) }
    }

    /// Changing any control makes the style Custom (whatever it was), within the allowed range and with at
    /// least one visible component.
    public mutating func customize(_ change: (inout Controls) -> Void) {
        var controls = Controls(showBar: showBar, barWidth: barWidth, name: name, value: value)
        change(&controls)
        self = Self.custom(controls)
    }

    /// The four controls, the way Settings edits them.
    public struct Controls: Sendable, Equatable {
        public var showBar: Bool
        public var barWidth: Int
        public var name: NamePlacement
        public var value: ValueFormat

        public init(showBar: Bool, barWidth: Int, name: NamePlacement, value: ValueFormat) {
            self.showBar = showBar
            self.barWidth = barWidth
            self.name = name
            self.value = value
        }
    }

    static func custom(_ c: Controls) -> StatusItemStyle {
        var s = StatusItemStyle(.custom, bar: c.showBar, width: min(max(c.barWidth, Self.barWidthRange.lowerBound), Self.barWidthRange.upperBound),
                                name: c.name, value: c.value)
        // Nothing visible is not a style: the bar comes back.
        if !s.showBar && s.name == .none && s.value == .none { s.showBar = true }
        return s
    }

    /// Always at least one visible component.
    public var isVisible: Bool { showBar || name != .none || value != .none }

    // MARK: - Codable (tolerant: a missing or unknown field takes the default)

    enum CodingKeys: String, CodingKey { case preset, showBar, barWidth, name, value }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StatusItemStyle()
        let controls = Controls(
            showBar: (try? c.decodeIfPresent(Bool.self, forKey: .showBar)) ?? d.showBar,
            barWidth: (try? c.decodeIfPresent(Int.self, forKey: .barWidth)) ?? d.barWidth,
            name: (try? c.decodeIfPresent(NamePlacement.self, forKey: .name)) ?? d.name,
            value: (try? c.decodeIfPresent(ValueFormat.self, forKey: .value)) ?? d.value)
        var style = Self.custom(controls)
        // A preset is kept only if the controls are still exactly its own (a hand-edited file stays Custom).
        if let preset = (try? c.decodeIfPresent(StatusItemPreset.self, forKey: .preset)) ?? nil, preset != .custom,
           Self.make(preset).controls == style.controls {
            style = Self.make(preset)
        }
        self = style
    }

    public var controls: Controls { Controls(showBar: showBar, barWidth: barWidth, name: name, value: value) }

    /// Migration of the old `menuBarText` setting: free GB → Compact, percent used → Compact with the
    /// percentage, none → Bar only.
    static func migrated(fromMenuBarText text: MenuBarText) -> StatusItemStyle {
        switch text {
        case .freeGB: .make(.compact)
        case .none: .make(.barOnly)
        case .percentUsed: .custom(Controls(showBar: true, barWidth: 3, name: .above, value: .percentUsed))
        }
    }
}
