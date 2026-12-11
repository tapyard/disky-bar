import DiskyKit
import SwiftUI

/// Tab 6: the candidates, the confirmation, the result. The confirmation and the result take the
/// place of the list inside the popover (a sheet would be a separate window of the popover).
struct CleanupView: View {
    let model: AppModel

    var body: some View {
        let cleanup = model.tabs.cleanup
        Group { sheetOrList(cleanup) }
            // Also while the confirmation covers the list: a changed scan closes it.
            .task(id: ChangeKey(context: model.selectedEntry.map { model.context(for: $0) }, categories: categories)) {
                model.cleanupContextChanged()
            }
    }

    private struct ChangeKey: Equatable {
        let context: DiskContext?
        let categories: [String]
    }

    @ViewBuilder private func sheetOrList(_ cleanup: CleanupModel) -> some View {
        switch cleanup.sheet {
        case .none:
            TabScaffold(model: model, key: model.settings.cleanupCategories, isLoading: cleanup.isLoading, error: cleanup.error,
                        load: { await cleanup.load($0, categories: categories) }) { context in
                CandidateList(model: model, cleanup: cleanup, context: context)
            }
        case .confirm:
            ConfirmView(cleanup: cleanup)
        case .working:
            Card {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Moving to the Trash…").font(.system(size: 14))
                }
                .padding(14)
            }
        case .results:
            ResultsView(cleanup: cleanup)
        }
    }

    private var categories: [String] { model.cleanupCategories }
}

private struct CandidateList: View {
    let model: AppModel
    let cleanup: CleanupModel
    let context: DiskContext

    var body: some View {
        if cleanup.selectionOutdated {
            Text("The scans changed, so nothing is checked. Check the items again.")
                .font(.system(size: 12)).foregroundStyle(Theme.accent).padding(.horizontal, 14).padding(.top, 10)
        }
        if cleanup.groups.isEmpty && !cleanup.isLoading {
            EmptyNote(text: "No cleanup candidates in the scanned folders.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(cleanup.groups) { group in
                    header(group)
                    ForEach(group.items) { item in row(item, in: context) }
                    if group.id != cleanup.groups.last?.id { Hairline() }
                }
            }
            if !cleanup.cappedRoots.isEmpty {
                Hairline()
                Text("Showing the largest \(CleanupModel.hitLimit) candidates of \(cleanup.cappedRoots.map { Format.path($0) }.joined(separator: ", ")).")
                    .font(.system(size: 12)).foregroundStyle(Theme.subtitle).padding(14)
            }
            Hairline()
            Button { cleanup.beginConfirm() } label: {
                Text("Move to Trash… (\(cleanup.selectedItems.count) items, \(Format.bytes(cleanup.selectedBytes)))")
            }
            .buttonStyle(GrayButtonStyle(prominent: true))
            .disabled(cleanup.selected.isEmpty)
            .padding(14)
        }
    }

    private func header(_ group: CleanupModel.Group) -> some View {
        Button { cleanup.toggleGroup(group) } label: {
            HStack(spacing: 8) {
                Image(systemName: cleanup.isGroupSelected(group) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(cleanup.isGroupSelected(group) ? Theme.accent : Theme.secondary)
                Text(verbatim: group.category).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(verbatim: "\(group.items.count) · \(Format.bytes(group.totalBytes))")
                    .font(.system(size: 13)).foregroundStyle(Theme.subtitle)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ item: CleanupModel.Item, in context: DiskContext) -> some View {
        // A click checks the row; ⌥-click (or the context menu) reveals it in Finder.
        Button { if PathActions.optionIsDown { PathActions.reveal(item.path) } else { cleanup.toggle(item) } } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: cleanup.selected.contains(item.path) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(cleanup.selected.contains(item.path) ? Theme.accent : Theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: (item.path as NSString).deletingLastPathComponent.relative(to: item.root))
                        .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: (item.path as NSString).lastPathComponent).font(.system(size: 11)).foregroundStyle(Theme.subtitle)
                }
                Spacer(minLength: 4)
                Text(verbatim: Format.bytes(item.bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
            }
            .padding(.horizontal, 14).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pathActions(item.path)
    }
}

private extension String {
    /// The folder as seen from the scan root: `~/dev/app` → `app`; the root itself → its own name.
    func relative(to root: URL) -> String {
        if self == root.path { return Format.path(root) }
        if hasPrefix(root.path + "/") { return String(dropFirst(root.path.count + 1)) }
        return (self as NSString).abbreviatingWithTildeInPath
    }
}

private struct ConfirmView: View {
    let cleanup: CleanupModel

    var body: some View {
        let items = cleanup.selectedItems
        Card {
            SubSection(title: "Move to Trash") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: (item.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 12)).lineLimit(2).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(verbatim: Format.bytes(item.bytes)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                        }
                    }
                }
                Hairline().padding(.horizontal, -14)
                HStack {
                    Text("\(items.count) items").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text(verbatim: Format.bytes(cleanup.selectedBytes)).font(.system(size: 14, weight: .semibold))
                }
                if let date = cleanup.snapshotDate {
                    Text("From a scan \(Format.ago(date)).").font(.system(size: 12)).foregroundStyle(Theme.subtitle)
                }
                if cleanup.isStale {
                    Text("This scan is more than 24 hours old, so the list may be out of date. Scan the folder again and check the items once more.")
                        .font(.system(size: 13)).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Items go to the Trash of their own disk; nothing is deleted permanently. Finder's Put Back is not available for these items; the result lists each original path.")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Cancel") { cleanup.cancelSheet() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(GrayButtonStyle(prominent: true))
                    if cleanup.isStale {
                        Button("Rescan this folder") { cleanup.rescanStale() }.buttonStyle(GrayButtonStyle())
                    } else {
                        Button("Move to Trash") { Task { await cleanup.confirm() } }.buttonStyle(GrayButtonStyle())
                    }
                }
            }
        }
    }
}

private struct ResultsView: View {
    let cleanup: CleanupModel

    var body: some View {
        Card {
            SubSection(title: "Result") {
                HStack {
                    Text("Freed").font(.system(size: 14))
                    Spacer()
                    Text(verbatim: Format.bytes(cleanup.freedBytes)).font(.system(size: 16, weight: .semibold))
                }
                ForEach(cleanup.outcomes) { outcome in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: symbol(outcome.status)).foregroundStyle(color(outcome.status))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: (outcome.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 12)).lineLimit(2).truncationMode(.middle)
                            Text(verbatim: text(outcome.status)).font(.system(size: 11)).foregroundStyle(Theme.subtitle)
                        }
                        Spacer(minLength: 4)
                        Text(verbatim: Format.bytes(outcome.bytes)).font(.system(size: 12)).monospacedDigit()
                    }
                }
                HStack {
                    Button("Rescan") { cleanup.rescanAfterMove() }.buttonStyle(GrayButtonStyle(prominent: true))
                    Button("Done") { cleanup.dismissResults() }.buttonStyle(GrayButtonStyle())
                }
            }
        }
    }

    private func symbol(_ status: CleanupModel.Status) -> String {
        switch status {
        case .moved: "checkmark.circle.fill"
        case .changedDuringMove: "exclamationmark.triangle.fill"
        case .notMoved, .failed: "xmark.circle.fill"
        }
    }

    private func color(_ status: CleanupModel.Status) -> Color {
        switch status {
        case .moved: .green
        case .changedDuringMove: Theme.accent
        case .notMoved, .failed: Theme.critical
        }
    }

    private func text(_ status: CleanupModel.Status) -> String {
        switch status {
        case .moved: String(localized: "Moved to the Trash")
        case .changedDuringMove: String(localized: "Changed during the move — check the Trash")
        case .failed(let reason): String(localized: "Not moved: \(reason)")
        case .notMoved(let why): String(localized: "Not moved: \(Self.reason(why))")
        }
    }

    private static func reason(_ rejection: RemovalRejection) -> String {
        switch rejection {
        case .notInsideRoot: String(localized: "it is not inside the scanned folder")
        case .missing: String(localized: "it no longer exists")
        case .notDirectory: String(localized: "it is no longer a folder")
        case .symlink: String(localized: "it is a symbolic link")
        case .basenameMismatch: String(localized: "its name does not match the category")
        case .protectedPath: String(localized: "it is a protected location")
        case .snapshotTooOld: String(localized: "the scan is more than 24 hours old")
        case .unknownCategory: String(localized: "its category is unknown")
        }
    }
}
