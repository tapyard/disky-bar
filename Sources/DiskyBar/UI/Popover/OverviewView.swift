import DiskyKit
import SwiftUI

/// Tab 1: the disk chips, the selected disk's usage, its scans and its snapshots.
struct OverviewView: View {
    let model: AppModel

    var body: some View {
        Card {
            if model.visibleEntries.isEmpty {
                Text("No disk is watched. Turn one on in Settings.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .padding(14)
            } else {
                SubSection(title: "Select disk") { DiskChips(model: model) }
                if let entry = model.selectedEntry {
                    Hairline()
                    SubSection(title: "Disk usage") {
                        DiskUsage(entry: entry, level: model.levels[entry.key] ?? .ok)
                        if let disk = entry.disk, let scanned = model.tabs.scannedBytes[entry.key] {
                            Text("Scanned: \(Format.bytes(scanned)) of \(Format.bytes(disk.total - min(disk.available, disk.total))) used is in the scanned folders")
                                .font(.system(size: 13)).foregroundStyle(Theme.subtitle).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Hairline()
                    SubSection(title: "Last scan") { LastScan(model: model, entry: entry) }
                    Hairline()
                    SubSection(title: "Snapshots") { Snapshots(model: model, entry: entry) }
                }
            }
        }
        .task(id: model.selectedEntry.map { model.context(for: $0) }) {
            if let entry = model.selectedEntry { await model.tabs.refreshScanned(model.context(for: entry)) }
        }
    }
}

private struct DiskChips: View {
    let model: AppModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(model.visibleEntries) { entry in
                let selected = entry.key == model.selectedEntry?.key
                Button { model.select(diskKey: entry.key) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: entry.disk?.isInternal == false ? "externaldrive" : "internaldrive")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.white.opacity(0.75))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            Text(usedText(entry)).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Theme.accent.opacity(0.28) : Theme.chip))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func usedText(_ entry: DiskEntry) -> String {
        guard let disk = entry.disk else { return String(localized: "not connected") }
        return String(localized: "\(DiskGlyph.percentUsed(total: disk.total, available: disk.available))% used")
    }
}

private struct DiskUsage: View {
    let entry: DiskEntry
    let level: LowSpaceLevel

    var body: some View {
        if let disk = entry.disk {
            let percent = DiskGlyph.percentUsed(total: disk.total, available: disk.available)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: disk.isInternal ? "internaldrive" : "externaldrive").font(.system(size: 15))
                    Text(disk.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let format = disk.volumes.first?.format { Badge(text: format.uppercased()) }
                    Badge(text: disk.isInternal ? String(localized: "Internal") : String(localized: "External"))
                }
                UsageBar(fraction: disk.usedFraction, tint: level == .critical ? Theme.critical : Theme.accent)
                HStack {
                    Text("\(percent)% used").font(.system(size: 15, weight: .medium))
                    Spacer()
                    Text("\(DiskGlyph.freeText(disk.available)) available").font(.system(size: 15, weight: .medium))
                }
                HStack {
                    Text("\(Format.bytes(disk.total - min(disk.available, disk.total))) / \(Format.bytes(disk.total))")
                    Spacer()
                    if let purgeable = disk.purgeable { Text("\(Format.bytes(purgeable)) purgeable") }
                }
                .font(.system(size: 14))
                .foregroundStyle(Theme.subtitle)
            }
        } else {
            Text("This disk is not connected.").font(.system(size: 13)).foregroundStyle(Theme.secondary)
        }
    }
}

private struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.75))
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.chip))
    }
}

private struct LastScan: View {
    let model: AppModel
    let entry: DiskEntry

    var body: some View {
        let roots = model.scanRoots(for: entry)
        VStack(alignment: .leading, spacing: 10) {
            if case .unavailable(let error) = model.diskyState {
                Text(error.title).font(.system(size: 13, weight: .semibold))
                Text(error.detail).font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Open Settings") { model.host?.closePanel(); model.openSettingsWindow?() }.buttonStyle(GrayButtonStyle())
            } else if roots.isEmpty {
                Text("No folders to scan.").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            } else {
                ForEach(roots, id: \.self) { root in RootRow(model: model, root: root) }
                scanButton(roots)
            }
        }
    }

    @ViewBuilder private func scanButton(_ roots: [URL]) -> some View {
        if roots.contains(where: { model.scans.isActive($0) }) {
            Button("Cancel") { model.cancelScans(of: entry) }.buttonStyle(GrayButtonStyle())
        } else {
            Button("Scan now") { model.scanNow(entry) }
                .buttonStyle(GrayButtonStyle(prominent: true))
                .disabled(model.diskyState == .locating)
        }
    }
}

private struct RootRow: View {
    let model: AppModel
    let root: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(Format.path(root)).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
            detail.font(.system(size: 13)).foregroundStyle(Theme.subtitle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var detail: some View {
        switch model.scans.state(of: root) {
        case .running(let progress):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                if let progress {
                    Text("Scanning… \(Format.count(progress.scanned)) files, \(Format.bytes(progress.bytes))")
                } else {
                    Text("Scanning…")
                }
            }
        case .waiting:
            Text("Waiting for another scan")
        case .idle:
            if let error = model.scans.failures[root.path] {
                Text("Scan failed: \(error.title)").foregroundStyle(Theme.critical)
            } else if let info = model.rootInfo[root.path], let newest = info.newest {
                Text(summary(info, newest))
            } else {
                Text("Not scanned yet")
            }
        }
    }

    private func summary(_ info: RootInfo, _ newest: SnapshotFile) -> String {
        var parts = [Format.ago(newest.date)]
        if let stats = info.stats {
            if let seconds = stats.scanDurationS { parts.append(Format.duration(seconds: seconds)) }
            parts.append(String(localized: "\(Format.count(stats.files)) files"))
            parts.append(Format.bytes(stats.totalBytes))
            if stats.partial { parts.append(String(localized: "partial")) }
        }
        return parts.joined(separator: " · ")
    }
}

private struct Snapshots: View {
    let model: AppModel
    let entry: DiskEntry

    var body: some View {
        let infos = model.scanRoots(for: entry).compactMap { model.rootInfo[$0.path] }
        let count = infos.reduce(0) { $0 + $1.snapshotCount }
        let bytes = infos.reduce(0) { $0 + $1.snapshotBytes }
        let oldCount = infos.reduce(0) { $0 + $1.oldCount }
        let oldBytes = infos.reduce(0) { $0 + $1.oldBytes }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Stored scans").font(.system(size: 14))
                Spacer()
                Text(count == 0 ? String(localized: "none") : "\(count) · \(Format.bytes(bytes))")
                    .font(.system(size: 14, weight: .medium))
            }
            if oldCount > 0 {
                HStack {
                    Text("\(oldCount) old, \(Format.bytes(oldBytes))").font(.system(size: 13)).foregroundStyle(Theme.subtitle)
                    Spacer()
                    Button("Review…") { Task { await model.reviewSnapshots(of: entry) } }.buttonStyle(GrayButtonStyle())
                }
            }
        }
    }
}
