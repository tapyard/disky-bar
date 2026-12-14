import DiskyKit
import SwiftUI

/// Tab 2.
struct FoldersView: View {
    let model: AppModel

    var body: some View {
        let folders = model.tabs.folders
        TabScaffold(model: model, key: 0, isLoading: folders.isLoading, error: folders.error,
                    load: { await folders.load($0) }) { context in
            Breadcrumb(diskName: context.diskName, stack: folders.stack,
                       searchHere: folders.stack.last.map { folder in { searchHere(folder) } }) { depth in
                Task { await folders.up(to: depth) }
            }
            if folders.rows.isEmpty && !folders.isLoading {
                EmptyNote(text: "Nothing here.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(folders.rows) { row in
                        Button { click(row) } label: {
                            SizeRow(title: row.name, detail: detail(row), value: Format.bytes(row.bytes), share: row.share)
                        }
                        .buttonStyle(.plain)
                        .pathActions(row.path, searchHere: row.isDirectory ? { searchHere(row.path) } : nil)
                    }
                    if folders.hiddenCount > 0 {
                        Text("\(String(folders.hiddenCount) + (folders.hiddenIsLowerBound ? "+" : "")) more items not shown")
                            .font(.system(size: 12)).foregroundStyle(Theme.subtitle)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                }
            }
        }
    }

    /// Search narrowed to `folder` (S4).
    private func searchHere(_ folder: String) {
        guard let key = model.selectedEntry?.key else { return }
        model.tabs.search.setScope(folder, diskKey: key)
        model.selectedTab = .search
    }

    private func click(_ row: FoldersModel.Row) {
        if PathActions.optionIsDown || !row.isDirectory {
            PathActions.reveal(row.path)
        } else {
            Task { await model.tabs.folders.open(row) }
        }
    }

    private func detail(_ row: FoldersModel.Row) -> String {
        row.isDirectory ? String(localized: "Files: \(Format.count(row.files))") : String(localized: "file")
    }
}

/// Tab 3.
struct FilesView: View {
    let model: AppModel

    var body: some View {
        let files = model.tabs.files
        TabScaffold(model: model, key: 0, isLoading: files.isLoading, error: files.error,
                    load: { await files.load($0) }) { _ in
            if files.rows.isEmpty && !files.isLoading {
                EmptyNote(text: "No files.")
            } else {
                VStack(spacing: 0) {
                    ForEach(files.rows) { row in
                        Button { PathActions.reveal(row.path) } label: {
                            SizeRow(title: row.name, detail: detail(row), value: Format.bytes(row.size))
                        }
                        .buttonStyle(.plain)
                        .pathActions(row.path)
                    }
                }
            }
        }
    }

    private func detail(_ row: FilesModel.Row) -> String {
        let parent = Format.path(URL(fileURLWithPath: row.parent))
        guard let modified = row.modified else { return parent }
        return "\(parent) · \(Format.ago(modified))"
    }
}

/// Tab 4.
struct TypesView: View {
    let model: AppModel

    var body: some View {
        let types = model.tabs.types
        TabScaffold(model: model, key: 0, isLoading: types.isLoading, error: types.error,
                    load: { await types.load($0) }) { _ in
            if types.rows.isEmpty && !types.isLoading {
                EmptyNote(text: "No files.")
            } else {
                VStack(spacing: 0) {
                    ForEach(types.rows) { row in
                        SizeRow(title: row.hasExtension ? ".\(row.ext)" : String(localized: "no extension"),
                                detail: String(localized: "Files: \(Format.count(row.files))"),
                                value: Format.bytes(row.bytes), share: row.share)
                    }
                }
            }
        }
    }
}

/// Tab 5.
struct GrowthView: View {
    let model: AppModel

    var body: some View {
        let growth = model.tabs.growth
        TabScaffold(model: model, key: 0, isLoading: growth.isLoading, error: growth.error,
                    load: { await growth.load($0) }) { context in
            Breadcrumb(diskName: context.diskName, stack: growth.stack) { depth in Task { await growth.up(to: depth) } }
            if growth.needsTwoScans {
                EmptyNote(text: "Growth needs two scans of a folder. Scan again later to see what changed.")
            } else if growth.rows.isEmpty && !growth.isLoading {
                EmptyNote(text: "Nothing changed between the last two scans.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(growth.rows) { row in
                        Button { click(row) } label: { GrowthRowView(row: row) }
                            .buttonStyle(.plain)
                            .pathActions(row.path)
                    }
                    if growth.isIncomplete {
                        Text("Some folders have too many items to compare; their changes may be missing.")
                            .font(.system(size: 12)).foregroundStyle(Theme.subtitle)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                }
            }
        }
    }

    private func click(_ row: GrowthRow) {
        if PathActions.optionIsDown || !row.isDirectory || row.kind == .gone {
            PathActions.reveal(row.path)
        } else {
            Task { await model.tabs.growth.open(row) }
        }
    }
}

private struct GrowthRowView: View {
    let row: GrowthRow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                badge
                Text(verbatim: row.name).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: Format.signedBytes(row.delta)).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(row.delta > 0 ? Theme.accent : Color.green).monospacedDigit()
            }
            HStack {
                Text(verbatim: "\(Format.bytes(row.oldBytes)) → \(Format.bytes(row.newBytes))")
                Spacer()
                if let rate = row.ratePerDay { Text("\(Format.signedBytes(Int64(rate)))/day") }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.subtitle)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var badge: some View {
        let (text, color): (LocalizedStringKey, Color) = switch row.kind {
        case .new: ("new", Theme.accent)
        case .gone: ("gone", Theme.subtitle)
        case .grew: ("grew", Theme.accent)
        case .shrank: ("shrank", .green)
        }
        return Text(text).font(.system(size: 10, weight: .bold)).textCase(.uppercase)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.25)))
            .foregroundStyle(color)
    }
}
