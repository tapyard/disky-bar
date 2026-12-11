import DiskyKit
import SwiftUI

/// The snapshot Review sheet (R6): the old scans of the disk, deleted only on **Delete**. Shown in
/// place of the tab, like the cleanup confirmation.
struct ReviewView: View {
    let review: ReviewModel

    var body: some View {
        Card {
            SubSection(title: "Old scans") {
                Text("These scans are older than the newest ones kept per folder. The newest scan of a folder is never listed.")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                if review.entries.isEmpty {
                    Text("Nothing to review.").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                ForEach(review.entries) { entry in
                    Button { review.toggle(entry) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: review.selected.contains(entry.id) ? "checkmark.square.fill" : "square")
                                .foregroundStyle(review.selected.contains(entry.id) ? Theme.accent : Theme.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.file.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 13))
                                Text(verbatim: Format.path(entry.root)).font(.system(size: 11)).foregroundStyle(Theme.subtitle)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            Text(verbatim: Format.bytes(entry.file.bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(review.failures, id: \.self) { failure in
                    Text("Not deleted: \(failure)").font(.system(size: 12)).foregroundStyle(Theme.critical)
                }
                HStack {
                    Button("Close") { review.close() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(GrayButtonStyle(prominent: true))
                    Button("Delete (\(review.selectedEntries.count), \(Format.bytes(review.selectedBytes)))") {
                        Task { await review.delete() }
                    }
                    .buttonStyle(GrayButtonStyle())
                    .disabled(review.selectedEntries.isEmpty || review.isWorking)
                }
            }
        }
    }
}
