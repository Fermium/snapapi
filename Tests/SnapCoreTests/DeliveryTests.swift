import Foundation
import Testing
@testable import SnapCore

@Suite struct RetryPolicyTests {
    let policy = RetryPolicy()

    @Test func waitsDoubleUpToTheCap() {
        let waits = (1...9).map { policy.delay(failures: $0, random: 0.5) }
        #expect(waits == [5, 10, 20, 40, 80, 160, 300, 300, 300])
        #expect(policy.delay(failures: 5000, random: 0.5) == 300)
    }

    @Test func jitterSpreadsButNeverPassesTheCap() {
        #expect(abs(policy.delay(failures: 1, random: 0) - 4) < 1e-9)
        #expect(abs(policy.delay(failures: 1, random: 1) - 6) < 1e-9)
        #expect(policy.delay(failures: 20, random: 1) == 300)
    }

    @Test func whichAnswersAreWorthAnotherTry() {
        for status in [408, 429, 500, 502, 503, 504, 599] {
            guard case .retry = RetryPolicy.outcome(status: status, retryAfter: nil) else { Issue.record("\(status) should retry"); continue }
        }
        for status in [301, 302, 307, 400, 401, 403, 404, 409, 413, 422] {
            guard case .failed = RetryPolicy.outcome(status: status, retryAfter: "5") else { Issue.record("\(status) should give up"); continue }
        }
        for status in [200, 201, 202, 204] { #expect(RetryPolicy.outcome(status: status, retryAfter: nil) == .sent(status: status)) }
    }

    @Test func retryAfterAsSecondsOrDate() {
        let now = Date(timeIntervalSince1970: 1_798_452_000)
        #expect(RetryPolicy.seconds("120", now: now) == 120)
        #expect(RetryPolicy.seconds(" 0 ", now: now) == 0)
        let later = DateStamp.string(now.addingTimeInterval(90), "EEE, dd MMM yyyy HH:mm:ss 'GMT'", zone: .gmt)
        #expect(RetryPolicy.seconds(later, now: now) == 90)
        #expect(RetryPolicy.seconds("Wed, 21 Oct 2015 07:28:00 GMT", now: now) == 0)
        #expect(RetryPolicy.seconds("soon", now: now) == nil)
        #expect(RetryPolicy.seconds("-5", now: now) == nil)
    }
}

@Suite struct DeliveryTests {
    let folder = scratch()
    let reports = Reports()
    let fast = RetryPolicy(base: 0.04, cap: 0.3, jitter: 0)
    let image = Data("picture".utf8)

    private func deliverer(_ policy: RetryPolicy? = nil, limits: QueueLimits = QueueLimits(), vault: Vault = Vault(store: MemoryStore())) -> Deliverer {
        let reports = reports
        return Deliverer(folder: folder, sender: HTTPSender(vault: vault), policy: policy ?? fast, limits: limits, random: { 0.5 }) { await reports.add($0, $1, $2) }
    }

    private func parcel() -> Parcel { Parcel(capture: UUID(), taken: Date(), format: .jpeg) }
    private var filesLeft: Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0 }

    @Test func queueRetriesUntilTheServerRecovers() async throws {
        let server = try await TestServer { i, _ in .init(status: [503, 500, 429][safe: i] ?? 201) }
        let d = Destination(url: server.url), q = deliverer(), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { await reports.last(p.capture)?.state == .sent }
        #expect(server.requests.count == 4)
        #expect(await reports.last(p.capture) == Delivery(.sent, detail: "HTTP 201", attempts: 4))
        #expect(await q.queued == 0)
        #expect(filesLeft == 0)
        // The waits grew: 0.04, 0.08, 0.16.
        let gaps = zip(server.requests, server.requests.dropFirst()).map { $1.at.timeIntervalSince($0.at) }
        #expect(gaps[0] >= 0.035 && gaps[1] >= 0.075 && gaps[2] >= 0.155)
        // Every try is the same request.
        #expect(Set(server.requests.map { $0.headers["idempotency-key"] }).count == 1)
    }

    @Test func dropTriesOnce() async throws {
        let server = try await TestServer { _, _ in .init(status: 503) }
        let d = Destination(url: server.url, onFailure: .drop), q = deliverer(), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { await reports.last(p.capture)?.state == .failed }
        try await Task.sleep(for: .milliseconds(150))
        #expect(server.requests.count == 1)
        #expect(filesLeft == 0)
    }

    @Test func otherClientErrorsGiveUpAtOnce() async throws {
        let server = try await TestServer { i, _ in .init(status: i == 0 ? 422 : 200) }
        let d = Destination(url: server.url), q = deliverer(), bad = parcel(), good = parcel()
        await q.start([d])
        await q.deliver(bad, image: image, to: d)
        try await until { await reports.last(bad.capture)?.state == .failed }
        #expect(await reports.last(bad.capture)?.detail == "HTTP 422")
        await q.deliver(good, image: image, to: d)
        try await until { await reports.last(good.capture)?.state == .sent }
        #expect(server.requests.count == 2)
        #expect(filesLeft == 0)
    }

    @Test func retryAfterIsHonoured() async throws {
        let server = try await TestServer { i, _ in i == 0 ? .init(status: 429, headers: ["Retry-After": "1"]) : .init() }
        let d = Destination(url: server.url), q = deliverer(), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { await reports.last(p.capture)?.state == .sent }
        #expect(server.requests[1].at.timeIntervalSince(server.requests[0].at) >= 0.98)
    }

    @Test func networkErrorsAreRetried() async throws {
        // A port that just closed: nobody listens there.
        var server: TestServer? = try await TestServer()
        let d = Destination(url: server!.url), q = deliverer(), p = parcel()
        server = nil
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { (await reports.last(p.capture)?.attempts ?? 0) >= 2 }
        #expect(await reports.last(p.capture)?.state == .queued)
        #expect(await reports.last(p.capture)?.detail == "Can't connect")
        await q.stop()
    }

    @Test func slowServersTimeOutAndAreRetried() async throws {
        let server = try await TestServer { i, _ in i == 0 ? .init(delay: nil) : .init() }
        let d = Destination(url: server.url, timeout: 1), q = deliverer(), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { await reports.last(p.capture)?.state == .sent }
        #expect(await reports.all.contains { $0.delivery.detail == "Timed out" })
    }

    @Test func givesUpWhenTheMaximumRetryTimeIsOver() async throws {
        let server = try await TestServer { _, _ in .init(status: 503) }
        let d = Destination(url: server.url, maxRetryTime: 0.5), q = deliverer(), p = parcel()
        await q.start([d])
        let start = Date()
        await q.deliver(p, image: image, to: d)
        try await until { await reports.last(p.capture)?.state == .failed }
        let took = Date().timeIntervalSince(start)
        #expect(took >= 0.49)
        #expect(await reports.last(p.capture)?.detail == "Gave up, HTTP 503")
        // Planned at 0, 0.04, 0.12, 0.28 and the deadline. A slow machine fits fewer in.
        let tries = server.requests
        #expect((1...5).contains(tries.count))
        #expect(await q.queued == 0)
        #expect(filesLeft == 0)
        try await Task.sleep(for: .milliseconds(400))
        #expect(server.requests.count == tries.count)
    }

    @Test func aRetryAfterPastTheMaximumGivesUpNow() async throws {
        let server = try await TestServer { _, _ in .init(status: 503, headers: ["Retry-After": "600"]) }
        let d = Destination(url: server.url, maxRetryTime: 60), q = deliverer(), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { await reports.last(p.capture)?.state == .failed }
        #expect(server.requests.count == 1)
        // The server's wait still holds for the next picture.
        let next = parcel()
        await q.deliver(next, image: image, to: d)
        try await Task.sleep(for: .milliseconds(100))
        #expect(server.requests.count == 1)
        #expect(await reports.last(next.capture)?.state == .queued)
        await q.stop()
    }

    @Test func picturesStuckBehindAnOutageRunOutOfTimeToo() async throws {
        let server = try await TestServer { _, _ in .init(status: 500) }
        let d = Destination(url: server.url, maxRetryTime: 0.4), q = deliverer()
        await q.start([d])
        let parcels = (0..<5).map { _ in parcel() }
        for p in parcels { await q.deliver(p, image: image, to: d) }
        try await until { await q.queued == 0 }
        try await until { for p in parcels where await reports.last(p.capture)?.state != .failed { return false }; return true }
        #expect(filesLeft == 0)
    }

    @Test func maximumRetryTimeIsPerDestination() async throws {
        let server = try await TestServer { _, _ in .init(status: 503) }
        let short = Destination(url: server.url, maxRetryTime: 0.1), long = Destination(url: server.url, maxRetryTime: 3600)
        let q = deliverer(), p = parcel()
        await q.start([short, long])
        for d in [short, long] { await q.deliver(p, image: image, to: d) }
        try await until { await reports.all.contains { $0.destination == short.id && $0.delivery.state == .failed } }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await q.queued(for: long.id) == 1)
        #expect(await q.queued(for: short.id) == 0)
        await q.stop()
    }

    @Test func queueSurvivesARestart() async throws {
        let server = try await TestServer { i, _ in .init(status: i < 1 ? 503 : 200) }
        let d = Destination(url: server.url), first = deliverer(RetryPolicy(base: 1, cap: 2, jitter: 0)), a = parcel(), b = parcel()
        await first.start([d])
        await first.deliver(a, image: Data("first".utf8), to: d)
        try await until { await reports.last(a.capture)?.attempts == 1 }
        await first.deliver(b, image: Data("second".utf8), to: d)
        await first.stop()
        #expect(filesLeft == 4)
        #expect(server.requests.count == 1)

        let second = deliverer()
        await second.start([d])
        #expect(await second.queued == 2)
        try await until { await second.queued == 0 }
        #expect(await reports.last(a.capture)?.attempts == 2)
        #expect(await reports.last(b.capture)?.state == .sent)
        // The wait planned before the restart was kept.
        #expect(server.requests[1].at.timeIntervalSince(server.requests[0].at) >= 0.98)
        #expect(filesLeft == 0)
    }

    @Test func leftoversOfACrashAreCleanedUp() async throws {
        try Data("orphan".utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).image"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).json"))
        let q = deliverer()
        await q.start([])
        #expect(await q.queued == 0)
        #expect(filesLeft == 0)
    }

    @Test func aFullQueueDropsTheOldest() async throws {
        let server = try await TestServer { _, _ in .init(status: 503) }
        let d = Destination(url: server.url), slow = RetryPolicy(base: 60, cap: 60, jitter: 0)
        let q = deliverer(slow, limits: QueueLimits(count: 3, bytes: 1000))
        await q.start([d])
        var parcels: [Parcel] = []
        for _ in 0..<5 {
            let p = parcel()
            parcels.append(p)
            await q.deliver(p, image: image, to: d)
        }
        #expect(await q.queued == 3)
        for p in parcels.prefix(2) { #expect(await reports.last(p.capture) .map { $0.state == .dropped && $0.detail == "Queue full" } == true) }
        // Size counts as well: one big picture pushes the others out but stays itself.
        let big = parcel()
        await q.deliver(big, image: Data(count: 5000), to: d)
        #expect(await q.queued == 1)
        #expect(filesLeft == 2)
        await q.stop()
    }

    @Test func oneDestinationDownDoesNotHoldUpAnother() async throws {
        let down = try await TestServer { _, _ in .init(delay: nil) }, up = try await TestServer()
        let a = Destination(url: down.url, timeout: 30), b = Destination(url: up.url)
        let q = deliverer()
        await q.start([a, b])
        for _ in 0..<3 {
            let p = parcel()
            for d in [a, b] { await q.deliver(p, image: image, to: d) }
        }
        try await until { up.requests.count == 3 }
        #expect(down.requests.count == 1)
        await q.stop()
    }

    @Test func onePictureTheServerChokesOnDoesNotBlockTheRest() async throws {
        let bad = Data("bad".utf8)
        let server = try await TestServer { _, r in .init(status: r.body.range(of: bad) != nil ? 500 : 200) }
        let d = Destination(url: server.url), q = deliverer(), poison = parcel()
        await q.start([d])
        await q.deliver(poison, image: bad, to: d)
        let good = (0..<3).map { _ in parcel() }
        for p in good { await q.deliver(p, image: image, to: d) }
        try await until { await q.queued == 1 }
        for p in good { #expect(await reports.last(p.capture)?.state == .sent) }
        #expect(await reports.last(poison.capture)?.state == .queued)
        await q.stop()
    }

    @Test func deletingADestinationEmptiesItsQueue() async throws {
        let server = try await TestServer { _, _ in .init(status: 503) }
        let d = Destination(url: server.url), q = deliverer(), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { (await reports.last(p.capture)?.attempts ?? 0) >= 1 }
        await q.update([])
        #expect(await q.queued == 0)
        #expect(filesLeft == 0)
        #expect(await reports.last(p.capture)?.detail == "Destination deleted")
    }

    @Test func fixingADestinationRetriesAtOnce() async throws {
        let broken = try await TestServer { _, _ in .init(status: 503) }, fixed = try await TestServer()
        var d = Destination(url: broken.url)
        let q = deliverer(RetryPolicy(base: 60, cap: 60, jitter: 0)), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { (await reports.last(p.capture)?.attempts ?? 0) >= 1 }
        d.url = fixed.url
        await q.update([d])
        try await until { await reports.last(p.capture)?.state == .sent }
        #expect(fixed.requests.count == 1)
    }

    @Test func redirectsAreNotFollowed() async throws {
        let other = try await TestServer()
        let target = other.url
        let server = try await TestServer { _, _ in .init(status: 307, headers: ["Location": target]) }
        let d = Destination(url: server.url), q = deliverer(), p = parcel()
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { await reports.last(p.capture)?.state == .failed }
        #expect(other.requests.isEmpty)
    }

    @Test func secretsGoOnlyToTheServerTheyWereSavedFor() async throws {
        let mine = try await TestServer(), other = try await TestServer()
        let vault = Vault(store: MemoryStore()), h = HeaderName(name: "Authorization")
        var draft = DestinationDraft(Destination(headers: [h], onFailure: .drop))
        draft.url = mine.url
        draft.values[h.id] = "Bearer hunter2"
        let (saved, secrets) = try draft.validated()
        var d = saved
        try await vault.save(secrets, for: d.id)
        let sender = HTTPSender(vault: vault)
        #expect(await sender.send(parcel(), image: image, to: d) == .sent(status: 200))
        d.url = other.url
        guard case .retry = await sender.send(parcel(), image: image, to: d) else { Issue.record("sent to another server"); return }
        #expect(other.requests.isEmpty)
    }

    @Test func queueFilesArePrivateAndHoldNoSecrets() async throws {
        let server = try await TestServer { _, _ in .init(status: 503) }
        let vault = Vault(store: MemoryStore()), header = HeaderName(name: "Authorization")
        let d = Destination(url: server.url, headers: [header]), q = deliverer(vault: vault), p = parcel()
        try await vault.save(DestinationSecrets(server: "http://127.0.0.1:\(server.port)", query: "key=hunter2", headers: [header.id: "Bearer hunter2"]), for: d.id)
        await q.start([d])
        await q.deliver(p, image: image, to: d)
        try await until { (await reports.last(p.capture)?.attempts ?? 0) >= 1 }
        await q.stop()
        #expect(server.requests[0].headers["authorization"] == "Bearer hunter2")
        #expect(server.requests[0].target == "/upload?key=hunter2")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let url = folder.appendingPathComponent(name)
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
            #expect(try Data(contentsOf: url).range(of: Data("hunter2".utf8)) == nil)
        }
        #expect(!(await reports.all.contains { ($0.delivery.detail ?? "").contains("hunter2") }))
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
