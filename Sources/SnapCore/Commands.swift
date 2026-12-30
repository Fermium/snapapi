import Foundation

public enum CommandName: String, Codable, CaseIterable, Sendable {
    case snap, status, destinations, history, token
    /// Over the API and MCP only.
    case settings, updateSettings, saveDestination, deleteDestination, saveFormField, deleteFormField

    public static let forCommandLine: Set<CommandName> = [.snap, .status, .destinations, .history, .token]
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
    public struct Form: Codable, Sendable {
        public struct Field: Codable, Sendable {
            public var key: String
            public var label: String
            public var type: String
            public var required: Bool
            public var default_value: String
            public var options: [String]?
        }
        public var on: Bool
        public var open: Bool
        public var fields: [Field]

        public init(_ form: FormSettings, open: Bool) {
            on = form.isActive
            self.open = open
            fields = form.fields.map { Field(key: $0.key, label: $0.label, type: $0.type.rawValue, required: $0.isRequired,
                                             default_value: $0.start, options: $0.type == .choice ? $0.options : nil) }
        }
    }
    public var version: String
    public var capturing: Bool
    public var camera: Camera
    public var triggers: Triggers
    public var form: Form?
    public var destinations: Int
    public var queued: Int
    public var last: CaptureReport?
    /// Why the latest capture failed, until one works.
    public var problem: String?

    public init(version: String, capturing: Bool, camera: Camera, triggers: Triggers, form: Form? = nil, destinations: Int, queued: Int, last: CaptureReport?, problem: String? = nil) {
        self.version = version
        self.capturing = capturing
        self.camera = camera
        self.triggers = triggers
        self.form = form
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
    /// sent, queued, waiting for form, skipped or failed.
    public var state: String
    /// How many triggers in a row a skipped entry stands for.
    public var skips: Int?
    public var taken: Date
    public var trigger: String
    public var width: Int
    public var height: Int
    public var sends: [Send]

    public init(_ r: CaptureRecord) {
        id = r.id.uuidString.lowercased()
        state = r.outcome.rawValue
        skips = r.skips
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
    /// url or folder. The fields that don't apply to a kind are left out.
    public var kind: String
    public var url: String?
    public var method: String?
    public var body: String?
    public var folder: String?
    public var file_name: String?
    public var file_field: String?
    public var timeout: Double?
    public var format: String
    public var quality: Double?
    public var headers: [String]
    public var parameters: [String]
    public var on_failure: String
    public var max_retry_seconds: Double?
    public var queued: Int

    public init(_ d: Destination, queued: Int) {
        id = d.id.uuidString.lowercased()
        name = d.title
        kind = d.kind.rawValue
        let web = d.kind == .url
        url = web ? d.url : nil
        method = web ? d.method.rawValue : nil
        body = web ? d.body.rawValue : nil
        folder = web ? nil : d.folder
        file_field = web && d.body == .multipart ? d.fieldName : nil
        timeout = web ? d.timeout : nil
        file_name = d.fileName.isEmpty ? nil : d.fileName
        parameters = d.parameters.map(\.name)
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
