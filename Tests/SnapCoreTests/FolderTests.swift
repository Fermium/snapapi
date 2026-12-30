import Foundation
import Testing
@testable import SnapCore

@Suite struct FolderTests {
    let root = scratch()

    private func destination(_ name: String, onFailure: FailurePolicy = .queue) -> Destination {
        Destination(kind: .folder, folder: root.path, fileName: name, onFailure: onFailure)
    }
    private func parcel(_ form: [String: String] = [:]) -> Parcel { Parcel(capture: UUID(), taken: Date(), format: .jpeg, facts: facts(form)) }
    private var files: [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []).sorted() }

    @Test func savesIntoSubfoldersAndNeverOverwrites() async throws {
        let d = destination("{date}/{form.sku}"), sender = FolderSender()
        for (i, expected) in ["A1.jpg", "A1-2.jpg", "A1-3.jpg"].enumerated() {
            #expect(await sender.send(parcel(["sku": "A1"]), image: Data("\(i)".utf8), to: d) == .saved("2026-12-28/\(expected)"))
        }
        #expect(files == ["2026-12-28", "2026-12-28/A1-2.jpg", "2026-12-28/A1-3.jpg", "2026-12-28/A1.jpg"])
        #expect(try String(contentsOf: root.appendingPathComponent("2026-12-28/A1.jpg"), encoding: .utf8) == "0")
    }

    @Test func manyAtOnceAllGetTheirOwnName() async throws {
        let d = destination("same"), root = root
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 { group.addTask { _ = await FolderSender().send(Parcel(capture: UUID(), taken: Date(), format: .png, facts: facts()), image: Data("\(i)".utf8), to: d) } }
        }
        #expect(files.count == 20)
        #expect(try Set(files.map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }).count == 20)
    }

    @Test(arguments: hostile) func hostileTextStaysInTheFolder(_ text: String) async throws {
        let inside = root.appendingPathComponent("in")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        var d = destination("{form.a}/{form.a}")
        d.folder = inside.path
        guard case .saved = await FolderSender().send(parcel(["a": text]), image: Data("x".utf8), to: d) else { Issue.record("not saved"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["in"])
        // A value with nothing usable in it makes no subfolder.
        let made = try FileManager.default.subpathsOfDirectory(atPath: inside.path)
        #expect(made.count == 2 || made == ["_.jpg"])
    }

    @Test func aLinkOutOfTheFolderIsRefused() async throws {
        let outside = scratch()
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        #expect(await FolderSender().send(parcel(["a": "link"]), image: Data("x".utf8), to: destination("{form.a}/x")) == .failed(reason: "The file would leave the folder"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        // A link as the last part counts as taken, and isn't written through.
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a.jpg"), withDestinationURL: outside.appendingPathComponent("new"))
        #expect(await FolderSender().send(parcel(), image: Data("x".utf8), to: destination("a")) == .saved("a-2.jpg"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func aMissingFolderIsNotMadeAndQueues() async throws {
        let reports = Reports(), queue = scratch()
        var d = destination("{counter}")
        d.folder = root.appendingPathComponent("Disk").path
        let q = Deliverer(folder: queue, sender: AnySender(vault: Vault(store: MemoryStore())), policy: RetryPolicy(base: 0.05, cap: 0.1, jitter: 0)) { await reports.add($0, $1, $2) }
        await q.start([d])
        let p = parcel()
        await q.deliver(p, image: Data("x".utf8), to: d)
        try await until { (await reports.last(p.capture)?.attempts ?? 0) >= 2 }
        #expect(await reports.last(p.capture)?.detail == "The folder is missing")
        #expect(files.isEmpty)
        // The disk is plugged back in.
        try FileManager.default.createDirectory(atPath: d.folder, withIntermediateDirectories: false)
        try await until { await reports.last(p.capture)?.state == .sent }
        #expect(files == ["Disk", "Disk/42.jpg"])
        #expect(await reports.last(p.capture)?.detail == "42.jpg")

        d.folder = root.appendingPathComponent("Other").path
        d.onFailure = .drop
        await q.update([d])
        let dropped = parcel()
        await q.deliver(dropped, image: Data("x".utf8), to: d)
        try await until { await reports.last(dropped.capture)?.state == .failed }
    }

    @Test func aFolderThatCannotBeWrittenIsReported() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        #expect(await FolderSender().send(parcel(), image: Data("x".utf8), to: destination("a")) == .retry(reason: "Can't write to the folder", after: nil))
        #expect(FolderSender.Failure(ENOSPC).outcome == .retry(reason: "The disk is full", after: nil))
    }

    @Test func aQueuedPictureKeepsItsValues() async throws {
        let server = try await TestServer { i, _ in .init(status: i == 0 ? 503 : 200) }
        let reports = Reports(), folder = scratch(), p = parcel(["sku": "FIRST"])
        var d = Destination(url: server.url + "/{counter}/{form.sku}")
        func deliverer(_ base: Double) -> Deliverer {
            Deliverer(folder: folder, sender: AnySender(vault: Vault(store: MemoryStore())), policy: RetryPolicy(base: base, cap: base, jitter: 0)) { await reports.add($0, $1, $2) }
        }
        let first = deliverer(60)
        await first.start([d])
        await first.deliver(p, image: Data("x".utf8), to: d)
        try await until { (await reports.last(p.capture)?.attempts ?? 0) >= 1 }
        await first.stop()
        // After a restart, and even when the template changed meanwhile, the values are the old ones.
        d.url += "/{date}"
        let second = deliverer(0.05)
        await second.start([d])
        await second.retryNow(d.id)
        try await until { await reports.last(p.capture)?.state == .sent }
        #expect(server.requests.map(\.target) == ["/upload/42/FIRST", "/upload/42/FIRST/2026-12-28"])
    }

    @Test func draftsForFolders() throws {
        var draft = DestinationDraft(Destination(kind: .folder, folder: "/tmp/x", fileName: " {date} ", headers: [HeaderName(name: "A")]))
        let (d, s) = try draft.validated()
        #expect(d.fileName == "{date}" && d.headers.isEmpty && s.isEmpty && d.title == "x")
        draft.destination.fileName = ""
        #expect(throws: DestinationProblem.fileName) { try draft.validated() }
        draft.destination.fileName = "{date}/"
        #expect(throws: DestinationProblem.fileName) { try draft.validated() }
        draft.destination.folder = ""
        #expect(throws: DestinationProblem.folder) { try draft.validated() }
    }
}
