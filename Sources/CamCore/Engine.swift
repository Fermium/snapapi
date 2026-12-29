import CoreGraphics
import FermiumCore
import Foundation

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

    public init(settings: AppSettings, logo: CGImage? = nil) {
        self.settings = settings
        self.logo = logo
    }
}

/// Takes a frame, edits it, encodes it for each destination and hands it to the deliverer.
public actor Engine {
    private let source: any FrameSource
    private let deliverer: Deliverer
    private let history: History
    private let setup: @Sendable () async -> CaptureSetup
    private let onFrame: @Sendable (CGImage) -> Void
    private var tail: Task<Void, Never>?
    private var running = 0

    /// A timer this fast keeps the camera on between frames: starting it takes about as long.
    public static let keepOnBelow: TimeInterval = 5

    public init(source: any FrameSource, deliverer: Deliverer, history: History,
                setup: @escaping @Sendable () async -> CaptureSetup, onFrame: @escaping @Sendable (CGImage) -> Void = { _ in }) {
        self.source = source
        self.deliverer = deliverer
        self.history = history
        self.setup = setup
        self.onFrame = onFrame
    }

    public var isBusy: Bool { running > 0 }

    /// One capture at a time, in order. Scheduled triggers skip their turn instead of piling up.
    /// Returns nil when skipped. With `wait`, returns after the first try at every destination.
    @discardableResult
    public func snap(_ trigger: Trigger, wait: Bool = false) async throws -> CaptureRecord? {
        if running > 0, trigger == .timer || trigger == .cron {
            AppLog.info("camera", "\(trigger.rawValue): skipped, still capturing")
            return nil
        }
        let record = try await inTurn { try await self.capture(trigger) }
        guard wait else { return record }
        await history.settled(record.id)
        return await history.record(record.id) ?? record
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

    private func capture(_ trigger: Trigger) async throws -> CaptureRecord {
        let setup = await setup(), s = setup.settings
        let keepOn = s.timerOn && s.timerSeconds < Self.keepOnBelow ? s.timerSeconds * 2 : 0
        do {
            let frame = try await source.frame(FrameRequest(cameraID: s.cameraID, format: s.format, keepOn: keepOn))
            onFrame(frame)
            let image = try await blocking { try Pipeline.render(frame, edit: s.edit, logo: setup.logo) }
            let record = CaptureRecord(trigger: trigger, width: image.width, height: image.height,
                                       sends: s.destinations.map { .init(destination: $0.id, name: $0.title, delivery: Delivery(.sending)) })
            let thumbnail = try? await blocking { try Pipeline.thumbnail(image).map { try Pipeline.encode($0, Encoding(quality: 0.7)) } }
            await history.add(record, thumbnail: thumbnail)
            AppLog.info("camera", "\(trigger.rawValue): \(image.width) x \(image.height), \(s.destinations.count) destinations")

            var encoded: [Encoding: Data] = [:]
            for d in s.destinations {
                var data = encoded[d.encoding.key]
                if data == nil { data = try? await blocking { try Pipeline.encode(image, d.encoding) } }
                guard let data else {
                    AppLog.error("camera", "can't encode \(d.encoding.format.title) for \(d.title)")
                    await history.update(record.id, d.id, Delivery(.failed, detail: "Can't encode \(d.encoding.format.title)"))
                    continue
                }
                encoded[d.encoding.key] = data
                await deliverer.deliver(Parcel(capture: record.id, taken: record.taken, format: d.encoding.format), image: data, to: d)
            }
            return await history.record(record.id) ?? record
        } catch {
            AppLog.error("camera", "\(trigger.rawValue): \((error as? CaptureError)?.message ?? "\(error)")")
            throw error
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
