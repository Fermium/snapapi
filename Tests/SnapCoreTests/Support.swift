import CoreGraphics
import Foundation
import Network
import os
import Testing
@testable import SnapCore

/// A real HTTP server on 127.0.0.1 that answers from a script.
final class TestServer: Sendable {
    struct Request: Sendable {
        var method = ""
        var target = ""
        var headers: [String: String] = [:]
        var body = Data()
        var at = Date()
    }

    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        /// Seconds before answering. nil never answers.
        var delay: Double? = 0
    }

    private let listener: NWListener
    private let log = OSAllocatedUnfairLock<[Request]>(initialState: [])
    private let script: @Sendable (Int, Request) -> Reply
    private let queue = DispatchQueue(label: "test-server")
    let port: Int

    init(_ script: @escaping @Sendable (Int, Request) -> Reply = { _, _ in Reply() }) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        self.script = script
        let handlers = OSAllocatedUnfairLock<(@Sendable (NWConnection) -> Void)?>(initialState: nil)
        listener.newConnectionHandler = { c in handlers.withLock { $0 }?(c) }
        let queue = queue
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: Int(listener.port!.rawValue))
                case .failed(let e):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: e)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        handlers.withLock { $0 = { [weak self] c in self?.serve(c) } }
    }

    deinit { listener.cancel() }

    var requests: [Request] { log.withLock { $0 } }
    var url: String { "http://127.0.0.1:\(port)/upload" }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, _ in
            guard let self else { return c.cancel() }
            let all = sofar + (data ?? Data())
            if let request = Self.parse(all) { self.answer(c, request) } else if done { c.cancel() } else { self.read(c, all) }
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        var r = Request(method: String(first[0]), target: String(first[1]))
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            r.headers[pair[0].lowercased()] = pair.count > 1 ? pair[1].trimmingCharacters(in: .whitespaces) : ""
        }
        r.body = data[split.upperBound...]
        guard r.body.count >= Int(r.headers["content-length"] ?? "0")! else { return nil }
        r.body = Data(r.body)
        return r
    }

    private func answer(_ c: NWConnection, _ request: Request) {
        let index = log.withLock { $0.append(request); return $0.count - 1 }
        let reply = script(index, request)
        guard let delay = reply.delay else { return }
        var head = "HTTP/1.1 \(reply.status) X\r\nContent-Length: 0\r\nConnection: close\r\n"
        for (k, v) in reply.headers { head += "\(k): \(v)\r\n" }
        let bytes = Data((head + "\r\n").utf8)
        queue.asyncAfter(deadline: .now() + delay) {
            c.send(content: bytes, completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

struct TimedOut: Error {}

/// Polls until `check` is true.
func until(_ seconds: Double = 30, _ check: () async -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while !(await check()) {
        if Date() > end { throw TimedOut() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

func scratch() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cam-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]
    private let row: Int

    init(_ image: CGImage) {
        let c = Pipeline.context(image.width, image.height, alpha: .noneSkipLast)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        (width, height, row) = (image.width, image.height, c.bytesPerRow)
        bytes = Array(UnsafeRawBufferPointer(start: c.data!, count: c.bytesPerRow * image.height))
    }

    /// Red, green and blue at a point counted from the top left.
    subscript(x: Int, y: Int) -> [Int] { (0..<3).map { Int(bytes[y * row + x * 4 + $0]) } }

    func isNear(_ x: Int, _ y: Int, _ rgb: [Int], within: Int = 40) -> Bool { zip(self[x, y], rgb).allSatisfy { abs($0 - $1) <= within } }
}

let red = [255, 0, 0], green = [0, 255, 0], blue = [0, 0, 255], white = [255, 255, 255], black = [0, 0, 0]

func solid(_ w: Int, _ h: Int, _ r: Double, _ g: Double, _ b: Double) -> CGImage {
    let c = Pipeline.context(w, h, alpha: .premultipliedLast)!
    c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return c.makeImage()!
}

/// Collects what the deliverer reports.
actor Reports {
    private(set) var all: [(capture: UUID, destination: UUID, delivery: Delivery)] = []
    func add(_ c: UUID, _ d: UUID, _ x: Delivery) { all.append((c, d, x)) }
    func last(_ capture: UUID) -> Delivery? { all.last { $0.capture == capture }?.delivery }
    func states(_ capture: UUID) -> [Delivery.State] { all.filter { $0.capture == capture }.map(\.delivery.state) }
}

/// CI minutes on a Mac are expensive, and a stuck run would last until the job's own limit. This stops it after 3 minutes
/// and prints what every thread was doing. It is a plain thread, so it works even when Swift's shared threads are stuck.
@Suite struct Watchdog {
    @Test func startsForTheWholeRun() {
        // Writes nothing: when nobody reads the tests' output any more, printing would block as well.
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 200)
            _exit(1)
        }
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 180)
            FileHandle.standardError.write(Data("error: the tests are stuck, stopping\n".utf8))
            let sample = Process()
            sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sample.arguments = ["\(getpid())", "1", "-mayDie"]
            try? sample.run()
            Thread.sleep(forTimeInterval: 15)
            _exit(1)
        }
    }
}
