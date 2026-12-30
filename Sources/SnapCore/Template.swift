import Foundation

/// What a template can say about one snapshot, fixed when it was taken. It travels with a queued picture.
public struct SnapFacts: Codable, Hashable, Sendable {
    public var id: UUID
    public var taken: Date
    /// So a queued picture keeps its local time after the Mac changes time zone.
    public var zone: String
    public var width: Int
    public var height: Int
    public var camera: String
    public var trigger: Trigger
    public var counter: Int
    public var form: [String: String]

    public init(id: UUID, taken: Date, zone: String = TimeZone.current.identifier, width: Int, height: Int, camera: String, trigger: Trigger,
                counter: Int, form: [String: String] = [:]) {
        self.id = id
        self.taken = taken
        self.zone = zone
        self.width = width
        self.height = height
        self.camera = camera
        self.trigger = trigger
        self.counter = counter
        self.form = form
    }
}

/// Text with placeholders in curly brackets, like `{date}/{form.sku}`. `{{` and `}}` are plain brackets.
public struct Template: Hashable, Sendable {
    public enum Placeholder: Hashable, Sendable {
        case date, time, datetime(String), width, height, resolution, camera, format, trigger, counter, id, form(String)
    }

    public enum Problem: Error, Hashable, Sendable {
        case unknown(String)
        case unclosed
        case strayBracket

        public var message: String {
            switch self {
            case .unknown(let name): "Unknown placeholder {\(name)}"
            case .unclosed: "A { has no }"
            case .strayBracket: "A } has no {, write }} for a plain one"
            }
        }
    }

    enum Piece: Hashable, Sendable {
        case text(String)
        case value(Placeholder)
    }

    let pieces: [Piece]

    /// The ones offered in the editor. The form's fields come after these.
    public static let offered = ["date", "time", "datetime:yyyy-MM-dd_HH-mm-ss", "width", "height", "resolution", "camera", "format", "trigger", "counter", "id"]

    public init(_ text: String) throws(Problem) {
        var pieces: [Piece] = [], plain = ""
        var rest = Substring(text)
        while let c = rest.first {
            rest.removeFirst()
            if c == "{" || c == "}", rest.first == c {
                rest.removeFirst()
                plain.append(c)
            } else if c == "}" {
                throw .strayBracket
            } else if c == "{" {
                guard let end = rest.firstIndex(of: "}") else { throw .unclosed }
                let name = String(rest[..<end])
                rest = rest[rest.index(after: end)...]
                if !plain.isEmpty { pieces.append(.text(plain)); plain = "" }
                pieces.append(.value(try Self.placeholder(name)))
            } else {
                plain.append(c)
            }
        }
        if !plain.isEmpty { pieces.append(.text(plain)) }
        self.pieces = pieces
    }

    /// Also refuses form fields that don't exist.
    public init(_ text: String, formKeys: Set<String>) throws(Problem) {
        try self.init(text)
        for key in self.formKeys where !formKeys.contains(key) { throw .unknown("form.\(key)") }
    }

    private static func placeholder(_ name: String) throws(Problem) -> Placeholder {
        switch name {
        case "date": return .date
        case "time": return .time
        case "datetime": return .datetime("yyyy-MM-dd_HH-mm-ss")
        case "width": return .width
        case "height": return .height
        case "resolution": return .resolution
        case "camera": return .camera
        case "format": return .format
        case "trigger": return .trigger
        case "counter": return .counter
        case "id": return .id
        default:
            if name.hasPrefix("datetime:"), name.count > 9 { return .datetime(String(name.dropFirst(9))) }
            if name.hasPrefix("form."), FormField.isKey(String(name.dropFirst(5))) { return .form(String(name.dropFirst(5))) }
            throw .unknown(name)
        }
    }

    public var formKeys: [String] {
        pieces.compactMap { if case .value(.form(let key)) = $0 { key } else { nil } }
    }

    public var hasPlaceholders: Bool { pieces.contains { if case .value = $0 { true } else { false } } }

    static func value(_ p: Placeholder, _ f: SnapFacts, _ format: ImageFormat) -> String {
        func date(_ pattern: String) -> String { DateStamp.string(f.taken, pattern, zone: TimeZone(identifier: f.zone) ?? .current) }
        return switch p {
        case .date: date("yyyy-MM-dd")
        case .time: date("HH-mm-ss")
        case .datetime(let pattern): date(pattern)
        case .width: String(f.width)
        case .height: String(f.height)
        case .resolution: "\(f.width)x\(f.height)"
        case .camera: f.camera
        case .format: format.fileExtension
        case .trigger: f.trigger.rawValue
        case .counter: String(f.counter)
        case .id: f.id.uuidString.lowercased()
        case .form(let key): f.form[key] ?? ""
        }
    }

    /// The result, with every value made safe for where it goes. The template's own text is left alone.
    func render(_ facts: SnapFacts, _ format: ImageFormat, safe: (String) -> String) -> String {
        pieces.map { piece in
            switch piece {
            case .text(let t): t
            case .value(let p): safe(Self.value(p, facts, format))
            }
        }.joined()
    }

    /// Plain brackets doubled, so the text means itself in a template.
    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "{", with: "{{").replacingOccurrences(of: "}", with: "}}")
    }
}

// MARK: Values that can come from a barcode

/// Values can be typed by anyone or read from any barcode, so each place they go to has its own rule.
enum Safe {
    private static let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)

    static func url(_ value: String) -> String {
        value.utf8.map { unreserved.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", $0) }.joined()
    }

    /// Without line breaks or other control characters, so a value can't add a header.
    static func header(_ value: String) -> String {
        let kept = value.unicodeScalars.compactMap { s -> UnicodeScalar? in
            if s == "\t" { return " " }
            return s.properties.generalCategory == .control || s.value == 0x2028 || s.value == 0x2029 ? nil : s
        }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
    }

    /// Part of a file name: no separators, control or invisible characters.
    static func name(_ value: String) -> String {
        let kept = value.unicodeScalars.compactMap { s -> UnicodeScalar? in
            if "/\\:".unicodeScalars.contains(s) { return "-" }
            switch s.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return nil
            default: return s
            }
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// One whole path component. Without its leading dots it can't be hidden, or be `..`.
    static func component(_ text: String, limit: Int) -> String {
        var s = Substring(name(text))
        while let c = s.first, c == "." || c.isWhitespace { s.removeFirst() }
        while s.utf8.count > limit { s.removeLast() }
        while let c = s.last, c == "." || c.isWhitespace { s.removeLast() }
        return s.isEmpty ? "_" : String(s)
    }
}

public extension Template {
    /// The path inside the chosen folder, with the format's extension on the last part. Only the template's own slashes make subfolders.
    func path(_ facts: SnapFacts, _ format: ImageFormat) -> [String] {
        var parts = [""]
        for piece in pieces {
            switch piece {
            case .text(let t):
                let split = t.components(separatedBy: "/")
                parts[parts.count - 1] += split[0]
                parts += split.dropFirst()
            case .value(let p): parts[parts.count - 1] += Safe.name(Self.value(p, facts, format))
            }
        }
        let folders = parts.dropLast().filter { !$0.isEmpty }.map { Safe.component($0, limit: 200) }
        let ending = ".\(format.fileExtension)"
        var last = parts.last!
        if last.lowercased().hasSuffix(ending) { last.removeLast(ending.count) }
        return folders + [Safe.component(last, limit: 200) + ending]
    }

    /// The name of an uploaded file: one part, whatever the template says.
    func fileName(_ facts: SnapFacts, _ format: ImageFormat) -> String { path(facts, format).joined(separator: "-") }

    func header(_ facts: SnapFacts, _ format: ImageFormat) -> String { render(facts, format, safe: Safe.header) }
    func plain(_ facts: SnapFacts, _ format: ImageFormat) -> String { render(facts, format) { $0 } }
    func query(_ facts: SnapFacts, _ format: ImageFormat) -> String { render(facts, format, safe: Safe.url) }

    /// A URL without its query. A value can't become a `.` or `..` step in the path.
    func url(_ facts: SnapFacts, _ format: ImageFormat) -> String {
        var parts: [(text: String, hasValue: Bool)] = [("", false)]
        for piece in pieces {
            switch piece {
            case .text(let t):
                let split = t.components(separatedBy: "/")
                parts[parts.count - 1].text += split[0]
                parts += split.dropFirst().map { ($0, false) }
            case .value(let p):
                parts[parts.count - 1].text += Safe.url(Self.value(p, facts, format))
                parts[parts.count - 1].hasValue = true
            }
        }
        return parts.map { part in
            let bare = part.text.replacingOccurrences(of: "%2E", with: ".", options: .caseInsensitive)
            return part.hasValue && (bare == "." || bare == "..") ? String(repeating: "_", count: bare.count) : part.text
        }.joined(separator: "/")
    }
}
