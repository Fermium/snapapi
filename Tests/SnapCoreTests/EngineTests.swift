import CoreGraphics
import Foundation
import os
import Testing
@testable import SnapCore

/// Counts frames and can be slow or broken.
actor FakeCamera: FrameSource {
    private(set) var requests: [FrameRequest] = []
    var delay: Duration = .zero
    var error: CaptureError?
    func set(delay: Duration = .zero, error: CaptureError? = nil) { (self.delay, self.error) = (delay, error) }
    func frame(_ request: FrameRequest) async throws -> CGImage {
        requests.append(request)
        try await Task.sleep(for: delay)
        if let error { throw error }
        return SyntheticFrameSource.quadrants(width: 200, height: 100)!
    }
}

@Suite struct EngineTests {
    let folder = scratch()
    let camera = FakeCamera()

    private func make(_ settings: AppSettings) async -> (Engine, History, Deliverer) {
        let history = History(folder: folder.appendingPathComponent("history"), limit: 5)
        let deliverer = Deliverer(folder: folder.appendingPathComponent("queue"), sender: HTTPSender(vault: Vault(store: MemoryStore())),
                                  policy: RetryPolicy(base: 60, cap: 60)) { await history.update($0, $1, $2) }
        await deliverer.start(settings.destinations)
        return (Engine(source: camera, deliverer: deliverer, history: history, setup: { CaptureSetup(settings: settings) }), history, deliverer)
    }

    @Test func oneSnapReachesEveryDestinationInItsOwnFormat() async throws {
        let server = try await TestServer()
        var s = AppSettings()
        s.edit = Edit(crop: UnitRect(x: 0, y: 0, width: 0.5, height: 1), masks: [Mask(rect: UnitRect(x: 0, y: 0, width: 0.1, height: 0.2))])
        s.destinations = ImageFormat.allCases.map { Destination(name: $0.rawValue, url: server.url, body: .raw, encoding: Encoding(format: $0, quality: 0.9)) }
        let (engine, history, _) = await make(s)
        let record = try #require(try await engine.snap(.manual, wait: true))
        #expect((record.width, record.height) == (100, 100))
        #expect(record.sends.allSatisfy { $0.delivery.state == .sent })
        #expect(server.requests.count == 4)
        #expect(Set(server.requests.map { $0.headers["content-type"]! }) == ["image/jpeg", "image/png", "image/avif", "image/webp"])
        for r in server.requests {
            let p = Pixels(try #require(Pipeline.decode(r.body)))
            #expect((p.width, p.height) == (100, 100))
            #expect(p.isNear(5, 5, black))
            #expect(p.isNear(60, 20, red))
            #expect(p.isNear(60, 80, blue))
        }
        #expect(FileManager.default.fileExists(atPath: history.thumbnailURL(record.id).path))
    }

    @Test func waitReturnsWhenAFailedPictureIsQueued() async throws {
        let server = try await TestServer { _, _ in .init(status: 503) }
        var s = AppSettings()
        s.destinations = [Destination(url: server.url)]
        let (engine, _, deliverer) = await make(s)
        let record = try #require(try await engine.snap(.cli, wait: true))
        #expect(record.sends[0].delivery.state == .queued)
        #expect(record.sends[0].delivery.detail == "HTTP 503")
        // The next one joins the queue and returns at once.
        #expect(try await engine.snap(.cli, wait: true)?.sends[0].delivery.state == .queued)
        await deliverer.stop()
    }

    @Test func manualSnapsLineUpAndScheduledOnesSkip() async throws {
        await camera.set(delay: .milliseconds(150))
        let (engine, history, _) = await make(AppSettings())
        async let a = engine.snap(.manual)
        try await until { await camera.requests.count == 1 }
        async let b = engine.snap(.shortcut)
        #expect(try await engine.snap(.timer) == nil)
        #expect(try await engine.snap(.cron) == nil)
        #expect(try await a != nil)
        #expect(try await b != nil)
        #expect(await history.records.count == 2)
        #expect(await engine.isBusy == false)
    }

    @Test func aPreviewWaitsItsTurnAndIsSentNowhere() async throws {
        await camera.set(delay: .milliseconds(80))
        let (engine, history, _) = await make(AppSettings())
        async let a = engine.snap(.manual)
        async let b = engine.preview()
        #expect(try await b.width == 200)
        #expect(try await a != nil)
        #expect(await history.records.count == 1)
    }

    @Test func cameraErrorsReachTheCallerAndDoNotStick() async throws {
        await camera.set(error: .disconnected)
        let (engine, history, _) = await make(AppSettings())
        await #expect(throws: CaptureError.disconnected) { try await engine.snap(.http) }
        #expect(await history.records.isEmpty)
        await camera.set()
        #expect(try await engine.snap(.http) != nil)
    }

    @Test func theCameraStaysOnOnlyForFastTimers() async throws {
        var s = AppSettings()
        let (slow, _, _) = await make(s)
        try await slow.snap(.manual)
        s.timerOn = true
        s.timerSeconds = 60
        let (minute, _, _) = await make(s)
        try await minute.snap(.timer)
        s.timerSeconds = 2
        let (fast, _, _) = await make(s)
        try await fast.snap(.timer)
        #expect(await camera.requests.map(\.keepOn) == [0, 0, 4])
    }

    @Test func historyKeepsTheLastOnesAcrossRestarts() async throws {
        let url = folder.appendingPathComponent("h")
        let first = History(folder: url, limit: 3)
        let d = UUID()
        var ids: [UUID] = []
        for _ in 0..<5 {
            let r = CaptureRecord(trigger: .manual, width: 1, height: 1, sends: [.init(destination: d, name: "A", delivery: Delivery(.sending))])
            ids.append(r.id)
            await first.add(r, thumbnail: Data("x".utf8))
        }
        await first.update(ids[4], d, Delivery(.sent, detail: "HTTP 200", attempts: 1))
        let second = History(folder: url, limit: 3)
        await second.load()
        #expect(await second.records.map(\.id) == [ids[4], ids[3], ids[2]])
        #expect(await second.records[0].sends[0].delivery.state == .sent)
        // Cut off by the restart: nobody will finish this one.
        #expect(await second.records[1].sends[0].delivery == Delivery(.failed, detail: "Interrupted"))
        #expect(!FileManager.default.fileExists(atPath: second.thumbnailURL(ids[0]).path))
        await second.clear()
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path) == ["history.json"])
    }
}

@Suite struct ControlTests {
    /// Unix socket paths are short, so not in the long temporary folder.
    private func socketURL() -> URL { URL(fileURLWithPath: "/tmp/cam-\(UUID().uuidString.prefix(8))/control.sock") }

    @Test func commandsGoThroughTheSocket() async throws {
        let url = socketURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let server = ControlServer(url: url) { r in
            r.command == .token ? ControlReply(result: #"{"token":"abc"}"#) : ControlReply(error: CommandError(code: "no_camera", message: "No camera found"))
        }
        try server.start()
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        /// The command blocks while it waits, as it may in its own process. Here that would hold one of the few shared threads.
        func command(_ arguments: String...) async throws -> CommandLineTool.Output {
            try await blocking { CommandLineTool.run(arguments) { try ControlSocket.call($0, at: url) } }
        }
        #expect(try await command("token") == .init(out: "abc"))
        #expect(try await command("snap") == .init(err: "No camera found", code: 1))
        #expect(throws: ControlSocket.Failure.alreadyRunning) { try ControlServer(url: url) { _ in ControlReply() }.start() }
        server.stop()
        #expect(try await command("status").code == 3)
        // A socket file left by a crash doesn't stop the next start.
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let again = ControlServer(url: url) { _ in ControlReply(result: "{}") }
        try again.start()
        again.stop()
    }

    @Test func usage() {
        let never: (ControlRequest) throws -> ControlReply = { _ in throw ControlSocket.Failure.badReply }
        #expect(CommandLineTool.run([], call: never).code == 2)
        #expect(CommandLineTool.run(["fly"], call: never).code == 2)
        #expect(CommandLineTool.run(["snap", "--loud"], call: never).code == 2)
        #expect(CommandLineTool.run(["status", "--no-wait"], call: never).code == 2)
        #expect(CommandLineTool.run(["--help"], call: never).out.hasPrefix("Usage"))
    }

    @Test func snapExitCodeFollowsTheResult() throws {
        func run(_ state: Delivery.State) throws -> CommandLineTool.Output {
            let r = CaptureRecord(trigger: .cli, width: 640, height: 480, sends: [.init(destination: UUID(), name: "Log", delivery: Delivery(state, detail: "HTTP 1"))])
            let text = String(decoding: try WireJSON.encode(CaptureReport(r)), as: UTF8.self)
            return CommandLineTool.run(["snap"]) { _ in ControlReply(result: text) }
        }
        #expect(try run(.sent).code == 0)
        #expect(try run(.queued).code == 0)
        #expect(try run(.failed).code == 1)
        #expect(try run(.sent).out.hasSuffix("640 x 480\n  Log  sent, HTTP 1"))
    }
}
