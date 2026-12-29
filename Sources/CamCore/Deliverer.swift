import FermiumCore
import Foundation

/// Files private to the user: folders 0700, files 0600.
enum PrivateFiles {
    static func folder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static func write(_ data: Data, to url: URL) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

public struct QueueItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var destination: UUID
    public var parcel: Parcel
    public var queued: Date
    public var attempts: Int
    public var notBefore: Date?
    public var bytes: Int
}

public struct QueueLimits: Sendable {
    /// For each destination.
    public var count: Int
    public var bytes: Int

    public init(count: Int = 200, bytes: Int = 500_000_000) {
        self.count = count
        self.bytes = bytes
    }
}

/// The queue's folder: for each item a small JSON file and the image next to it.
struct QueueFolder {
    let url: URL

    func load() -> [QueueItem] {
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        let images = Set(files.filter { $0.pathExtension == "image" }.map { $0.deletingPathExtension().lastPathComponent })
        var items: [QueueItem] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), let item = try? JSONDecoder().decode(QueueItem.self, from: data),
                  images.contains(item.id.uuidString) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            items.append(item)
        }
        // An image without its JSON is left over from a crash.
        let known = Set(items.map(\.id.uuidString))
        for name in images.subtracting(known) { try? FileManager.default.removeItem(at: url.appendingPathComponent("\(name).image")) }
        return items.sorted { $0.queued < $1.queued }
    }

    private func meta(_ id: UUID) -> URL { url.appendingPathComponent("\(id.uuidString).json") }
    private func image(_ id: UUID) -> URL { url.appendingPathComponent("\(id.uuidString).image") }

    func add(_ item: QueueItem, image data: Data) throws {
        try PrivateFiles.folder(url)
        try PrivateFiles.write(data, to: image(item.id))
        do { try update(item) } catch { remove(item.id); throw error }
    }

    func update(_ item: QueueItem) throws { try PrivateFiles.write(JSONEncoder().encode(item), to: meta(item.id)) }
    func data(_ id: UUID) -> Data? { try? Data(contentsOf: image(id)) }

    func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: meta(id))
        try? FileManager.default.removeItem(at: image(id))
    }
}

/// Sends pictures. Each destination is its own lane: one request at a time, and a failure pauses only that lane.
public actor Deliverer {
    public typealias Report = @Sendable (_ capture: UUID, _ destination: UUID, _ delivery: Delivery) async -> Void

    private struct Lane {
        var failures = 0
        var pausedUntil: Date?
        var worker: Task<Void, Never>?
        var sleeper: Task<Void, Never>?
    }

    private let folder: QueueFolder
    private let sender: any Sending
    private let policy: RetryPolicy
    private let limits: QueueLimits
    private let random: @Sendable () -> Double
    private let report: Report
    private var destinations: [UUID: Destination] = [:]
    private var lanes: [UUID: Lane] = [:]
    private var items: [QueueItem] = []
    private var stopped = false

    public init(folder: URL, sender: any Sending, policy: RetryPolicy = RetryPolicy(), limits: QueueLimits = QueueLimits(),
                random: @escaping @Sendable () -> Double = { .random(in: 0...1) }, report: @escaping Report) {
        self.folder = QueueFolder(url: folder)
        self.sender = sender
        self.policy = policy
        self.limits = limits
        self.random = random
        self.report = report
    }

    public var queued: Int { items.count }
    public func queued(for destination: UUID) -> Int { items.count { $0.destination == destination } }
    public var waiting: [QueueItem] { items.sorted { $0.queued < $1.queued } }

    /// Throws away what is waiting, for one destination or for all.
    public func clear(_ destination: UUID? = nil) async {
        let gone = items.filter { destination == nil || $0.destination == destination }
        for item in gone { take(item.id) }
        for item in gone { await report(item.parcel.capture, item.destination, Delivery(.dropped, detail: "Queue cleared", attempts: item.attempts)) }
    }

    /// Reads the queue left by the last run and carries on. Waits that hadn't passed still count.
    public func start(_ destinations: [Destination]) async {
        items = folder.load()
        for item in items {
            var lane = lanes[item.destination] ?? Lane()
            lane.failures = max(lane.failures, item.attempts)
            if let until = item.notBefore { lane.pausedUntil = max(lane.pausedUntil ?? .distantPast, until) }
            lanes[item.destination] = lane
        }
        if !items.isEmpty { AppLog.info("queue", "\(items.count) images from the last run") }
        await update(destinations)
    }

    /// Takes new settings. A changed destination is tried again at once; a deleted one loses its queue.
    public func update(_ list: [Destination]) async {
        let old = destinations
        destinations = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let orphans = items.filter { destinations[$0.destination] == nil }
        items.removeAll { destinations[$0.destination] == nil }
        orphans.forEach { folder.remove($0.id) }
        for d in list {
            if let before = old[d.id], before != d { retryNow(d.id) }
            pump(d.id)
        }
        for item in orphans { await report(item.parcel.capture, item.destination, Delivery(.dropped, detail: "Destination deleted")) }
    }

    /// Forgets the wait, for example after the secrets changed.
    public func retryNow(_ id: UUID) {
        lanes[id]?.failures = 0
        lanes[id]?.pausedUntil = nil
        lanes[id]?.sleeper?.cancel()
        pump(id)
    }

    public func stop() async {
        stopped = true
        let workers = lanes.values.compactMap(\.worker)
        for lane in lanes.values { lane.sleeper?.cancel(); lane.worker?.cancel() }
        for worker in workers { await worker.value }
    }

    public func deliver(_ parcel: Parcel, image: Data, to destination: Destination) async {
        guard !stopped else { return }
        if destinations[destination.id] == nil { destinations[destination.id] = destination }
        switch destination.onFailure {
        case .drop:
            await report(parcel.capture, destination.id, Delivery(.sending))
            Task { await self.sendOnce(parcel, image: image, to: destination) }
        case .queue:
            let item = QueueItem(id: UUID(), destination: destination.id, parcel: parcel, queued: Date(), attempts: 0, notBefore: nil, bytes: image.count)
            do {
                try folder.add(item, image: image)
            } catch {
                AppLog.error("queue", "can't save an image for \(destination.title)")
                await report(parcel.capture, destination.id, Delivery(.failed, detail: "Can't save to the queue"))
                return
            }
            let idle = queued(for: destination.id) == 0 && (lanes[destination.id]?.pausedUntil ?? .distantPast) <= Date()
            items.append(item)
            let evicted = evict(destination.id)
            await report(parcel.capture, destination.id, Delivery(idle ? .sending : .queued))
            for old in evicted { await report(old.parcel.capture, old.destination, Delivery(.dropped, detail: "Queue full", attempts: old.attempts)) }
            pump(destination.id)
        }
    }

    private func sendOnce(_ parcel: Parcel, image: Data, to destination: Destination) async {
        switch await sender.send(parcel, image: image, to: destination) {
        case .sent(let status):
            await sent(parcel, destination, "HTTP \(status)", attempts: 1)
        case .saved(let path):
            await sent(parcel, destination, path, attempts: 1)
        case .retry(let reason, _), .failed(let reason):
            AppLog.warning("send", "\(destination.title): \(reason), dropped")
            await report(parcel.capture, destination.id, Delivery(.failed, detail: reason, attempts: 1))
        }
    }

    private func sent(_ parcel: Parcel, _ destination: Destination, _ detail: String, attempts: Int) async {
        // A file name can hold what someone typed in the form, so the log doesn't get it.
        AppLog.info("send", destination.kind == .folder ? "\(destination.title): saved" : "\(destination.title): sent, \(detail)")
        await report(parcel.capture, destination.id, Delivery(.sent, detail: detail, attempts: attempts))
    }

    /// Over the limit, the oldest go first. The newest always stays.
    private func evict(_ id: UUID) -> [QueueItem] {
        var mine = items.filter { $0.destination == id }.sorted { $0.queued < $1.queued }
        var bytes = mine.reduce(0) { $0 + $1.bytes }
        var out: [QueueItem] = []
        while mine.count > 1, mine.count > limits.count || bytes > limits.bytes {
            let old = mine.removeFirst()
            bytes -= old.bytes
            out.append(old)
        }
        for old in out { take(old.id) }
        if !out.isEmpty { AppLog.warning("queue", "full, dropped the \(out.count) oldest") }
        return out
    }

    private func take(_ id: UUID) {
        items.removeAll { $0.id == id }
        folder.remove(id)
    }

    private func pump(_ id: UUID) {
        guard !stopped, destinations[id] != nil, lanes[id]?.worker == nil, items.contains(where: { $0.destination == id }) else { return }
        lanes[id, default: Lane()].worker = Task { await self.work(id) }
    }

    /// The least tried first, then the oldest, so one image a server chokes on can't hold up the others.
    private func next(_ id: UUID) -> QueueItem? {
        items.filter { $0.destination == id }.min { ($0.attempts, $0.queued) < ($1.attempts, $1.queued) }
    }

    private func work(_ id: UUID) async {
        while !stopped, let destination = destinations[id], var item = next(id) {
            if let until = lanes[id]?.pausedUntil, until > Date() {
                let sleeper = Task<Void, Never> { try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow)) }
                lanes[id]?.sleeper = sleeper
                await sleeper.value
                lanes[id]?.sleeper = nil
                continue
            }
            guard let image = folder.data(item.id) else {
                take(item.id)
                await report(item.parcel.capture, id, Delivery(.failed, detail: "The queued file is missing", attempts: item.attempts))
                continue
            }
            let outcome = await sender.send(item.parcel, image: image, to: destination)
            if stopped { break }
            let stillQueued = items.contains { $0.id == item.id }
            item.attempts += 1
            switch outcome {
            case .sent, .saved:
                take(item.id)
                lanes[id]?.failures = 0
                lanes[id]?.pausedUntil = nil
                let detail = switch outcome { case .sent(let status): "HTTP \(status)"; case .saved(let path): path; default: "" }
                // Even if the queue was cleared meanwhile: the server has it.
                await sent(item.parcel, destination, detail, attempts: item.attempts)
            case .failed(let reason):
                // The server answered, so the lane is fine: only this image is refused.
                take(item.id)
                lanes[id]?.failures = 0
                lanes[id]?.pausedUntil = nil
                AppLog.warning("send", "\(destination.title): \(reason), gave up")
                if stillQueued { await report(item.parcel.capture, id, Delivery(.failed, detail: reason, attempts: item.attempts)) }
            case .retry(let reason, let after):
                await failed(item, stillQueued: stillQueued, reason: reason, after: after, limit: destinations[id]?.maxRetryTime ?? destination.maxRetryTime, title: destination.title)
            }
        }
        lanes[id]?.worker = nil
        pump(id)
    }

    /// Plans the next try, or gives up on images that have been retrying for longer than the destination allows.
    private func failed(_ item: QueueItem, stillQueued: Bool, reason: String, after: TimeInterval?, limit: TimeInterval, title: String) async {
        var item = item
        let id = item.destination, now = Date()
        let failures = (lanes[id]?.failures ?? 0) + 1
        lanes[id]?.failures = failures
        let deadline = item.queued.addingTimeInterval(limit)
        // A day at most: a server can't switch a destination off for good.
        var next = now.addingTimeInterval(after.map { min($0, 86400) } ?? policy.delay(failures: failures, random: random()))
        // A last try at the deadline, unless the server asked for a longer wait.
        if after == nil, deadline > now { next = min(next, deadline) }
        lanes[id]?.pausedUntil = next

        var gone: [QueueItem] = []
        if stillQueued {
            if next > deadline || now >= deadline {
                gone.append(item)
            } else {
                item.notBefore = next
                if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item }
                try? folder.update(item)
                AppLog.warning("send", "\(title): \(reason), retry in \(Int(next.timeIntervalSince(now).rounded())) s")
                await report(item.parcel.capture, id, Delivery(.queued, detail: reason, attempts: item.attempts, next: next))
            }
        }
        // Images stuck behind the same outage run out of time too.
        gone += items.filter { $0.destination == id && $0.id != item.id && $0.queued.addingTimeInterval(limit) <= now }
        for old in gone { take(old.id) }
        if !gone.isEmpty { AppLog.warning("queue", "\(title): gave up on \(gone.count) after \(Int(limit)) s of retries, \(reason)") }
        for old in gone { await report(old.parcel.capture, id, Delivery(.failed, detail: "Gave up, \(reason)", attempts: old.attempts)) }
    }
}
