import Foundation

public enum HTTPMethod: String, Codable, CaseIterable, Sendable {
    case post = "POST"
    case put = "PUT"
}

public enum BodyKind: String, Codable, CaseIterable, Sendable {
    case multipart
    case raw
}

public enum FailurePolicy: String, Codable, CaseIterable, Sendable {
    case drop
    case queue
}

public struct HeaderName: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

public enum DestinationKind: String, Codable, Sendable {
    case url, folder
}

/// Where a snapshot goes. This is what settings.json holds, so nothing secret belongs here: the URL has
/// no query, and headers and parameters have only their names. The rest is a `DestinationSecrets` in the Keychain.
/// The URL, the file name, header values and parameter values are templates.
public struct Destination: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: DestinationKind
    public var name: String
    /// The path of a folder destination.
    public var folder: String
    /// Empty means the plain name the first builds used.
    public var fileName: String
    public var url: String
    public var method: HTTPMethod
    public var body: BodyKind
    public var fieldName: String
    public var headers: [HeaderName]
    /// Sent as form fields next to the file, or in the query when the body is the image.
    public var parameters: [HeaderName]
    /// The form fields its templates use, to notice when one is gone without reading the Keychain.
    public var formKeys: [String]
    /// Whether the URL has a query and which rows have a value, so that can be shown without reading the Keychain.
    public var hasQuery: Bool
    public var valued: Set<UUID>
    public var timeout: Double
    public var encoding: Encoding
    public var onFailure: FailurePolicy
    /// How long an image may keep retrying, in seconds, before it is given up.
    public var maxRetryTime: Double

    public static let folderFileName = "{datetime:yyyy-MM-dd_HH-mm-ss}"

    public init(id: UUID = UUID(), kind: DestinationKind = .url, name: String = "", folder: String = "", fileName: String = "", url: String = "", method: HTTPMethod = .post, body: BodyKind = .multipart,
                fieldName: String = "file", headers: [HeaderName] = [], parameters: [HeaderName] = [], formKeys: [String] = [], hasQuery: Bool = false, valued: Set<UUID> = [], timeout: Double = 30, encoding: Encoding = Encoding(),
                onFailure: FailurePolicy = .queue, maxRetryTime: Double = 3600) {
        self.id = id
        self.kind = kind
        self.name = name
        self.folder = folder
        self.fileName = fileName
        self.url = url
        self.method = method
        self.body = body
        self.fieldName = fieldName
        self.headers = headers
        self.parameters = parameters
        self.formKeys = formKeys
        self.hasQuery = hasQuery
        self.valued = valued
        self.timeout = timeout
        self.encoding = encoding
        self.onFailure = onFailure
        self.maxRetryTime = maxRetryTime
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Destination()
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  kind: try c.decodeIfPresent(DestinationKind.self, forKey: .kind) ?? d.kind,
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? d.name,
                  folder: try c.decodeIfPresent(String.self, forKey: .folder) ?? d.folder,
                  fileName: try c.decodeIfPresent(String.self, forKey: .fileName) ?? d.fileName,
                  url: try c.decodeIfPresent(String.self, forKey: .url) ?? d.url,
                  method: try c.decodeIfPresent(HTTPMethod.self, forKey: .method) ?? d.method,
                  body: try c.decodeIfPresent(BodyKind.self, forKey: .body) ?? d.body,
                  fieldName: try c.decodeIfPresent(String.self, forKey: .fieldName) ?? d.fieldName,
                  headers: try c.decodeIfPresent([HeaderName].self, forKey: .headers) ?? d.headers,
                  parameters: try c.decodeIfPresent([HeaderName].self, forKey: .parameters) ?? d.parameters,
                  formKeys: try c.decodeIfPresent([String].self, forKey: .formKeys) ?? d.formKeys,
                  hasQuery: try c.decodeIfPresent(Bool.self, forKey: .hasQuery) ?? d.hasQuery,
                  valued: try c.decodeIfPresent(Set<UUID>.self, forKey: .valued) ?? d.valued,
                  timeout: try c.decodeIfPresent(Double.self, forKey: .timeout) ?? d.timeout,
                  encoding: try c.decodeIfPresent(Encoding.self, forKey: .encoding) ?? d.encoding,
                  onFailure: try c.decodeIfPresent(FailurePolicy.self, forKey: .onFailure) ?? d.onFailure,
                  maxRetryTime: try c.decodeIfPresent(Double.self, forKey: .maxRetryTime) ?? d.maxRetryTime)
    }

    public var title: String {
        if !name.isEmpty { return name }
        return kind == .folder ? (folder as NSString).lastPathComponent : URLTemplate(url).host ?? url
    }

    /// The first form field its templates use that the form no longer has.
    public func missingKey(_ keys: Set<String>) -> String? { formKeys.first { !keys.contains($0) } }
}

/// A URL template taken apart by hand: a URL parser would turn the curly brackets into %7B.
struct URLTemplate {
    var scheme: String?
    /// Host and port, with the login if there is one.
    var authority = ""
    /// Everything before the query.
    var base: String
    var query: String?

    init(_ text: String) {
        var depth = false, queryAt: String.Index?, end = text.endIndex
        // A ? or # inside a placeholder belongs to the placeholder.
        for i in text.indices {
            switch text[i] {
            case "{": depth = true
            case "}": depth = false
            case "?" where !depth && queryAt == nil: queryAt = i
            case "#" where !depth: end = i
            default: break
            }
            if end != text.endIndex { break }
        }
        base = String(text[..<min(queryAt ?? end, end)])
        query = queryAt.flatMap { $0 < end ? String(text[text.index(after: $0)..<end]) : nil }
        if let slashes = base.range(of: "://") {
            scheme = base[..<slashes.lowerBound].lowercased()
            authority = String(base[slashes.upperBound...].prefix { $0 != "/" })
        }
    }

    private var parts: URLComponents? { URLComponents(string: "\(scheme ?? "")://\(authority)") }
    var host: String? { parts?.host.flatMap { $0.isEmpty ? nil : $0.lowercased() } }

    /// Like https://example.com:443.
    var server: String? {
        guard let scheme, ["http", "https"].contains(scheme), let host else { return nil }
        return "\(scheme)://\(host):\(parts?.port ?? (scheme == "https" ? 443 : 80))"
    }
}

public struct DestinationSecrets: Codable, Hashable, Sendable {
    /// The server these were entered for, like https://example.com:8443. They are sent nowhere else, even if
    /// settings.json is edited or a retry crosses a change of URL.
    public var server: String?
    public var query: String?
    public var headers: [UUID: String]
    public var parameters: [UUID: String]

    private enum CodingKeys: String, CodingKey { case server, query, headers, parameters }

    public init(server: String? = nil, query: String? = nil, headers: [UUID: String] = [:], parameters: [UUID: String] = [:]) {
        self.server = server
        self.query = query
        self.headers = headers
        self.parameters = parameters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server = try c.decodeIfPresent(String.self, forKey: .server)
        query = try c.decodeIfPresent(String.self, forKey: .query)
        headers = try c.decode([UUID: String].self, forKey: .headers)
        if let p = try c.decodeIfPresent([UUID: String].self, forKey: .parameters) {
            parameters = p
        } else {
            // Saved by the first builds, before templates: a curly bracket in there is only a curly bracket.
            parameters = [:]
            query = query.map(Template.escaped)
            headers = headers.mapValues(Template.escaped)
        }
    }

    public var isEmpty: Bool { query == nil && headers.isEmpty && parameters.isEmpty }

    public func belong(to destination: Destination) -> Bool { isEmpty || server == Self.server(of: destination.url) }

    static func server(of url: String) -> String? { URLTemplate(url).server }
}

public enum DestinationProblem: Error, Hashable, Sendable {
    case url, login, serverTemplate, headerName, headerValue, reservedHeader, fieldName, parameterName, folder, fileName
    case template(Template.Problem)

    public var message: String {
        switch self {
        case .url: "Enter an http or https URL"
        case .login: "Put the login in a header, not in the URL"
        case .serverTemplate: "Placeholders can't be in the server part of the URL"
        case .headerName: "A header name isn't valid"
        case .headerValue: "A header value has a line break"
        case .reservedHeader: "Host, Content-Length and Content-Type are set for you"
        case .fieldName: "Enter a file field name"
        case .parameterName: "A parameter has no name"
        case .folder: "Choose a folder"
        case .fileName: "Enter a file name"
        case .template(let problem): problem.message
        }
    }
}

/// What the form edits: a destination with its secrets joined back in.
public struct DestinationDraft: Hashable, Sendable {
    public var destination: Destination
    public var url: String
    public var values: [UUID: String]

    public init(_ destination: Destination = Destination(), secrets: DestinationSecrets = DestinationSecrets()) {
        self.destination = destination
        url = destination.url + (secrets.query.map { "?" + $0 } ?? "")
        values = secrets.headers.merging(secrets.parameters) { a, _ in a }
    }

    /// Forgets every value when the URL now points to another server. For callers that may not see the values:
    /// they could otherwise have them sent to a server of their own.
    public mutating func dropValuesIfServerChanged(from old: Destination) {
        guard DestinationSecrets.server(of: url) != DestinationSecrets.server(of: old.url) else { return }
        values = [:]
        // The query of the old address. A new one given with the new address stays.
        if url.hasPrefix(old.url) { url = old.url }
    }

    /// Splits the draft into what goes in settings.json and what goes in the Keychain. `formKeys` are the fields the form has now.
    public func validated(formKeys: Set<String> = []) throws(DestinationProblem) -> (Destination, DestinationSecrets) {
        var d = destination, used: [String] = []
        func check(_ text: String) throws(DestinationProblem) {
            do { used += try Template(text, formKeys: formKeys).formKeys } catch { throw .template(error) }
        }
        d.name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        d.fileName = d.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        try check(d.fileName)

        if d.kind == .folder {
            guard d.folder.hasPrefix("/") else { throw .folder }
            guard !d.fileName.isEmpty, !d.fileName.hasSuffix("/") else { throw .fileName }
            (d.url, d.headers, d.parameters, d.hasQuery, d.valued) = ("", [], [], false, [])
            d.formKeys = Array(Set(used)).sorted()
            return (d, DestinationSecrets())
        }

        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = URLTemplate(text)
        if parts.authority.contains(where: { $0 == "{" || $0 == "}" }) { throw .serverTemplate }
        guard let server = parts.server, !text.contains(where: \.isWhitespace) || text.contains("{") else { throw .url }
        guard !parts.authority.contains("@") else { throw .login }
        try check(parts.base)
        try check(parts.query ?? "")
        d.url = parts.base
        d.folder = ""
        d.fieldName = d.fieldName.trimmingCharacters(in: .whitespacesAndNewlines)
        if d.body == .multipart, d.fieldName.isEmpty || d.fieldName.contains(where: \.isNewline) { throw .fieldName }
        d.timeout = min(max(d.timeout, 1), 600)

        let values = values
        func rows(_ list: [HeaderName]) -> [HeaderName] {
            list.map { HeaderName(id: $0.id, name: $0.name.trimmingCharacters(in: .whitespaces)) }
                .filter { !$0.name.isEmpty || !(values[$0.id] ?? "").isEmpty }
        }
        d.headers = rows(d.headers)
        var headers: [UUID: String] = [:], parameters: [UUID: String] = [:]
        for header in d.headers {
            guard Self.isToken(header.name) else { throw .headerName }
            guard !["host", "content-length", "content-type"].contains(header.name.lowercased()) else { throw .reservedHeader }
            let value = (values[header.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\t" || $0.value == 127 }) else { throw .headerValue }
            try check(value)
            headers[header.id] = value
        }
        d.parameters = rows(d.parameters)
        for parameter in d.parameters {
            guard !parameter.name.isEmpty, !parameter.name.contains(where: \.isNewline) else { throw .parameterName }
            let value = values[parameter.id] ?? ""
            try check(value)
            parameters[parameter.id] = value
        }
        d.formKeys = Array(Set(used)).sorted()
        d.hasQuery = parts.query?.isEmpty == false
        d.valued = Set(headers.merging(parameters) { a, _ in a }.filter { !$0.value.isEmpty }.keys)
        return (d, DestinationSecrets(server: server, query: parts.query?.isEmpty == false ? parts.query : nil, headers: headers, parameters: parameters))
    }

    static func isToken(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { s in
            s.isASCII && (s.properties.isAlphabetic || ("0"..."9").contains(s) || "!#$%&'*+-.^_`|~".unicodeScalars.contains(s))
        }
    }
}

/// One encoded picture on its way to one destination.
public struct Parcel: Codable, Hashable, Sendable {
    public var capture: UUID
    public var taken: Date
    public var format: ImageFormat
    /// nil only in a queue left by the first builds.
    public var facts: SnapFacts?

    public init(capture: UUID, taken: Date, format: ImageFormat, facts: SnapFacts? = nil) {
        self.capture = capture
        self.taken = taken
        self.format = format
        self.facts = facts
    }

    /// The name used when a destination has no template.
    public var plainName: String {
        "snap-\(DateStamp.string(taken, "yyyyMMdd'T'HHmmss'Z'", zone: .gmt)).\(format.fileExtension)"
    }

    var known: SnapFacts { facts ?? SnapFacts(id: capture, taken: taken, width: 0, height: 0, camera: "", trigger: .manual, counter: 0) }
}

public enum RequestBuilder {
    public static let userAgent = "SnapAPI"

    private static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
    }

    /// nil when a template or the URL it makes isn't valid.
    public static func request(_ parcel: Parcel, image: Data, to destination: Destination, secrets: DestinationSecrets,
                               boundary: String = "cam-\(UUID().uuidString)") -> URLRequest? {
        let facts = parcel.known, format = parcel.format
        guard let base = try? Template(destination.url), let queryTemplate = try? Template(secrets.query ?? ""),
              let fileTemplate = try? Template(destination.fileName) else { return nil }
        var query = secrets.query == nil ? [] : [queryTemplate.query(facts, format)]
        var fields: [(String, String)] = []
        for parameter in destination.parameters {
            guard let value = try? Template(secrets.parameters[parameter.id] ?? "") else { return nil }
            if destination.body == .raw {
                query.append("\(Safe.url(parameter.name))=\(Safe.url(value.plain(facts, format)))")
            } else {
                fields.append((parameter.name, value.plain(facts, format)))
            }
        }
        let text = base.url(facts, format) + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))
        // The values can't reach the server's name: placeholders aren't allowed there, and this checks the result.
        guard let url = URL(string: text), DestinationSecrets.server(of: destination.url) != nil,
              DestinationSecrets.server(of: text) == DestinationSecrets.server(of: destination.url) else { return nil }
        let fileName = destination.fileName.isEmpty ? parcel.plainName : fileTemplate.fileName(facts, format)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: destination.timeout)
        request.httpMethod = destination.method.rawValue
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // The same on every retry, so a server that got the image but lost the reply can tell.
        request.setValue(parcel.capture.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        for header in destination.headers {
            guard let value = try? Template(secrets.headers[header.id] ?? "") else { return nil }
            request.setValue(value.header(facts, format), forHTTPHeaderField: header.name)
        }
        switch destination.body {
        case .raw:
            request.setValue(format.mimeType, forHTTPHeaderField: "Content-Type")
            request.httpBody = image
        case .multipart:
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            // Fields first: some servers, like S3, ignore what follows the file.
            for (name, value) in fields {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(name))\"\r\n\r\n\(value)\r\n".utf8))
            }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(destination.fieldName))\"; filename=\"\(quoted(fileName))\"\r\nContent-Type: \(format.mimeType)\r\n\r\n".utf8))
            body.append(image)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            request.httpBody = body
        }
        return request
    }
}

enum DateStamp {
    static func string(_ date: Date, _ format: String, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        return f.string(from: date)
    }
}
