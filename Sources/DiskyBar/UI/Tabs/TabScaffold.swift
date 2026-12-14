import AppKit
import DiskyKit
import SwiftUI

/// What every data tab shares: the disk picker, the banners (disky missing, no scan yet, a failure),
/// loading when the disk's snapshots change, and the age of the data at the bottom.
struct TabScaffold<Key: Equatable, Content: View>: View {
    let model: AppModel
    /// Extra input of the load besides the disk's snapshots (e.g. the enabled cleanup categories).
    let key: Key
    let isLoading: Bool
    let error: String?
    let load: (DiskContext) async -> Void
    @ViewBuilder let content: (DiskContext) -> Content

    private struct LoadID: Equatable {
        let context: DiskContext
        let key: Key
    }

    var body: some View {
        VStack(spacing: 10) {
            if model.visibleEntries.count > 1 { DiskPicker(model: model) }
            if let entry = model.selectedEntry {
                let context = model.context(for: entry)
                inner(entry: entry, context: context)
                    .task(id: LoadID(context: context, key: key)) { await load(context) }
            } else {
                Card { Banner(title: "No disk is watched.", detail: "Turn one on in Settings.") }
            }
        }
    }

    @ViewBuilder private func inner(entry: DiskEntry, context: DiskContext) -> some View {
        if case .unavailable(let failure) = model.diskyState {
            Card {
                Banner(title: LocalizedStringKey(failure.title), verbatimDetail: failure.detail) {
                    Button("Open Settings") { model.host?.closePanel(); model.openSettingsWindow?() }.buttonStyle(GrayButtonStyle())
                }
            }
        } else if !context.hasScan {
            Card {
                Banner(title: "No scan yet", detail: "Scan this disk to see its folders, files and cleanup candidates.") {
                    scanButton(entry, context)
                }
            }
        } else if let error {
            Card { Banner(title: "disky could not read the scan", verbatimDetail: error) }
        } else {
            VStack(spacing: 8) {
                Card { content(context) }
                    .overlay { if isLoading { ProgressView().controlSize(.small).opacity(0.7) } }
                if let date = context.oldestDate {
                    Text("from a scan \(Format.ago(date))")
                        .font(.system(size: 12)).foregroundStyle(Theme.subtitle)
                }
            }
        }
    }

    @ViewBuilder private func scanButton(_ entry: DiskEntry, _ context: DiskContext) -> some View {
        if context.roots.contains(where: { model.scans.isActive($0.root) }) {
            Text("Scanning…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
        } else if !context.roots.isEmpty {
            Button("Scan now") { model.scanNow(entry) }.buttonStyle(GrayButtonStyle(prominent: true))
        }
    }
}

/// The disk to show on a tab when more than one is watched.
private struct DiskPicker: View {
    let model: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.visibleEntries) { entry in
                    let selected = entry.key == model.selectedEntry?.key
                    Button { model.select(diskKey: entry.key) } label: {
                        Text(entry.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(selected ? Theme.accent.opacity(0.28) : Theme.chip))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct Banner<Actions: View>: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var verbatimDetail: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold))
            if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }
            if let verbatimDetail, !verbatimDetail.isEmpty {
                Text(verbatim: verbatimDetail).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            actions
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Banner where Actions == EmptyView {
    init(title: LocalizedStringKey, detail: LocalizedStringKey? = nil, verbatimDetail: String? = nil) {
        self.init(title: title, detail: detail, verbatimDetail: verbatimDetail) { EmptyView() }
    }
}

// MARK: - Rows

enum PathActions {
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    static var optionIsDown: Bool { NSEvent.modifierFlags.contains(.option) }
}

extension View {
    /// Context menu of a row that stands for a file or folder; `searchHere` adds "Search Here" (a folder).
    func pathActions(_ path: String, searchHere: (() -> Void)? = nil) -> some View {
        contextMenu {
            Button("Reveal in Finder") { PathActions.reveal(path) }
            Button("Copy Path") { PathActions.copy(path) }
            if let searchHere { Button("Search Here", action: searchHere) }
        }
    }
}

/// A name, a gray detail line, a value on the right and a thin share bar under them.
struct SizeRow: View {
    let title: String
    let detail: String
    let value: String
    var share: Double?
    var valueColor: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: value).font(.system(size: 14, weight: .medium)).foregroundStyle(valueColor).monospacedDigit()
            }
            if !detail.isEmpty {
                Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(Theme.subtitle).lineLimit(1).truncationMode(.middle)
            }
            if let share { UsageBar(fraction: share).frame(height: 4).scaleEffect(y: 0.5) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The breadcrumb of a drill-down: the disk, then each folder entered; the last one is current.
struct Breadcrumb: View {
    let diskName: String
    let stack: [String]
    /// "Search here" for the current folder (Folders → Search, S4).
    var searchHere: (() -> Void)?
    let go: (Int) -> Void

    var body: some View {
        if !stack.isEmpty {
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        crumb(diskName, depth: 0)
                        ForEach(Array(stack.enumerated()), id: \.offset) { index, folder in
                            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(Theme.subtitle)
                            crumb((folder as NSString).lastPathComponent, depth: index + 1)
                        }
                    }
                    .padding(.leading, 14).padding(.vertical, 8)
                }
                if let searchHere {
                    Button(action: searchHere) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12))
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 12)
                    .help(Text("Search Here"))
                    .accessibilityLabel(Text("Search Here"))
                }
            }
            Hairline()
        }
    }

    private func crumb(_ title: String, depth: Int) -> some View {
        Button { go(depth) } label: {
            Text(verbatim: title).font(.system(size: 13, weight: depth == stack.count ? .semibold : .regular)).lineLimit(1)
                .foregroundStyle(depth == stack.count ? Color.white : Theme.secondary)
        }
        .buttonStyle(.plain)
        .disabled(depth == stack.count)
    }
}

struct EmptyNote: View {
    let text: LocalizedStringKey
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.secondary).padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }
}
