import CoreGraphics
import Foundation

public struct Delivery: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case sending, queued, sent, failed, dropped
    }

    public var state: State
    public var detail: String?
    public var attempts: Int
    public var next: Date?

    public init(_ state: State, detail: String? = nil, attempts: Int = 0, next: Date? = nil) {
        self.state = state
        self.detail = detail
        self.attempts = attempts
        self.next = next
    }
}

public enum Trigger: String, Codable, CaseIterable, Sendable {
    case manual, timer, cron, cli, http, mcp, shortcut, event

    public var title: String {
        switch self {
        case .manual: "Menu"
        case .timer: "Timer"
        case .cron: "Schedule"
        case .cli: "Command line"
        case .http: "HTTP API"
        case .mcp: "MCP"
        case .shortcut: "Shortcut"
        case .event: "Another app"
        }
    }
}

public struct CaptureRecord: Codable, Hashable, Sendable, Identifiable {
    public struct Send: Codable, Hashable, Sendable {
        public var destination: UUID
        public var name: String
        public var delivery: Delivery

        public init(destination: UUID, name: String, delivery: Delivery) {
            self.destination = destination
            self.name = name
            self.delivery = delivery
        }
    }

    /// Set while a snapshot isn't an ordinary one: its form is open, or it never happened.
    public enum Hold: String, Codable, Sendable {
        case form, skipped
    }

    public var id: UUID
    public var taken: Date
    public var trigger: Trigger
    public var width: Int
    public var height: Int
    public var sends: [Send]
    public var hold: Hold?
    /// How many triggers in a row this skipped entry stands for.
    public var skips: Int?

    public init(id: UUID = UUID(), taken: Date = Date(), trigger: Trigger, width: Int, height: Int, sends: [Send], hold: Hold? = nil, skips: Int? = nil) {
        self.hold = hold
        self.skips = skips
        self.id = id
        self.taken = taken
        self.trigger = trigger
        self.width = width
        self.height = height
        self.sends = sends
    }

    /// The whole snapshot in one word, for callers.
    public enum Outcome: String, Codable, Sendable, CaseIterable {
        case sent, queued, skipped, failed
        case waiting = "waiting for form"
    }

    /// `failed` when any destination failed, `queued` while any is still trying. With no destinations the picture went nowhere, so that is `failed` too.
    public var outcome: Outcome {
        switch hold {
        case .form: return .waiting
        case .skipped: return .skipped
        case nil: break
        }
        let states = sends.map(\.delivery.state)
        if states.isEmpty || states.contains(.failed) || states.contains(.dropped) { return .failed }
        return states.allSatisfy { $0 == .sent } ? .sent : .queued
    }

    var isSettled: Bool { !sends.contains { $0.delivery.state == .sending } }
}

/// The last captures: a JSON file and a small picture for each, already cropped and masked.
public actor History {
    private let folder: URL
    private let limit: Int
    private let onChange: @Sendable ([CaptureRecord]) -> Void
    public private(set) var records: [CaptureRecord] = []
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    public init(folder: URL, limit: Int = 20, onChange: @escaping @Sendable ([CaptureRecord]) -> Void = { _ in }) {
        self.folder = folder
        self.limit = limit
        self.onChange = onChange
    }

    private var file: URL { folder.appendingPathComponent("history.json") }
    public nonisolated func thumbnailURL(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).jpg") }

    public func load() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([CaptureRecord].self, from: data) { records = saved }
        // The form was open when the app quit, so the picture is gone.
        for r in records where r.hold == .form { try? FileManager.default.removeItem(at: thumbnailURL(r.id)) }
        records.removeAll { $0.hold == .form }
        for i in records.indices {
            for j in records[i].sends.indices where records[i].sends[j].delivery.state == .sending {
                records[i].sends[j].delivery = Delivery(.failed, detail: "Interrupted")
            }
        }
        onChange(records)
    }

    /// Replaces the entry, or adds it back if the history has moved on.
    public func put(_ record: CaptureRecord) {
        guard let i = records.firstIndex(where: { $0.id == record.id }) else { return add(record, thumbnail: nil) }
        records[i] = record
        if record.isSettled { resume(record.id) }
        save()
    }

    public func remove(_ id: UUID) {
        records.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: thumbnailURL(id))
        resume(id)
        save()
    }

    /// Repeated skips count up in one entry, so a fast timer can't push everything else out.
    public func skip(_ trigger: Trigger) -> CaptureRecord {
        if let i = records.firstIndex(where: { $0.hold != .form }), records[i].hold == .skipped, records[i].trigger == trigger {
            records[i].taken = Date()
            records[i].skips = (records[i].skips ?? 1) + 1
            save()
            return records[i]
        }
        let r = CaptureRecord(trigger: trigger, width: 0, height: 0, sends: [], hold: .skipped, skips: 1)
        add(r, thumbnail: nil)
        return r
    }

    public func add(_ record: CaptureRecord, thumbnail: Data?) {
        try? PrivateFiles.folder(folder)
        if let thumbnail { try? PrivateFiles.write(thumbnail, to: thumbnailURL(record.id)) }
        records.insert(record, at: 0)
        for old in records.dropFirst(limit) {
            try? FileManager.default.removeItem(at: thumbnailURL(old.id))
            resume(old.id)
        }
        records = Array(records.prefix(limit))
        save()
    }

    public func update(_ capture: UUID, _ destination: UUID, _ delivery: Delivery) {
        guard let i = records.firstIndex(where: { $0.id == capture }),
              let j = records[i].sends.firstIndex(where: { $0.destination == destination }) else { return }
        records[i].sends[j].delivery = delivery
        if records[i].isSettled { resume(capture) }
        save()
    }

    public func clear() {
        for r in records {
            try? FileManager.default.removeItem(at: thumbnailURL(r.id))
            resume(r.id)
        }
        records = []
        save()
    }

    public func record(_ id: UUID) -> CaptureRecord? { records.first { $0.id == id } }

    /// Returns once every destination has been tried once, or has the picture in its queue.
    public func settled(_ id: UUID) async {
        guard let r = record(id), !r.isSettled else { return }
        await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    private func resume(_ id: UUID) { waiters.removeValue(forKey: id)?.forEach { $0.resume() } }

    private func save() {
        onChange(records)
        do {
            try PrivateFiles.folder(folder)
            try PrivateFiles.write(JSONEncoder().encode(records), to: file)
        } catch { /* the history is a convenience: a full disk must not stop captures */ }
    }
}
