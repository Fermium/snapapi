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
    case manual, timer, cron, cli, http, mcp, shortcut

    public var title: String {
        switch self {
        case .manual: "Menu"
        case .timer: "Timer"
        case .cron: "Schedule"
        case .cli: "Command line"
        case .http: "HTTP API"
        case .mcp: "MCP"
        case .shortcut: "Shortcut"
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

    public var id: UUID
    public var taken: Date
    public var trigger: Trigger
    public var width: Int
    public var height: Int
    public var sends: [Send]

    public init(id: UUID = UUID(), taken: Date = Date(), trigger: Trigger, width: Int, height: Int, sends: [Send]) {
        self.id = id
        self.taken = taken
        self.trigger = trigger
        self.width = width
        self.height = height
        self.sends = sends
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
        for i in records.indices {
            for j in records[i].sends.indices where records[i].sends[j].delivery.state == .sending {
                records[i].sends[j].delivery = Delivery(.failed, detail: "Interrupted")
            }
        }
        onChange(records)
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
