import SwiftUI

/// The popover's look, after the reference screenshot: a dark panel, one rounded card whose
/// sub-sections are separated by hairlines, gray sub-titles, an orange accent.
enum Theme {
    static let accent = Color(red: 0.95, green: 0.55, blue: 0.16)
    static let critical = Color(red: 0.95, green: 0.27, blue: 0.24)
    static let card = Color.white.opacity(0.055)
    static let chip = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.10)
    static let subtitle = Color.white.opacity(0.42)
    static let secondary = Color.white.opacity(0.55)
    static let panelWidth: CGFloat = 335
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// A gray sub-title and its content, one sub-section of the card.
struct SubSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.subtitle)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 14)
    }
}

struct GrayButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(configuration.isPressed ? 0.20 : prominent ? 0.16 : 0.10)))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// The usage bar: an orange fill on a dark track.
struct UsageBar: View {
    let fraction: Double
    var tint: Color = Theme.accent

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(tint).frame(width: max(fraction > 0 ? 6 : 0, proxy.size.width * fraction))
            }
        }
        .frame(height: 8)
    }
}

enum Format {
    static func bytes(_ value: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .decimal
        formatter.allowsNonnumericFormatting = false  // "0 KB", not "Zero KB"
        return formatter.string(fromByteCount: Int64(clamping: value))
    }

    static func count(_ value: UInt64) -> String {
        value.formatted(.number.notation(.compactName))
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func duration(seconds: Int64) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : seconds >= 60 ? [.minute, .second] : [.second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: TimeInterval(seconds)) ?? ""
    }

    /// `~/dev` instead of `/Users/me/dev`.
    static func path(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

extension Format {
    /// `+1.2 GB` / `−300 MB`.
    static func signedBytes(_ value: Int64) -> String {
        (value < 0 ? "−" : "+") + bytes(UInt64(value.magnitude))
    }
}
