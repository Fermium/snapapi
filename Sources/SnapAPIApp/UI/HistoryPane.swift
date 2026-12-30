import AppKit
import SnapCore
import SwiftUI

/// The last snapshots, as they were sent, and what each destination said.
struct HistoryPane: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.records.isEmpty {
                Text("No snapshots yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.records) { record in
                            HistoryRow(record: record, thumbnail: model.history.thumbnailURL(record.id))
                            if record.id != model.records.last?.id { Divider().padding(.leading, 112) }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            HStack {
                Spacer()
                IconButton("Clear the history", "trash") { model.clearHistory() }.disabled(model.records.isEmpty)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
        }
        .frame(width: Style.paneWidth, height: 390)
    }
}

private struct HistoryRow: View {
    let record: CaptureRecord
    let thumbnail: URL

    var body: some View {
        if record.hold == .skipped { skipped } else { taken }
    }

    /// No picture, so one quiet line.
    private var skipped: some View {
        HStack(spacing: 8) {
            Text(record.taken, format: .dateTime.day().month().hour().minute().second()).monospacedDigit()
            Text(record.trigger.title).foregroundStyle(.secondary)
            Spacer()
            Text((record.skips ?? 1) > 1 ? "Skipped \(record.skips ?? 1) times, a form was open" : "Skipped, a form was open").foregroundStyle(.secondary)
        }
        .padding(.leading, 112)
        .padding(.vertical, 12)
    }

    private var taken: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Style.table
                if let image = NSImage(contentsOf: thumbnail) { Image(nsImage: image).resizable().scaledToFit() }
            }
            .frame(width: 96, height: 54)
            .clipShape(.rect(cornerRadius: 6))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(record.taken, format: .dateTime.day().month().hour().minute().second()).monospacedDigit()
                    Text(record.trigger.title).foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: "\(record.width) × \(record.height)").monospacedDigit().foregroundStyle(.secondary)
                }
                ForEach(record.hold == nil ? record.sends : [], id: \.destination) { send in
                    HStack(spacing: 8) {
                        Image(systemName: symbol(send.delivery.state))
                            .foregroundStyle(send.delivery.state == .failed || send.delivery.state == .dropped ? AnyShapeStyle(Style.failure) : AnyShapeStyle(.secondary))
                            .frame(width: 16)
                            .accessibilityLabel(state(send.delivery.state))
                            .help(state(send.delivery.state))
                        Text(send.name).lineLimit(1)
                        Spacer()
                        Text(detail(send.delivery)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(detail(send.delivery))
                    }
                    .font(.callout)
                }
                if record.hold == .form {
                    Text("Waiting for the form").font(.callout).foregroundStyle(.secondary)
                } else if record.sends.isEmpty { Text("No destinations").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 12)
    }

    private func symbol(_ s: Delivery.State) -> String {
        switch s {
        case .sending: "arrow.up"
        case .queued: "clock.arrow.circlepath"
        case .sent: "checkmark"
        case .failed: "xmark"
        case .dropped: "minus"
        }
    }

    private func state(_ s: Delivery.State) -> String {
        switch s {
        case .sending: "Sending"
        case .queued: "Queued"
        case .sent: "Sent"
        case .failed: "Failed"
        case .dropped: "Dropped"
        }
    }

    private func detail(_ d: Delivery) -> String {
        guard let next = d.next, d.state == .queued else { return d.detail ?? state(d.state) }
        return "\(d.detail ?? "Queued"), next try \(next.formatted(date: .omitted, time: .standard))"
    }
}
