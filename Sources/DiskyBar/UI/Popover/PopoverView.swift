import AppKit
import DiskyKit
import SwiftUI

/// The popover: brand glyph, the tab bar, the section title, the scrolling card and the footer.
/// Tabs 2–6 and the Review sheet are in `UI/Tabs/`.
struct PopoverView: View {
    let model: AppModel
    let maxHeight: CGFloat

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            BrandGlyph().padding(.top, 12).padding(.bottom, 10)
            TabBar(selection: $model.selectedTab)
                .padding(.horizontal, 14)
            header
            // Only this region scrolls once the height cap is reached.
            ScrollView {
                content
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
            footer
        }
        .frame(width: Theme.panelWidth, alignment: .top)
        .frame(maxHeight: max(maxHeight, 0), alignment: .top)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack {
            Text(titleKey(model.selectedTab))
                .font(.system(size: 13, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(Color.white.opacity(0.7))
            Spacer()
            Button(action: openSettings) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondary)
            .help(Text("Settings"))
            .accessibilityLabel(Text("Settings"))
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var content: some View {
        if model.tabs.review.isOpen {
            ReviewView(review: model.tabs.review)
        } else {
            switch model.selectedTab {
            case .overview: OverviewView(model: model)
            case .search: SearchView(model: model)
            case .folders: FoldersView(model: model)
            case .files: FilesView(model: model)
            case .types: TypesView(model: model)
            case .growth: GrowthView(model: model)
            case .cleanup: CleanupView(model: model)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button(action: openSettings) {
                Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity)
            }
            Button(action: { NSApp.terminate(nil) }) {
                Label("Quit", systemImage: "power").frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(FooterButtonStyle())
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .padding(.top, 2)
    }

    private func openSettings() {
        model.host?.closePanel()
        model.openSettingsWindow?()
    }

    private func titleKey(_ tab: PopoverTab) -> LocalizedStringKey {
        switch tab {
        case .overview: "OVERVIEW"
        case .search: "SEARCH"
        case .folders: "FOLDERS"
        case .files: "FILES"
        case .types: "TYPES"
        case .growth: "GROWTH"
        case .cleanup: "CLEANUP"
        }
    }
}

private struct FooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.85))
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.07)))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Two bars, the app's mark: the status item's glyph in the popover's accent.
private struct BrandGlyph: View {
    var body: some View {
        HStack(spacing: 5) {
            bar(fill: 0.45)
            bar(fill: 0.8)
        }
        .accessibilityHidden(true)
    }

    private func bar(fill: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            Capsule().fill(Color.white.opacity(0.85)).frame(width: 10, height: 30)
            Capsule().fill(Theme.accent).frame(width: 10, height: 30 * fill)
        }
        .clipShape(Capsule())
    }
}

private struct TabBar: View {
    @Binding var selection: PopoverTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PopoverTab.allCases, id: \.self) { tab in
                Button { selection = tab } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 17))
                        .foregroundStyle(selection == tab ? Theme.accent : Color.white.opacity(0.6))
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(RoundedRectangle(cornerRadius: 9).fill(selection == tab ? Theme.accent.opacity(0.22) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(label(tab)))
                .help(Text(label(tab)))
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 13).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func label(_ tab: PopoverTab) -> LocalizedStringKey {
        switch tab {
        case .overview: "Overview"
        case .search: "Search"
        case .folders: "Folders"
        case .files: "Files"
        case .types: "Types"
        case .growth: "Growth"
        case .cleanup: "Cleanup"
        }
    }
}
