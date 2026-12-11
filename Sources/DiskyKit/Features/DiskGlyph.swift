import Foundation

public enum LowSpaceLevel: Int, Sendable, Comparable {
    case ok, warning, critical
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// The bar's colour: neutral follows the menu bar (template image); the others are drawn coloured.
public enum GlyphTint: Sendable, Equatable { case neutral, orange, red }

/// Everything one status item shows, as plain values: the renderer draws exactly this, and the
/// 10 s refresh redraws an item only when its content differs from the last one drawn.
public struct GlyphContent: Equatable, Sendable {
    /// The disk's short name; empty when the style has no name.
    public var caption: String
    /// "545", "7.4", "545 GB" or "45%" per the style; empty when the style has no value.
    public var value: String
    /// Height of the bar's track and of its filled part, in device pixels (the redraw trigger:
    /// a change that moves no pixel does not redraw).
    public var barPixels: Int
    public var fillPixels: Int
    public var level: LowSpaceLevel
    /// The disk is not connected (shown only with "show disconnected disks").
    public var dimmed: Bool
    /// What is shown and how (R1b); a style change redraws every item.
    public var style: StatusItemStyle

    public init(caption: String, value: String, barPixels: Int, fillPixels: Int, level: LowSpaceLevel, dimmed: Bool,
                style: StatusItemStyle = StatusItemStyle()) {
        self.style = style
        self.caption = caption
        self.value = value
        self.barPixels = barPixels
        self.fillPixels = fillPixels
        self.level = level
        self.dimmed = dimmed
    }

    public var tint: GlyphTint {
        switch level {
        case .ok: .neutral
        case .warning: .orange
        case .critical: .red
        }
    }

    /// The value with every digit as "8": the digits of a monospaced-digit font are equally wide,
    /// so this string has the width of any value of the same length — the width the item reserves.
    public var widthTemplate: String { String(value.map { $0.isNumber ? "8" : $0 }) }
}

/// The status item's pure geometry and text (R1). The AppKit drawing lives in the app target.
public enum DiskGlyph {
    /// The bar's height in points (its width is the style's, 2…8).
    public static let barHeight = 14.0

    /// Free space in GB = 10^9 bytes like Finder, without the unit: below 10 GB one decimal (`7.4`), from
    /// 10 GB an integer (`545`), never TB. Always rounded down, so the text never claims more free space
    /// than there is.
    public static func freeNumber(_ bytes: UInt64, locale: Locale = .current) -> String {
        let tenths = bytes / 100_000_000
        if tenths < 100 {
            return (Double(tenths) / 10).formatted(.number.precision(.fractionLength(1)).grouping(.never).locale(locale))
        }
        return Int(tenths / 10).formatted(.number.grouping(.never).locale(locale))
    }

    /// `freeNumber` with the unit: `545 GB`, for the tooltip, the Overview and notifications.
    public static func freeText(_ bytes: UInt64, locale: Locale = .current) -> String {
        freeNumber(bytes, locale: locale) + " GB"
    }

    /// Floor of the used share in whole percent, from raw bytes (R8).
    public static func percentUsed(total: UInt64, available: UInt64) -> Int {
        guard total > 0 else { return 0 }
        return Int((total - min(available, total)) * 100 / total)
    }

    /// Filled pixels of the bar: the used share, rounded; at least one pixel when anything is used.
    public static func fillPixels(total: UInt64, available: UInt64, barPixels: Int) -> Int {
        guard total > 0, barPixels > 0 else { return 0 }
        let used = total - min(available, total)
        guard used > 0 else { return 0 }
        return min(barPixels, max(1, Int((Double(used) / Double(total) * Double(barPixels)).rounded())))
    }

    public static func content(for entry: DiskEntry, level: LowSpaceLevel, style: StatusItemStyle,
                               scale: Double, locale: Locale = .current) -> GlyphContent {
        let barPixels = Int((barHeight * scale).rounded())
        let caption = style.name == .none ? "" : entry.setting.shortName
        guard let disk = entry.disk else {
            return GlyphContent(caption: caption, value: style.value == .none ? "" : "–", barPixels: barPixels,
                                fillPixels: 0, level: .ok, dimmed: true, style: style)
        }
        let value: String
        switch style.value {
        case .none: value = ""
        case .number: value = freeNumber(disk.available, locale: locale)
        case .numberUnit: value = freeText(disk.available, locale: locale)
        case .percentUsed: value = "\(percentUsed(total: disk.total, available: disk.available))%"
        }
        return GlyphContent(
            caption: caption, value: value, barPixels: barPixels,
            fillPixels: style.showBar ? fillPixels(total: disk.total, available: disk.available, barPixels: barPixels) : 0,
            level: level, dimmed: false, style: style)
    }

    /// The item's tooltip, where the unit and the details the narrow item leaves out are:
    /// `HD — 545 GB free of 995 GB (45 % used)`.
    public static func tooltip(for entry: DiskEntry, locale: Locale = .current) -> String {
        guard let disk = entry.disk else {
            return String(localized: "\(entry.setting.shortName) — not connected")
        }
        let used = percentUsed(total: disk.total, available: disk.available)
        return String(localized: "\(entry.setting.shortName) — \(freeText(disk.available, locale: locale)) free of \(freeText(disk.total, locale: locale)) (\(used) % used)")
    }

    /// VoiceOver reads the same text as the tooltip: one source, so the two cannot drift apart.
    public static func accessibilityLabel(for entry: DiskEntry, locale: Locale = .current) -> String {
        tooltip(for: entry, locale: locale)
    }
}

/// Remembers what each status item last drew so a refresh redraws only the items that changed.
public struct GlyphTracker: Sendable {
    private var drawn: [String: GlyphContent] = [:]

    public init() {}

    /// The keys whose content is new or different; forgets keys that are gone.
    public mutating func changed(_ contents: [String: GlyphContent]) -> [String] {
        let changed = contents.filter { drawn[$0.key] != $0.value }.map(\.key)
        drawn = contents
        return changed
    }
}
