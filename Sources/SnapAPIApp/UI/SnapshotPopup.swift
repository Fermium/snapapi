import AppKit
import SnapCore
import SwiftUI

/// The card under the menu bar icon after each snapshot. It is Peel Good Inc.'s print popup with a picture in place of the label:
/// the same raised card, the same tick and the same timing. `ResultPopup` knows nothing about snapshots, so it can move to fermium-kit.
struct ResultPopup: View {
    enum Phase: Equatable { case working, done, waiting, failed }

    let image: NSImage?
    let title: String
    let detail: String
    let footer: String
    let phase: Phase
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 14) {
            card
                .frame(height: 180)
                .overlay {
                    if phase == .done {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 64)).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .transition(still ? .opacity : .scale.combined(with: .opacity))
                    }
                }
            VStack(spacing: 4) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            bottom.frame(minHeight: 20)
        }
        .padding(18)
        .frame(width: 300)
        .animation(.snappy, value: phase)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var card: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(0.08)))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        } else {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary).aspectRatio(16 / 9, contentMode: .fit)
        }
    }

    @ViewBuilder private var bottom: some View {
        switch phase {
        case .working: ProgressView().controlSize(.small).accessibilityLabel(footer)
        case .done: Label(footer, systemImage: "checkmark").font(.callout).foregroundStyle(.green)
        case .waiting: Label(footer, systemImage: "clock.arrow.circlepath").font(.callout).foregroundStyle(.secondary)
        case .failed:
            HStack(spacing: 4) {
                Label(footer, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red).lineLimit(2)
                IconButton("Close", "xmark", action: close)
            }
        }
    }
}

/// What the popup says about a snapshot, apart from the view so tests can read it.
struct SnapshotNote: Equatable {
    var title: String
    var detail: String
    var footer: String
    var phase: ResultPopup.Phase

    init(_ r: CaptureRecord) {
        let states = r.sends.map(\.delivery.state)
        title = r.sends.isEmpty ? "Snapshot" : r.sends.count == 1 ? r.sends[0].name : "\(r.sends.count) destinations"
        detail = "\(r.width) × \(r.height), \(r.trigger.title)"
        if let bad = r.sends.first(where: { [.failed, .dropped].contains($0.delivery.state) }) {
            phase = .failed
            footer = (r.sends.count > 1 ? "\(bad.name): " : "") + (bad.delivery.detail ?? "Failed")
        } else if states.isEmpty {
            phase = .waiting
            footer = "No destinations"
        } else if states.contains(.sending) {
            phase = .working
            footer = "Sending"
        } else if states.contains(.queued) {
            phase = .waiting
            footer = "Queued"
        } else {
            phase = .done
            footer = "Sent"
        }
    }

    /// Seconds it stays. 1.4 after the tick, like the label app. Problems stay long enough to read.
    var stay: Double? {
        switch phase {
        case .working: nil
        case .done: 1.4
        case .waiting: 3
        case .failed: 6
        }
    }
}

@MainActor
final class SnapshotPopup: NSObject, NSPopoverDelegate {
    /// Faster timers would never let it close.
    static let fastestTimer: Double = 10
    /// Long enough to see the picture before the tick covers it.
    static let leastWork: Double = 0.7

    private let popover = NSPopover()
    private let anchor: () -> NSView?
    private let picture: (UUID) -> URL
    private var current: UUID?
    private var closing: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var shownAt = Date.distantPast
    private var image: NSImage?

    init(anchor: @escaping () -> NSView?, picture: @escaping (UUID) -> URL) {
        self.anchor = anchor
        self.picture = picture
        super.init()
        // It must not take the keyboard or vanish because someone clicks in their own app.
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self
    }

    static func wants(_ r: CaptureRecord, _ s: AppSettings) -> Bool {
        s.showsSnapshots && !(r.trigger == .timer && s.timerSeconds < fastestTimer)
    }

    func show(_ r: CaptureRecord, _ settings: AppSettings) {
        if r.id != current {
            guard Self.wants(r, settings) else { return }
            current = r.id
            image = NSImage(contentsOf: picture(r.id))
            shownAt = Date()
            pending?.cancel()
            var first = SnapshotNote(r)
            // Always starts with the picture alone, so the tick has something to land on.
            if first.phase == .done { (first.phase, first.footer) = (.working, "Sending") }
            render(first)
        }
        let note = SnapshotNote(r), wait = Self.leastWork - Date().timeIntervalSince(shownAt)
        pending?.cancel()
        pending = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled, self?.current == r.id { self?.render(note) }
        }
    }

    private func render(_ note: SnapshotNote) {
        guard let anchor = anchor() else { return }
        let view = ResultPopup(image: image, title: note.title, detail: note.detail, footer: note.footer, phase: note.phase) { [weak self] in self?.close() }
        if let host = popover.contentViewController as? NSHostingController<ResultPopup>, popover.isShown {
            // The same view with a new phase, so SwiftUI animates the change.
            host.rootView = view
        } else {
            let host = NSHostingController(rootView: view)
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
        closing?.cancel()
        guard let stay = note.stay else { return }
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(stay))
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() {
        closing?.cancel()
        pending?.cancel()
        popover.performClose(nil)
    }
}
