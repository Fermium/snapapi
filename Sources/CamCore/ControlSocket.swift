import Darwin
import Foundation
import os

/// How the camtoapi command reaches the app: a Unix socket only this user can open, so it needs no token.
/// One JSON line each way: a `ControlRequest`, then a `ControlReply`.
public struct ControlRequest: Codable, Sendable {
    public var command: CommandName
    public var wait: Bool?
    public var values: [String: String]?
    public var scannedText: String?

    public init(command: CommandName, wait: Bool? = nil, values: [String: String]? = nil, scannedText: String? = nil) {
        self.values = values
        self.scannedText = scannedText
        self.command = command
        self.wait = wait
    }
}

public struct ControlReply: Codable, Sendable {
    /// The command's JSON, as text.
    public var result: String?
    public var error: CommandError?

    public init(result: String? = nil, error: CommandError? = nil) {
        self.result = result
        self.error = error
    }
}

public enum ControlSocket {
    public enum Failure: Error, Equatable {
        case notRunning
        case alreadyRunning
        case pathTooLong
        case system(Int32)
        case badReply
    }

    public static func url(support: URL) -> URL { support.appendingPathComponent("control.sock") }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func make() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.system(errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    static func setTimeout(_ fd: Int32, _ option: Int32, _ seconds: Int) {
        var t = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, option, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    static func readLine(_ fd: Int32, limit: Int) -> Data? {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while out.count <= limit {
            let n = read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            if let end = buffer[..<n].firstIndex(of: 10) {
                out.append(contentsOf: buffer[..<end])
                return out
            }
            out.append(contentsOf: buffer[..<n])
        }
        return nil
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                sent += n
            }
            return true
        }
    }

    static func connect(_ path: String) throws -> Int32 {
        let fd = try make()
        let result = try withAddress(path) { Darwin.connect(fd, $0, $1) }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw code == ENOENT || code == ECONNREFUSED ? Failure.notRunning : Failure.system(code)
        }
        return fd
    }

    /// Sends one command and waits for the reply. Blocks.
    public static func call(_ request: ControlRequest, at url: URL) throws -> ControlReply {
        let fd = try connect(url.path)
        defer { close(fd) }
        guard writeAll(fd, try WireJSON.encode(request, pretty: false) + Data([10])) else { throw Failure.notRunning }
        guard let line = readLine(fd, limit: 4_000_000), let reply = try? WireJSON.decode(ControlReply.self, from: line) else { throw Failure.badReply }
        return reply
    }
}

public final class ControlServer: Sendable {
    public typealias Handler = @Sendable (ControlRequest) async -> ControlReply
    private let url: URL
    private let handler: Handler
    private let socket = OSAllocatedUnfairLock<Int32>(initialState: -1)

    public init(url: URL, handler: @escaping Handler) {
        self.url = url
        self.handler = handler
    }

    /// Throws `alreadyRunning` when another copy of the app answers on the socket.
    public func start() throws {
        try PrivateFiles.folder(url.deletingLastPathComponent())
        if let other = try? ControlSocket.connect(url.path) {
            close(other)
            throw ControlSocket.Failure.alreadyRunning
        }
        unlink(url.path)
        let fd = try ControlSocket.make()
        // The folder is private already. The mode covers the socket itself.
        let bound = try ControlSocket.withAddress(url.path) { bind(fd, $0, $1) }
        guard bound == 0, chmod(url.path, 0o600) == 0, listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            throw ControlSocket.Failure.system(code)
        }
        socket.withLock { $0 = fd }
        let handler = handler
        Thread.detachNewThread { [socket] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    if socket.withLock({ $0 }) != fd { return }
                    usleep(100_000)
                    continue
                }
                Self.serve(client, handler)
            }
        }
    }

    private static func serve(_ fd: Int32, _ handler: @escaping Handler) {
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { close(fd); return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        ControlSocket.setTimeout(fd, SO_RCVTIMEO, 5)
        ControlSocket.setTimeout(fd, SO_SNDTIMEO, 5)
        DispatchQueue.global().async {
            guard let line = ControlSocket.readLine(fd, limit: 65_536) else { close(fd); return }
            Task {
                let reply: ControlReply
                if let request = try? WireJSON.decode(ControlRequest.self, from: line) {
                    reply = await handler(request)
                } else {
                    reply = ControlReply(error: CommandError(code: "bad_request", message: "Unknown command"))
                }
                if let data = try? WireJSON.encode(reply, pretty: false) { _ = ControlSocket.writeAll(fd, data + Data([10])) }
                close(fd)
            }
        }
    }

    public func stop() {
        let fd = socket.withLock { s -> Int32 in
            defer { s = -1 }
            return s
        }
        guard fd >= 0 else { return }
        shutdown(fd, SHUT_RDWR)
        close(fd)
        unlink(url.path)
    }
}
