import AppKit
import DiskyKit

/// Draws a status item from its `GlyphContent` (R1b): the layout — what goes where — is DiskyKit's
/// (`GlyphLayout`); this measures the text with the real fonts and paints it.
@MainActor
enum DiskGlyphRenderer {
    /// Added to the image width for the item's length. Zero: the item is as wide as its image. If a
    /// device shows the image clipped by the button's own insets, raise this (one place).
    static let itemPadding: CGFloat = 0
    static let height = CGFloat(GlyphLayout.height)

    /// Condensed width, with the tabular-digits feature (the condensed font alone has a narrow "1"), so a
    /// value keeps its width while its digits change.
    private nonisolated(unsafe) static let valueFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 11, weight: .bold, width: .condensed)
        let tabular = base.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]])
        return NSFont(descriptor: tabular, size: 11) ?? base
    }()

    private nonisolated static func font(_ role: GlyphFont) -> NSFont {
        switch role {
        case .caption: .systemFont(ofSize: 7, weight: .medium)
        case .value: valueFont
        case .inlineName: .systemFont(ofSize: 9, weight: .medium)
        case .soloName: .systemFont(ofSize: 10, weight: .semibold)
        case .vertical(let size): .systemFont(ofSize: CGFloat(size), weight: .semibold)
        }
    }

    private struct Metrics: GlyphTextMetrics {
        func width(_ text: String, _ role: GlyphFont) -> Double {
            Double((text as NSString).size(withAttributes: [.font: DiskGlyphRenderer.font(role)]).width)
        }
    }

    static func layout(for content: GlyphContent) -> GlyphLayout {
        GlyphLayout.make(content, metrics: Metrics())
    }

    /// The status item's image: a template (the menu bar recolours it) while neutral, else coloured.
    static func image(for content: GlyphContent, appearance: NSAppearance) -> NSImage {
        let layout = layout(for: content)
        let neutral = content.tint == .neutral
        // A template image is recoloured by the menu bar from its alpha alone: draw black. Otherwise
        // the text follows the menu bar's appearance, resolved now (the item redraws when it changes).
        var label = NSColor.black
        if !neutral {
            appearance.performAsCurrentDrawingAppearance { label = NSColor.labelColor.usingColorSpace(.sRGB) ?? .white }
        }
        let ink = label
        let image = NSImage(size: NSSize(width: layout.width, height: height), flipped: false) { _ in
            paint(content, layout, ink: ink, dx: 0, dy: 0)
            return true
        }
        image.isTemplate = neutral
        return image
    }

    /// A menu-bar-like strip with one item per content, for the Settings previews (not a template:
    /// the ink is chosen here). Returns the image and its items' widths.
    static func strip(_ contents: [GlyphContent], dark: Bool) -> (image: NSImage, widths: [Double]) {
        let layouts = contents.map(layout(for:))
        let margin: CGFloat = 8, spacing: CGFloat = 10, h: CGFloat = 26
        let total = layouts.reduce(margin * 2 - spacing) { $0 + CGFloat($1.width) + spacing }
        let ink: NSColor = dark ? .white : .black
        let image = NSImage(size: NSSize(width: max(total, 1), height: h), flipped: false) { rect in
            (dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.90, alpha: 1)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            var x = margin
            for (content, layout) in zip(contents, layouts) {
                paint(content, layout, ink: ink, dx: x, dy: (h - height) / 2)
                x += CGFloat(layout.width) + spacing
            }
            return true
        }
        return (image, layouts.map(\.width))
    }

    // MARK: - painting

    private static func paint(_ content: GlyphContent, _ layout: GlyphLayout, ink: NSColor, dx: CGFloat, dy: CGFloat) {
        let style = content.style
        let tint = tintColor(content.tint, ink: ink)
        // Without a bar the text carries the warning/critical colour.
        let textInk = !style.showBar && content.tint != .neutral ? tint : ink

        if let barX = layout.barX {
            let barHeight = CGFloat(DiskGlyph.barHeight), barWidth = CGFloat(layout.barWidth)
            let fillHeight = content.barPixels > 0 ? barHeight * CGFloat(content.fillPixels) / CGFloat(content.barPixels) : 0
            let rect = NSRect(x: dx + CGFloat(barX), y: dy + (height - barHeight) / 2, width: barWidth, height: barHeight)
            let capsule = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2)
            ink.withAlphaComponent(0.3).setFill()
            capsule.fill()
            NSGraphicsContext.saveGraphicsState()
            capsule.addClip()
            tint.setFill()
            NSRect(x: rect.minX, y: rect.minY, width: barWidth, height: fillHeight).fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        if let v = layout.vertical {
            let font = font(.vertical(v.fontSize))
            let top = height / 2 + CGFloat(v.totalHeight) / 2
            for (i, letter) in v.letters.enumerated() {
                let center = top - CGFloat(v.pitch) * (CGFloat(i) + 0.5)
                draw(letter, font, ink.withAlphaComponent(0.8), baseline: dy + center - font.capHeight / 2,
                     x: dx + CGFloat(v.x), width: CGFloat(v.width))
            }
        }

        guard let text = layout.text else { return }
        let x = dx + CGFloat(text.x), width = CGFloat(text.width)
        func single(_ font: NSFont) -> CGFloat { dy + (height - font.capHeight) / 2 }
        switch text.content {
        case .twoLine(let name, let value):
            draw(name, font(.caption), ink.withAlphaComponent(0.75), baseline: dy + 14.5, x: x, width: width)
            draw(value, valueFont, textInk, baseline: dy + 3, x: x, width: width)
        case .inline(let name, let value):
            let nameFont = font(.inlineName)
            let nameWidth = ceil((name as NSString).size(withAttributes: [.font: nameFont]).width)
            draw(name, nameFont, ink.withAlphaComponent(0.75), baseline: single(nameFont), x: x, width: nameWidth)
            let valueX = x + nameWidth + CGFloat(GlyphLayout.gap)
            draw(value, valueFont, textInk, baseline: single(valueFont), x: valueX, width: x + width - valueX)
        case .value(let value):
            draw(value, valueFont, textInk, baseline: single(valueFont), x: x, width: width)
        case .name(let name):
            let nameFont = font(.soloName)
            draw(name, nameFont, textInk, baseline: single(nameFont), x: x, width: width)
        }
    }

    private static func tintColor(_ tint: GlyphTint, ink: NSColor) -> NSColor {
        switch tint {
        case .neutral: ink
        case .orange: .systemOrange
        case .red: .systemRed
        }
    }

    /// Centred in `width`; `baseline` is where the glyphs sit, not the line box's bottom.
    private static func draw(_ text: String, _ font: NSFont, _ color: NSColor, baseline: CGFloat, x: CGFloat, width: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let w = (text as NSString).size(withAttributes: attributes).width
        (text as NSString).draw(at: NSPoint(x: x + (width - w) / 2, y: baseline + font.descender), withAttributes: attributes)
    }
}
