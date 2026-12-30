import Foundation

public enum SendOutcome: Equatable, Sendable {
    case sent(status: Int)
    /// Written to a folder, under this path inside it.
    case saved(String)
    /// Worth another try. `after` is the server's Retry-After, in seconds.
    case retry(reason: String, after: TimeInterval?)
    case failed(reason: String)
}

public protocol Sending: Sendable {
    func send(_ parcel: Parcel, image: Data, to destination: Destination) async -> SendOutcome
}

/// Hands each picture to the sender for its kind of destination.
public struct AnySender: Sending {
    private let http: HTTPSender
    private let folder = FolderSender()

    public init(vault: Vault) { http = HTTPSender(vault: vault) }

    public func send(_ parcel: Parcel, image: Data, to destination: Destination) async -> SendOutcome {
        switch destination.kind {
        case .url: await http.send(parcel, image: image, to: destination)
        case .folder: await folder.send(parcel, image: image, to: destination)
        }
    }
}

public struct RetryPolicy: Sendable {
    public var base: TimeInterval
    public var cap: TimeInterval
    /// Each wait is stretched or shortened by up to this fraction.
    public var jitter: Double

    public init(base: TimeInterval = 5, cap: TimeInterval = 300, jitter: Double = 0.2) {
        self.base = base
        self.cap = cap
        self.jitter = jitter
    }

    /// The wait after `failures` failures in a row. `random` is 0 to 1.
    public func delay(failures: Int, random: Double) -> TimeInterval {
        let plain = min(cap, base * pow(2, Double(min(max(failures, 1), 32) - 1)))
        return min(cap, plain * (1 - jitter + 2 * jitter * random))
    }

    public static func outcome(status: Int, retryAfter: String?, now: Date = Date()) -> SendOutcome {
        switch status {
        case 200..<300: .sent(status: status)
        case 408, 429, 500..<600: .retry(reason: "HTTP \(status)", after: retryAfter.flatMap { seconds($0, now: now) })
        case 300..<400: .failed(reason: "HTTP \(status), redirects aren't followed")
        default: .failed(reason: "HTTP \(status)")
        }
    }

    /// Retry-After as seconds or as an HTTP date.
    public static func seconds(_ header: String, now: Date = Date()) -> TimeInterval? {
        let text = header.trimmingCharacters(in: .whitespaces)
        if let n = Double(text), n.isFinite { return n >= 0 ? n : nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }
}

public struct HTTPSender: Sending {
    private let vault: Vault

    public init(vault: Vault) { self.vault = vault }

    /// Following a redirect could hand the secret headers to another server, or turn a POST into a GET.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    public func send(_ parcel: Parcel, image: Data, to destination: Destination) async -> SendOutcome {
        let secrets: DestinationSecrets
        do { secrets = try await vault.secrets(for: destination) } catch { return .retry(reason: "Can't read the Keychain", after: nil) }
        guard secrets.belong(to: destination) else { return .retry(reason: "The secrets are for another server, save the destination again", after: nil) }
        guard let request = RequestBuilder.request(parcel, image: image, to: destination, secrets: secrets) else { return .failed(reason: "The URL or a placeholder isn't valid") }
        let config = URLSessionConfiguration.ephemeral
        // For the whole exchange, so a server that trickles bytes can't hold the queue.
        config.timeoutIntervalForResource = destination.timeout
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            // Only the status and headers matter: the reply's body isn't read.
            let (_, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed(reason: "Not an HTTP reply") }
            return RetryPolicy.outcome(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        } catch {
            return .retry(reason: Self.reason(error), after: nil)
        }
    }

    /// Our own words, because system errors can carry the full URL.
    static func reason(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .timedOut: "Timed out"
        case .cannotFindHost, .dnsLookupFailed: "Server not found"
        case .cannotConnectToHost: "Can't connect"
        case .notConnectedToInternet, .dataNotAllowed: "No network"
        case .networkConnectionLost: "Connection lost"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: "Can't make a secure connection"
        case .appTransportSecurityRequiresSecureConnection: "macOS blocked plain HTTP"
        default: "Network error"
        }
    }
}
