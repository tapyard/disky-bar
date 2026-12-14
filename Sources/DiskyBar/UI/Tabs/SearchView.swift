import AppKit
import DiskyKit
import SwiftUI

/// The Search tab (S1–S9): the field, the controls (where, case, kind, order) and the results.
/// The option lists open inline in the card rather than as menus, so a click on one stays inside
/// the popover.
struct SearchView: View {
    let model: AppModel
    @FocusState private var fieldFocused: Bool
    @State private var open: Control?

    private enum Control { case scope, kind, sort }

    private struct LoadKey: Equatable {
        let text: String
        let scope: String?
        let preferences: SearchPreferences
    }

    var body: some View {
        let search = model.tabs.search
        let diskKey = model.selectedEntry?.key ?? ""
        TabScaffold(model: model,
                    key: LoadKey(text: search.text, scope: search.scopePath(for: diskKey), preferences: model.settings.search),
                    isLoading: false, error: nil,
                    load: { await search.run($0, preferences: model.settings.search) }) { context in
            field(search)
            Hairline()
            controls(search, context: context)
            if let open {
                Hairline()
                options(open, search: search, context: context)
            }
            Hairline()
            results(search)
        }
        .onAppear { fieldFocused = true }
    }

    // MARK: - Field and controls

    private func field(_ search: SearchModel) -> some View {
        @Bindable var search = search
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            TextField("Name or *.pdf", text: $search.text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($fieldFocused)
                .onSubmit { if let first = search.rows.first { PathActions.reveal(first.path) } }
            if search.isLoading {
                ProgressView().controlSize(.small)
            } else if !search.text.isEmpty {
                Button { search.text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.subtitle)
                }
                .buttonStyle(.plain)
                .help(Text("Clear"))
                .accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func controls(_ search: SearchModel, context: DiskContext) -> some View {
        let preferences = model.settings.search
        let scope = search.scopePath(for: context.diskKey)
        return HStack(spacing: 6) {
            chip(icon: "folder", title: scope.map { ($0 as NSString).lastPathComponent } ?? String(localized: "Whole disk"),
                 control: .scope, flexible: true)
                .help(Text(verbatim: scope ?? context.diskName))
            if scope != nil {
                Button { search.setScope(nil, diskKey: context.diskKey) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                .help(Text("Search the whole disk"))
                .accessibilityLabel(Text("Search the whole disk"))
            }
            Spacer(minLength: 0)
            Button { model.updateSettings { $0.search.caseSensitive.toggle() } } label: {
                Text(verbatim: "Aa").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(preferences.caseSensitive ? Theme.accent : Theme.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7).fill(preferences.caseSensitive ? Theme.accent.opacity(0.22) : Theme.chip))
            }
            .buttonStyle(.plain)
            .help(Text(preferences.caseSensitive ? LocalizedStringKey("Case-sensitive: on") : "Case-sensitive: off"))
            .accessibilityLabel(Text("Case-sensitive"))
            .accessibilityValue(Text(preferences.caseSensitive ? LocalizedStringKey("On") : "Off"))
            chip(icon: kindIcon(preferences.kind), title: nil, control: .kind, flexible: false)
                .help(Text(kindLabel(preferences.kind)))
                .accessibilityLabel(Text(kindLabel(preferences.kind)))
            chip(icon: "arrow.up.arrow.down", title: nil, control: .sort, flexible: false)
                .help(Text(sortLabel(preferences.sort)))
                .accessibilityLabel(Text(sortLabel(preferences.sort)))
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func chip(icon: String, title: String?, control: Control, flexible: Bool) -> some View {
        Button { open = open == control ? nil : control } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 11))
                if let title { Text(verbatim: title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle) }
                Image(systemName: open == control ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(open == control ? Theme.accent : Color.white.opacity(0.8))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(open == control ? Theme.accent.opacity(0.22) : Theme.chip))
        }
        .buttonStyle(.plain)
        .layoutPriority(flexible ? 0 : 1)
    }

    // MARK: - Inline option lists

    @ViewBuilder private func options(_ control: Control, search: SearchModel, context: DiskContext) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch control {
            case .scope:
                let current = search.scopePath(for: context.diskKey)
                option(String(localized: "Whole disk"), detail: context.diskName, selected: current == nil) {
                    search.setScope(nil, diskKey: context.diskKey)
                }
                if let current {
                    option((current as NSString).lastPathComponent, detail: Format.path(URL(fileURLWithPath: current)), selected: true) {}
                }
                ForEach(search.recentScopes(for: context.diskKey), id: \.path) { recent in
                    option(recent.name, detail: Format.path(URL(fileURLWithPath: recent.path)), selected: false) {
                        search.setScope(recent.path, diskKey: context.diskKey)
                    }
                }
                option(String(localized: "Choose Folder…"), detail: nil, selected: false) {
                    chooseFolder(context: context, current: current)
                }
            case .kind:
                ForEach(SearchKind.allCases, id: \.self) { kind in
                    option(kindLabel(kind), detail: nil, selected: model.settings.search.kind == kind) {
                        model.updateSettings { $0.search.kind = kind }
                    }
                }
            case .sort:
                ForEach(SearchSort.allCases, id: \.self) { sort in
                    option(sortLabel(sort), detail: nil, selected: model.settings.search.sort == sort) {
                        model.updateSettings { $0.search.sort = sort }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func option(_ title: String, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            open = nil
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent).opacity(selected ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    if let detail {
                        Text(verbatim: detail).font(.system(size: 11)).foregroundStyle(Theme.subtitle).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The open panel takes the focus, which closes the popover; it is shown again on the Search tab.
    private func chooseFolder(context: DiskContext, current: String?) {
        let diskKey = context.diskKey
        let start = current ?? context.roots.first?.root.path
        model.host?.closePanel()
        DispatchQueue.main.async {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.message = String(localized: "Choose a folder to search in")
            panel.prompt = String(localized: "Search Here")
            if let start { panel.directoryURL = URL(fileURLWithPath: start, isDirectory: true) }
            NSApp.activate(ignoringOtherApps: true)
            let chosen = panel.runModal() == .OK ? panel.url : nil
            if let chosen { model.tabs.search.setScope(chosen.path, diskKey: diskKey) }
            model.openDisk(key: diskKey, tab: .search)
        }
    }

    // MARK: - Results

    @ViewBuilder private func results(_ search: SearchModel) -> some View {
        if let error = search.error {
            Banner(title: "disky could not read the scan", verbatimDetail: error)
        } else if let notice = search.notice {
            EmptyNote(text: noticeText(notice))
        } else if SearchTerm.parse(search.text).isEmpty {
            EmptyNote(text: "Searches file and folder names in the last scan. * and ? work as in *.pdf or IMG_????.jpg; all words must match.")
        } else if search.rows.isEmpty {
            if !search.isLoading { EmptyNote(text: "Nothing found.") }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(search.rows) { row in
                    Button { PathActions.reveal(row.isGone ? row.parent : row.path) } label: {
                        SizeRow(title: row.name, detail: detail(row),
                                value: row.size.map(Format.bytes) ?? String(localized: "folder"),
                                valueColor: row.size == nil ? Theme.secondary : .primary)
                    }
                    .buttonStyle(.plain)
                    .opacity(row.isGone ? 0.45 : 1)
                    .pathActions(row.path, searchHere: row.isDirectory && !row.isGone ? { searchHere(row.path) } : nil)
                }
                if search.hasMore {
                    Text("Showing the first \(String(SearchModel.shown)). Narrow the search.")
                        .font(.system(size: 12)).foregroundStyle(Theme.subtitle)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                }
            }
            .opacity(search.isLoading ? 0.6 : 1)
        }
    }

    private func searchHere(_ path: String) {
        guard let key = model.selectedEntry?.key else { return }
        model.tabs.search.setScope(path, diskKey: key)
    }

    private func detail(_ row: SearchModel.Row) -> String {
        var parts = [Format.path(URL(fileURLWithPath: row.parent))]
        if row.isGone {
            parts.append(String(localized: "gone since the scan"))
        } else if let modified = row.modified {
            parts.append(Format.ago(modified))
        }
        return parts.joined(separator: " · ")
    }

    private func noticeText(_ notice: SearchModel.Notice) -> LocalizedStringKey {
        switch notice {
        case .typeMore: "Type at least 2 characters, or a pattern such as *.pdf."
        case .slash: "Names never contain “/”. To search inside a folder, choose it with the folder button."
        case .scopeOutside: "This folder is not in the scanned part of the disk. Choose another one or search the whole disk."
        }
    }

    private func kindIcon(_ kind: SearchKind) -> String {
        switch kind {
        case .files: "doc"
        case .folders: "folder"
        case .all: "square.stack"
        }
    }

    private func kindLabel(_ kind: SearchKind) -> String {
        switch kind {
        case .files: String(localized: "Files")
        case .folders: String(localized: "Folders")
        case .all: String(localized: "Files and folders")
        }
    }

    private func sortLabel(_ sort: SearchSort) -> String {
        switch sort {
        case .sizeDescending: String(localized: "Largest first")
        case .sizeAscending: String(localized: "Smallest first")
        case .nameAscending: String(localized: "Name A–Z")
        case .nameDescending: String(localized: "Name Z–A")
        case .newest: String(localized: "Newest first")
        case .oldest: String(localized: "Oldest first")
        case .path: String(localized: "By path")
        }
    }
}
