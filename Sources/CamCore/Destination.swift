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

/// Where a snapshot goes. This is what settings.json holds, so nothing secret belongs here: the URL has
/// no query, and headers have only their names. The rest is a `DestinationSecrets` in the Keychain.
public struct Destination: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var url: String
    public var method: HTTPMethod
    public var body: BodyKind
    public var fieldName: String
    public var headers: [HeaderName]
    public var timeout: Double
    public var encoding: Encoding
    public var onFailure: FailurePolicy
    /// How long an image may keep retrying, in seconds, before it is given up.
    public var maxRetryTime: Double

    public init(id: UUID = UUID(), name: String = "", url: String = "", method: HTTPMethod = .post, body: BodyKind = .multipart,
                fieldName: String = "file", headers: [HeaderName] = [], timeout: Double = 30, encoding: Encoding = Encoding(),
                onFailure: FailurePolicy = .queue, maxRetryTime: Double = 3600) {
        self.id = id
        self.name = name
        self.url = url
        self.method = method
        self.body = body
        self.fieldName = fieldName
        self.headers = headers
        self.timeout = timeout
        self.encoding = encoding
        self.onFailure = onFailure
        self.maxRetryTime = maxRetryTime
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Destination()
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? d.name,
                  url: try c.decode(String.self, forKey: .url),
                  method: try c.decodeIfPresent(HTTPMethod.self, forKey: .method) ?? d.method,
                  body: try c.decodeIfPresent(BodyKind.self, forKey: .body) ?? d.body,
                  fieldName: try c.decodeIfPresent(String.self, forKey: .fieldName) ?? d.fieldName,
                  headers: try c.decodeIfPresent([HeaderName].self, forKey: .headers) ?? d.headers,
                  timeout: try c.decodeIfPresent(Double.self, forKey: .timeout) ?? d.timeout,
                  encoding: try c.decodeIfPresent(Encoding.self, forKey: .encoding) ?? d.encoding,
                  onFailure: try c.decodeIfPresent(FailurePolicy.self, forKey: .onFailure) ?? d.onFailure,
                  maxRetryTime: try c.decodeIfPresent(Double.self, forKey: .maxRetryTime) ?? d.maxRetryTime)
    }

    public var title: String { name.isEmpty ? (URL(string: url)?.host() ?? url) : name }
}

public struct DestinationSecrets: Codable, Hashable, Sendable {
    /// The server these were entered for, like https://example.com:8443. They are sent nowhere else, even if
    /// settings.json is edited or a retry crosses a change of URL.
    public var server: String?
    public var query: String?
    public var headers: [UUID: String]

    public init(server: String? = nil, query: String? = nil, headers: [UUID: String] = [:]) {
        self.server = server
        self.query = query
        self.headers = headers
    }

    public var isEmpty: Bool { query == nil && headers.isEmpty }

    public func belong(to destination: Destination) -> Bool { isEmpty || server == Self.server(of: destination.url) }

    static func server(of url: String) -> String? {
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased() else { return nil }
        return "\(scheme)://\(host):\(parts.port ?? (scheme == "https" ? 443 : 80))"
    }
}

public enum DestinationProblem: String, Error, Sendable {
    case url = "Enter an http or https URL"
    case login = "Put the login in a header, not in the URL"
    case headerName = "A header name isn't valid"
    case headerValue = "A header value has a line break"
    case reservedHeader = "Host, Content-Length and Content-Type are set for you"
    case fieldName = "Enter a file field name"
}

/// What the form edits: a destination with its secrets joined back in.
public struct DestinationDraft: Hashable, Sendable {
    public var destination: Destination
    public var url: String
    public var values: [UUID: String]

    public init(_ destination: Destination = Destination(), secrets: DestinationSecrets = DestinationSecrets()) {
        self.destination = destination
        url = destination.url + (secrets.query.map { "?" + $0 } ?? "")
        values = secrets.headers
    }

    /// Splits the draft into what goes in settings.json and what goes in the Keychain.
    public func validated() throws(DestinationProblem) -> (Destination, DestinationSecrets) {
        guard var parts = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(parts.scheme?.lowercased()), let host = parts.host, !host.isEmpty else { throw .url }
        guard parts.user == nil, parts.password == nil else { throw .login }
        let query = parts.percentEncodedQuery
        parts.percentEncodedQuery = nil
        parts.fragment = nil
        guard let clean = parts.string else { throw .url }

        var d = destination
        d.url = clean
        d.name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        d.fieldName = d.fieldName.trimmingCharacters(in: .whitespacesAndNewlines)
        if d.body == .multipart, d.fieldName.isEmpty || d.fieldName.contains(where: \.isNewline) { throw .fieldName }
        d.timeout = min(max(d.timeout, 1), 600)
        d.headers = d.headers.map { HeaderName(id: $0.id, name: $0.name.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.name.isEmpty || !(values[$0.id] ?? "").isEmpty }
        var kept: [UUID: String] = [:]
        for header in d.headers {
            guard Self.isToken(header.name) else { throw .headerName }
            guard !["host", "content-length", "content-type"].contains(header.name.lowercased()) else { throw .reservedHeader }
            let value = (values[header.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\t" || $0.value == 127 }) else { throw .headerValue }
            kept[header.id] = value
        }
        return (d, DestinationSecrets(server: DestinationSecrets.server(of: clean), query: query?.isEmpty == false ? query : nil, headers: kept))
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

    public init(capture: UUID, taken: Date, format: ImageFormat) {
        self.capture = capture
        self.taken = taken
        self.format = format
    }

    public var fileName: String {
        "snap-\(DateStamp.string(taken, "yyyyMMdd'T'HHmmss'Z'", zone: .gmt)).\(format.fileExtension)"
    }
}

public enum RequestBuilder {
    public static let userAgent = "CamToAPI"

    public static func request(_ parcel: Parcel, image: Data, to destination: Destination, secrets: DestinationSecrets,
                               boundary: String = "cam-\(UUID().uuidString)") -> URLRequest? {
        guard var parts = URLComponents(string: destination.url) else { return nil }
        parts.percentEncodedQuery = secrets.query
        guard let url = parts.url, ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: destination.timeout)
        request.httpMethod = destination.method.rawValue
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // The same on every retry, so a server that got the image but lost the reply can tell.
        request.setValue(parcel.capture.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        for header in destination.headers { request.setValue(secrets.headers[header.id] ?? "", forHTTPHeaderField: header.name) }
        switch destination.body {
        case .raw:
            request.setValue(parcel.format.mimeType, forHTTPHeaderField: "Content-Type")
            request.httpBody = image
        case .multipart:
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            let field = destination.fieldName.replacingOccurrences(of: "\"", with: "%22")
                .replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
            var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(parcel.fileName)\"\r\nContent-Type: \(parcel.format.mimeType)\r\n\r\n".utf8)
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
