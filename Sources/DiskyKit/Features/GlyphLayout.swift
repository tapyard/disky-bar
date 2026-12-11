import Foundation

/// The fonts of a status item's text, by role. Their metrics come from AppKit in the app and from a
/// fake in tests, so the layout rules below are tested without a screen.
public enum GlyphFont: Equatable, Sendable {
    /// The short name above the value (7 pt).
    case caption
    /// The free space, condensed bold with tabular digits (11 pt).
    case value
    /// The short name on the value's line (9 pt).
    case inlineName
    /// The short name when there is nothing else to say next to it (10 pt).
    case soloName
    /// A letter of the vertical name, at this point size.
    case vertical(Double)
}

public protocol GlyphTextMetrics {
    func width(_ text: String, _ font: GlyphFont) -> Double
}

/// Where each component of a status item goes (R1b): `[vertical name] [bar] [text]`, left to right.
/// Pure geometry; the renderer only paints it.
public struct GlyphLayout: Equatable, Sendable {
    public struct Vertical: Equatable, Sendable {
        public let x: Double
        public let width: Double
        /// 1…4 letters, uppercased, drawn one under another.
        public let letters: [String]
        /// Distance between two letters' centres.
        public let pitch: Double
        public let fontSize: Double
        public var totalHeight: Double { pitch * Double(letters.count) }
    }

    public enum Content: Equatable, Sendable {
        /// The name over the value.
        case twoLine(name: String, value: String)
        /// The name, then the value, on one line.
        case inline(name: String, value: String)
        case value(String)
        case name(String)
    }

    public struct Text: Equatable, Sendable {
        public let x: Double
        public let width: Double
        public let content: Content
    }

    public static let height = 22.0
    /// Between two components.
    public static let gap = 2.0
    /// Room for the names of 1…4 letters: the stack never exceeds this, whatever the letter count.
    public static let verticalBudget = 20.0
    public static let maxVerticalPitch = 7.0

    public let width: Double
    public let barX: Double?
    public let barWidth: Double
    public let vertical: Vertical?
    public let text: Text?

    /// The letters of the vertical name and their pitch and size: tiny (up to 7 pt apart) for 1–3 letters,
    /// shrunk for 4 so the stack fits the menu bar height and is never clipped. A longer name is cut to 4 letters.
    public static func verticalName(_ name: String) -> (letters: [String], pitch: Double, fontSize: Double) {
        let letters = name.uppercased().prefix(4).map(String.init)
        let pitch = min(maxVerticalPitch, verticalBudget / Double(max(letters.count, 1)))
        return (letters, pitch, (pitch * 0.95 * 100).rounded() / 100)
    }

    public static func make(_ content: GlyphContent, metrics: any GlyphTextMetrics) -> GlyphLayout {
        let style = content.style
        let name = content.caption, value = content.value
        var x = 0.0
        func advance(_ w: Double) -> Double { defer { x += w + gap }; return x }

        var vertical: Vertical?
        if style.name == .verticalLeft, !name.isEmpty {
            let v = verticalName(name)
            let w = v.letters.map { ceil(metrics.width($0, .vertical(v.fontSize))) }.max() ?? 0
            vertical = Vertical(x: advance(w), width: w, letters: v.letters, pitch: v.pitch, fontSize: v.fontSize)
        }
        let barWidth = Double(style.barWidth)
        let barX = style.showBar ? advance(barWidth) : nil

        var text: Text?
        let template = content.widthTemplate
        func w(_ t: String, _ f: GlyphFont) -> Double { ceil(metrics.width(t, f)) }
        if !value.isEmpty {
            switch (style.name, name.isEmpty) {
            case (.above, false):
                let tw = max(w(template, .value), w(name, .caption))
                text = Text(x: advance(tw), width: tw, content: .twoLine(name: name, value: value))
            case (.inlineLeft, false):
                let tw = w(name, .inlineName) + gap + w(template, .value)
                text = Text(x: advance(tw), width: tw, content: .inline(name: name, value: value))
            default:
                let tw = w(template, .value)
                text = Text(x: advance(tw), width: tw, content: .value(value))
            }
        } else if !name.isEmpty, style.name == .above || style.name == .inlineLeft {
            let tw = w(name, .soloName)
            text = Text(x: advance(tw), width: tw, content: .name(name))
        }
        // `advance` leaves a trailing gap after the last component.
        return GlyphLayout(width: max(x - gap, 0), barX: barX, barWidth: barWidth, vertical: vertical, text: text)
    }
}
