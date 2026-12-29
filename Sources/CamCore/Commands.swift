import Foundation

public enum CommandName: String, Codable, CaseIterable, Sendable {
    case snap, status, destinations, history, token
}

public struct CommandError: Error, Codable, Equatable, Sendable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// What the app says about itself. Nothing in here is secret.
public struct StatusReport: Codable, Sendable {
    public struct Camera: Codable, Sendable {
        public var name: String?
        public var format: String?
        public var access: String
        public init(name: String?, format: String?, access: String) {
            self.name = name
            self.format = format
            self.access = access
        }
    }
    public struct Triggers: Codable, Sendable {
        public var timer_seconds: Double?
        public var cron: String?
        public var next: Date?
        public var shortcut: String?
        public init(timer_seconds: Double?, cron: String?, next: Date?, shortcut: String?) {
            self.timer_seconds = timer_seconds
            self.cron = cron
            self.next = next
            self.shortcut = shortcut
        }
    }
    public var version: String
    public var capturing: Bool
    public var camera: Camera
    public var triggers: Triggers
    public var destinations: Int
    public var queued: Int
    public var last: CaptureReport?
    /// Why the latest capture failed, until one works.
    public var problem: String?

    public init(version: String, capturing: Bool, camera: Camera, triggers: Triggers, destinations: Int, queued: Int, last: CaptureReport?, problem: String? = nil) {
        self.version = version
        self.capturing = capturing
        self.camera = camera
        self.triggers = triggers
        self.destinations = destinations
        self.queued = queued
        self.last = last
        self.problem = problem
    }
}

public struct CaptureReport: Codable, Sendable {
    public struct Send: Codable, Sendable {
        public var destination: String
        public var state: String
        public var detail: String?
        public var attempts: Int
        public var next_try: Date?
    }
    public var id: String
    public var taken: Date
    public var trigger: String
    public var width: Int
    public var height: Int
    public var sends: [Send]

    public init(_ r: CaptureRecord) {
        id = r.id.uuidString.lowercased()
        taken = r.taken
        trigger = r.trigger.rawValue
        width = r.width
        height = r.height
        sends = r.sends.map { Send(destination: $0.name, state: $0.delivery.state.rawValue, detail: $0.delivery.detail,
                                   attempts: $0.delivery.attempts, next_try: $0.delivery.next) }
    }
}

public struct DestinationReport: Codable, Sendable {
    public var id: String
    public var name: String
    public var url: String
    public var method: String
    public var body: String
    public var format: String
    public var quality: Double?
    public var headers: [String]
    public var on_failure: String
    public var max_retry_seconds: Double?
    public var queued: Int

    public init(_ d: Destination, queued: Int) {
        id = d.id.uuidString.lowercased()
        name = d.title
        url = d.url
        method = d.method.rawValue
        body = d.body.rawValue
        format = d.encoding.format.rawValue
        quality = d.encoding.format.isLossy ? d.encoding.quality : nil
        headers = d.headers.map(\.name)
        on_failure = d.onFailure.rawValue
        max_retry_seconds = d.onFailure == .queue ? d.maxRetryTime : nil
        self.queued = queued
    }
}

public struct DestinationList: Codable, Sendable {
    public var destinations: [DestinationReport]
    public init(destinations: [DestinationReport]) { self.destinations = destinations }
}

public struct CaptureList: Codable, Sendable {
    public var captures: [CaptureReport]
    public init(captures: [CaptureReport]) { self.captures = captures }
}

public struct TokenReport: Codable, Sendable {
    public var token: String
    public init(token: String) { self.token = token }
}

public enum WireJSON {
    public static func encode<T: Encodable>(_ value: T, pretty: Bool = true) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(type, from: data)
    }
}
