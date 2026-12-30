import CoreGraphics
import FermiumCore
import Foundation
import os

public struct FrameRequest: Hashable, Sendable {
    public var cameraID: String?
    public var format: CaptureFormat?
    /// Seconds the camera may stay on after the frame. 0 turns it off at once.
    public var keepOn: TimeInterval

    public init(cameraID: String? = nil, format: CaptureFormat? = nil, keepOn: TimeInterval = 0) {
        self.cameraID = cameraID
        self.format = format
        self.keepOn = keepOn
    }
}

public protocol FrameSource: Sendable {
    func frame(_ request: FrameRequest) async throws -> CGImage
}

public enum CaptureError: String, Error, Sendable {
    case notAllowed = "camera_not_allowed"
    case noCamera = "no_camera"
    case disconnected = "camera_disconnected"
    case formatGone = "format_unavailable"
    case busy = "camera_busy"
    case timedOut = "camera_timeout"
    case failed = "capture_failed"

    public var message: String {
        switch self {
        case .notAllowed: "Allow the camera in System Settings, Privacy & Security"
        case .noCamera: "No camera found"
        case .disconnected: "The chosen camera isn't connected"
        case .formatGone: "The camera doesn't offer the chosen format"
        case .busy: "Another app is using the camera"
        case .timedOut: "The camera sent no picture"
        case .failed: "The capture failed"
        }
    }
}

/// Everything a capture needs from Settings, read once at its start.
public struct CaptureSetup: Sendable {
    public var settings: AppSettings
    public var logo: CGImage?
    /// The name of the camera in use, also when the choice is automatic.
    public var cameraName: String

    public init(settings: AppSettings, logo: CGImage? = nil, cameraName: String = "") {
        self.settings = settings
        self.logo = logo
        self.cameraName = cameraName
    }
}

/// Counts snapshots across launches, for {counter}.
public final class Counter: Sendable {
    private let file: URL?
    private let value: OSAllocatedUnfairLock<Int>

    /// Without a file it counts from 1 each time.
    public init(file: URL? = nil) {
        self.file = file
        let saved = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        value = OSAllocatedUnfairLock(initialState: max(0, saved ?? 0))
    }

    public var last: Int { value.withLock { $0 } }

    public func next() -> Int {
        value.withLock { n in
            n += 1
            if let file {
                try? PrivateFiles.folder(file.deletingLastPathComponent())
                try? PrivateFiles.write(Data(String(n).utf8), to: file)
            }
            return n
        }
    }
}

/// Takes a frame, edits it, asks the form if there is one, encodes the picture for each destination and hands it to the deliverer.
public actor Engine {
    private let source: any FrameSource
    private let deliverer: Deliverer
    private let history: History
    private let counter: Counter
    private let asker: (any FormAsking)?
    private let setup: @Sendable () async -> CaptureSetup
    private let onFrame: @Sendable (CGImage) -> Void
    private var tail: Task<Void, Never>?
    private var running = 0
    /// From the trigger until the form closes.
    private var formBusy = false

    /// A timer this fast keeps the camera on between frames: starting it takes about as long.
    public static let keepOnBelow: TimeInterval = 5

    public init(source: any FrameSource, deliverer: Deliverer, history: History, counter: Counter = Counter(), asker: (any FormAsking)? = nil,
                setup: @escaping @Sendable () async -> CaptureSetup, onFrame: @escaping @Sendable (CGImage) -> Void = { _ in }) {
        self.source = source
        self.deliverer = deliverer
        self.history = history
        self.counter = counter
        self.asker = asker
        self.setup = setup
        self.onFrame = onFrame
    }

    public var isBusy: Bool { running > 0 }
    public var isFormOpen: Bool { formBusy }

    private struct Shot: Sendable {
        var record: CaptureRecord
        var facts: SnapFacts
        var image: CGImage
    }

    /// One capture at a time, in order. Scheduled triggers skip their turn instead of piling up, and return nil.
    /// While a form is open every trigger is skipped, which the history shows.
    /// When a person has to fill in the form, this returns at once with the entry on hold: nobody is kept waiting for them.
    /// Otherwise, with `wait`, it returns after the first try at every destination.
    @discardableResult
    public func snap(_ trigger: Trigger, input: SnapInput = SnapInput(), wait: Bool = false) async throws -> CaptureRecord? {
        let form = await setup().settings.form
        let plan = try form.plan(input)
        // No suspension between this check and taking the form, so two triggers can't both get it.
        if formBusy {
            AppLog.info("camera", "\(trigger.rawValue): skipped, a form is open")
            return await history.skip(trigger)
        }
        if running > 0, trigger == .timer || trigger == .cron {
            AppLog.info("camera", "\(trigger.rawValue): skipped, still capturing")
            return nil
        }
        if plan.leftOver { AppLog.warning("app", "scanned text had no empty text field to go to") }
        guard plan.asks, let asker else {
            let shot = try await inTurn { try await self.take(trigger, plan.values) }
            await history.add(shot.record, thumbnail: await Self.thumbnail(shot.image))
            await dispatch(shot)
            if wait { await history.settled(shot.record.id) }
            return await history.record(shot.record.id) ?? shot.record
        }

        formBusy = true
        var shot: Shot
        do {
            shot = try await inTurn { try await self.take(trigger, plan.values) }
        } catch {
            formBusy = false
            throw error
        }
        shot.record.hold = .form
        await history.add(shot.record, thumbnail: await Self.thumbnail(shot.image))
        let waiting = shot
        Task { await self.finish(waiting, form, asker) }
        return shot.record
    }

    private func finish(_ waiting: Shot, _ form: FormSettings, _ asker: any FormAsking) async {
        var shot = waiting
        let answer = await asker.ask(FormRequest(capture: shot.record.id, picture: shot.image, form: form, values: shot.facts.form))
        formBusy = false
        guard let answer else {
            AppLog.info("camera", "form cancelled, picture discarded")
            await history.remove(shot.record.id)
            return
        }
        shot.facts.form = answer
        shot.record.hold = nil
        // The destinations may have changed while the form was open.
        shot.record.sends = Self.sends(await setup().settings.destinations)
        await history.put(shot.record)
        await dispatch(shot)
    }

    /// The finished picture, for a caller that keeps it. It isn't sent, counted or kept in the history, and no form opens.
    public func picture() async throws -> CGImage {
        try await inTurn {
            let setup = await self.setup(), s = setup.settings
            let frame = try await self.source.frame(FrameRequest(cameraID: s.cameraID, format: s.format))
            self.onFrame(frame)
            return try await blocking { try Pipeline.render(frame, edit: s.edit, logo: setup.logo) }
        }
    }

    /// A frame for the editor, sent nowhere.
    public func preview() async throws -> CGImage {
        try await inTurn {
            let s = await self.setup().settings
            let frame = try await self.source.frame(FrameRequest(cameraID: s.cameraID, format: s.format))
            self.onFrame(frame)
            return frame
        }
    }

    /// The camera does one thing at a time: each job starts when the one before it is done.
    private func inTurn<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        running += 1
        defer { running -= 1 }
        let previous = tail
        let job = Task {
            await previous?.value
            return try await work()
        }
        tail = Task { _ = await job.result }
        return try await job.value
    }

    private static func sends(_ destinations: [Destination]) -> [CaptureRecord.Send] {
        destinations.map { .init(destination: $0.id, name: $0.title, delivery: Delivery(.sending)) }
    }

    private static func thumbnail(_ image: CGImage) async -> Data? {
        try? await blocking { try Pipeline.thumbnail(image, longest: 640).map { try Pipeline.encode($0, Encoding(quality: 0.7)) } }
    }

    private func take(_ trigger: Trigger, _ values: [String: String]) async throws -> Shot {
        let setup = await setup(), s = setup.settings
        let keepOn = s.timerOn && s.timerSeconds < Self.keepOnBelow ? s.timerSeconds * 2 : 0
        do {
            let frame = try await source.frame(FrameRequest(cameraID: s.cameraID, format: s.format, keepOn: keepOn))
            onFrame(frame)
            let image = try await blocking { try Pipeline.render(frame, edit: s.edit, logo: setup.logo) }
            let record = CaptureRecord(trigger: trigger, width: image.width, height: image.height, sends: Self.sends(s.destinations))
            AppLog.info("camera", "\(trigger.rawValue): \(image.width) x \(image.height), \(s.destinations.count) destinations")
            let facts = SnapFacts(id: record.id, taken: record.taken, width: image.width, height: image.height, camera: setup.cameraName,
                                  trigger: trigger, counter: counter.next(), form: values)
            return Shot(record: record, facts: facts, image: image)
        } catch {
            AppLog.error("camera", "\(trigger.rawValue): \((error as? CaptureError)?.message ?? "\(error)")")
            throw error
        }
    }

    private func dispatch(_ shot: Shot) async {
        let image = shot.image, wanted = Set(shot.record.sends.map(\.destination))
        var encoded: [Encoding: Data] = [:]
        for d in await setup().settings.destinations where wanted.contains(d.id) {
            var data = encoded[d.encoding.key]
            if data == nil { data = try? await blocking { try Pipeline.encode(image, d.encoding) } }
            guard let data else {
                AppLog.error("camera", "can't encode \(d.encoding.format.title) for \(d.title)")
                await history.update(shot.record.id, d.id, Delivery(.failed, detail: "Can't encode \(d.encoding.format.title)"))
                continue
            }
            encoded[d.encoding.key] = data
            await deliverer.deliver(Parcel(capture: shot.record.id, taken: shot.record.taken, format: d.encoding.format, facts: shot.facts), image: data, to: d)
        }
        // A destination deleted since the trigger: nobody else will settle its entry.
        for send in await history.record(shot.record.id)?.sends ?? [] where send.delivery.state == .sending {
            if await !setup().settings.destinations.contains(where: { $0.id == send.destination }) {
                await history.update(shot.record.id, send.destination, Delivery(.dropped, detail: "Destination deleted"))
            }
        }
    }
}

/// A drawn frame, for tests, screenshots and trying the app without a camera.
public struct SyntheticFrameSource: FrameSource {
    public var width: Int
    public var height: Int

    public init(width: Int = 1920, height: Int = 1080) {
        self.width = width
        self.height = height
    }

    public func frame(_ request: FrameRequest) async throws -> CGImage {
        guard let image = Self.quadrants(width: request.format?.width ?? width, height: request.format?.height ?? height) else { throw CaptureError.failed }
        return image
    }

    /// Red top left, green top right, blue bottom left, white bottom right: enough to tell where every pixel came from.
    public static func quadrants(width: Int, height: Int) -> CGImage? {
        guard let c = Pipeline.context(width, height, alpha: .noneSkipLast) else { return nil }
        let w = width / 2, h = height / 2
        for (x, y, r, g, b) in [(0, height - h, 1.0, 0.0, 0.0), (w, height - h, 0, 1, 0), (0, 0, 0, 0, 1), (w, 0, 1, 1, 1)] {
            c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            c.fill(CGRect(x: x, y: y, width: width - w, height: height - h))
        }
        return c.makeImage()
    }
}
