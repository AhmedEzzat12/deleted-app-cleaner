import CleanerCore
import SwiftUI

/// Past cleans, each of which can be put back while its items are still in the Trash.
struct HistoryView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Clean History").font(.title3.bold()).padding([.horizontal, .top], 20).padding(.bottom, 10)
            if model.history.records.isEmpty {
                ContentUnavailableView("Nothing Cleaned Yet", systemImage: "clock",
                                       description: Text("Items you move to the Trash are listed here so you can put them back."))
                    .frame(maxHeight: .infinity)
            } else {
                List(model.history.records) { record in
                    HistoryRow(record: record, model: model)
                }
            }
            if let message = model.restoreMessage {
                Label(message, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }
            HStack {
                Spacer()
                Button("Done") { model.isShowingHistory = false }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 560, height: 440)
    }
}

private struct HistoryRow: View {
    let record: CleanRecord
    let model: AppModel

    var body: some View {
        let restorable = model.restorableItems(in: record).count
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(record.date, format: .dateTime.year().month().day().hour().minute())
                Text(record.appNames.joined(separator: ", "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(record.items.map(\.originalPath).joined(separator: "\n"))
                Text(record.items.count.counted("item") + " · " + Format.bytes(record.totalSize))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if restorable == 0 {
                Text("Deleted permanently").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Restore") { model.restore(record) }
                    .disabled(model.isRestoring)
                    .help("Move \(restorable.counted("item")) from the Trash back to where they were")
            }
        }
        .padding(.vertical, 4)
    }
}
