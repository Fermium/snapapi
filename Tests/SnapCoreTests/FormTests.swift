import CoreGraphics
import Foundation
import Testing
@testable import SnapCore

/// A person who answers when told to.
actor FakePerson: FormAsking {
    private(set) var requests: [FormRequest] = []
    private var waiting: CheckedContinuation<[String: String]?, Never>?
    func ask(_ request: FormRequest) async -> [String: String]? {
        requests.append(request)
        return await withCheckedContinuation { waiting = $0 }
    }
    func answer(_ values: [String: String]?) { waiting?.resume(returning: values); waiting = nil }
}

let sampleForm = FormSettings(on: true, fields: [
    FormField(label: "SKU", key: "sku", required: true),
    FormField(label: "Lot", key: "lot", fromBuBuCode: true),
    FormField(label: "Checked", key: "ok", type: .toggle, defaultValue: "true"),
    FormField(label: "Grade", key: "grade", type: .choice, required: true, options: ["A", "B"]),
])

@Suite struct FormTests {
    private func plan(_ values: [String: String]? = nil, _ scanned: String? = nil) throws -> FormSettings.Plan { try sampleForm.plan(SnapInput(values: values, scannedText: scanned)) }

    @Test func aPersonIsAskedUnlessEverythingRequiredIsGiven() throws {
        #expect(try plan() == .init(asks: true, values: ["sku": "", "lot": "", "ok": "true", "grade": ""], leftOver: false))
        #expect(try plan(["sku": "1"]).asks)
        #expect(try plan(["sku": "1", "grade": "b", "ok": "no"]) == .init(asks: false, values: ["sku": "1", "lot": "", "ok": "false", "grade": "B"], leftOver: false))
        #expect(try plan(["sku": "", "grade": "A"]).asks)
        // A value that doesn't fit is left out, and a person sorts it out.
        #expect(try plan(["sku": "1", "grade": "Z"]) == .init(asks: true, values: ["sku": "1", "lot": "", "ok": "true", "grade": ""], leftOver: false))
        #expect(try plan(["sku": "1", "grade": "A", "ok": "maybe"]).asks)
        #expect(throws: InputError.unknownField("sk")) { try plan(["sk": "1"]) }
    }

    @Test func scannedTextGoesToTheMarkedFieldFirst() throws {
        #expect(try plan(nil, "123\r\n").values["lot"] == "123")
        #expect(try plan(["lot": "L"], "123").values["sku"] == "123")
        #expect(try plan(["lot": "L", "grade": "A"], "123").asks == false)
        #expect(try plan(["lot": "L", "sku": "S"], "123").leftOver)
    }

    @Test func withoutAFormNothingIsAsked() throws {
        #expect(try FormSettings().plan(SnapInput(scannedText: "1")) == .init(asks: false, values: [:], leftOver: true))
        #expect(try FormSettings(on: true).plan(SnapInput()).asks == false)
        #expect(throws: InputError.formOff) { try FormSettings().plan(SnapInput(values: ["a": "1"])) }
        // With only optional fields, a caller that says so isn't asked. A plain trigger is.
        let optional = FormSettings(on: true, fields: [FormField(label: "A", key: "a")])
        #expect(try optional.plan(SnapInput(values: [:])).asks == false)
        #expect(try optional.plan(SnapInput()).asks)
    }

    @Test func fieldsAreChecked() throws {
        #expect(FormField.key(from: "Número de pieza #2") == "numero_de_pieza_2")
        #expect(try FormField(label: " Part number ").validated(others: []).key == "part_number")
        func problem(_ f: FormField, _ others: Set<String> = []) -> FormProblem? { do { _ = try f.validated(others: others); return nil } catch { return error } }
        #expect(problem(FormField()) == .label)
        #expect(problem(FormField(label: "A", key: "a b")) == .key)
        #expect(problem(FormField(label: "A", key: "a}")) == .key)
        #expect(problem(FormField(label: "A", key: "a"), ["a"]) == .duplicate)
        #expect(problem(FormField(label: "A", type: .choice, options: ["x", " "])) == .options)
        #expect(problem(FormField(label: "A", type: .choice, options: ["x", "X"])) == .sameOption)
        #expect(problem(FormField(label: "日本", key: "")) == .key)
    }

    private func engine(_ person: FakePerson, _ destinations: [Destination], camera: FakeCamera = FakeCamera()) async -> (Engine, History, Deliverer) {
        let folder = scratch()
        let history = History(folder: folder.appendingPathComponent("history"))
        let deliverer = Deliverer(folder: folder.appendingPathComponent("queue"), sender: AnySender(vault: Vault(store: MemoryStore()))) { await history.update($0, $1, $2) }
        var s = AppSettings()
        s.form = sampleForm
        s.destinations = destinations
        let settings = s
        await deliverer.start(destinations)
        return (Engine(source: camera, deliverer: deliverer, history: history, counter: Counter(file: folder.appendingPathComponent("counter")), asker: person,
                       setup: { CaptureSetup(settings: settings, cameraName: "Desk") }), history, deliverer)
    }

    @Test func thePictureWaitsForTheFormAndIsSentWithItsValues() async throws {
        let server = try await TestServer(), person = FakePerson(), camera = FakeCamera()
        let (engine, history, _) = await engine(person, [Destination(url: server.url + "/{form.sku}/{form.grade}/{form.ok}/{camera}/{counter}", body: .raw)], camera: camera)
        let record = try #require(try await engine.snap(.http, input: SnapInput(values: ["sku": "1"]), wait: true))
        #expect(record.outcome == .waiting)
        #expect(await engine.isFormOpen)
        try await until { await person.requests.count == 1 }
        let request = await person.requests[0]
        #expect(request.values == ["sku": "1", "lot": "", "ok": "true", "grade": ""] && request.picture.width == 200)
        #expect(server.requests.isEmpty)

        // While it is open the camera is free, but every trigger is skipped and counted.
        for _ in 0..<3 { #expect(try await engine.snap(.timer)?.outcome == .skipped) }
        #expect(try await engine.snap(.mcp, input: SnapInput(values: ["sku": "1", "grade": "A"]))?.outcome == .skipped)
        #expect(await camera.requests.count == 1)
        #expect(await history.records.map(\.skips) == [1, 3, nil])

        await person.answer(["sku": "a/b", "lot": "", "ok": "false", "grade": "B"])
        try await until { await history.record(record.id)?.outcome == .sent }
        #expect(server.requests.map(\.target) == ["/upload/a%2Fb/B/false/Desk/1"])
        #expect(await engine.isFormOpen == false)
    }

    @Test func cancellingDiscardsThePicture() async throws {
        let server = try await TestServer(), person = FakePerson()
        let (engine, history, _) = await engine(person, [Destination(url: server.url)])
        let record = try #require(try await engine.snap(.manual))
        #expect(FileManager.default.fileExists(atPath: history.thumbnailURL(record.id).path))
        try await until { await person.requests.count == 1 }
        await person.answer(nil)
        try await until { await history.records.isEmpty }
        #expect(!FileManager.default.fileExists(atPath: history.thumbnailURL(record.id).path))
        #expect(server.requests.isEmpty)
        // And the next trigger works.
        #expect(try await engine.snap(.manual)?.outcome == .waiting)
    }

    @Test func aCompleteCallSkipsTheForm() async throws {
        let server = try await TestServer(), person = FakePerson()
        let (engine, _, _) = await engine(person, [Destination(url: server.url + "/{form.lot}")])
        let record = try await engine.snap(.event, input: SnapInput(values: ["sku": "1", "grade": "A"], scannedText: "40063"), wait: true)
        #expect(record?.outcome == .sent)
        #expect(server.requests[0].target == "/upload/40063")
        #expect(await person.requests.isEmpty)
    }

    @Test func aCameraErrorFreesTheForm() async throws {
        let camera = FakeCamera(), person = FakePerson()
        await camera.set(error: .noCamera)
        let (engine, _, _) = await engine(person, [], camera: camera)
        await #expect(throws: CaptureError.noCamera) { try await engine.snap(.manual) }
        #expect(await engine.isFormOpen == false)
        await camera.set()
        #expect(try await engine.snap(.manual)?.outcome == .waiting)
    }

    @Test func anOpenFormDoesNotSurviveQuitting() async throws {
        let folder = scratch(), first = History(folder: folder)
        await first.add(CaptureRecord(trigger: .manual, width: 1, height: 1, sends: [], hold: .form), thumbnail: Data("x".utf8))
        _ = await first.skip(.timer)
        let second = History(folder: folder)
        await second.load()
        #expect(await second.records.map(\.hold) == [.skipped])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["history.json"])
    }

    @Test func theCounterGoesOnAfterARestart() {
        let file = scratch().appendingPathComponent("counter")
        #expect((1...3).map { _ in Counter(file: file).next() } == [1, 2, 3])
    }

    @Test func outcomes() {
        func outcome(_ states: [Delivery.State]) -> CaptureRecord.Outcome {
            CaptureRecord(trigger: .cli, width: 1, height: 1, sends: states.map { .init(destination: UUID(), name: "", delivery: Delivery($0)) }).outcome
        }
        #expect(outcome([.sent, .sent]) == .sent)
        #expect(outcome([.sent, .queued]) == .queued)
        #expect(outcome([.sending]) == .queued)
        #expect(outcome([.queued, .failed]) == .failed)
        #expect(outcome([]) == .failed)
        #expect(Set(CaptureRecord.Outcome.allCases.map(\.rawValue)) == ["sent", "queued", "waiting for form", "skipped", "failed"])
    }

    @Test func valuesFromTheCommandLine() {
        var seen: ControlRequest?
        let call: (ControlRequest) throws -> ControlReply = { seen = $0; return ControlReply(error: CommandError(code: "x", message: "x")) }
        _ = CommandLineTool.run(["snap", "--value", "sku=a=b", "--value", "lot=", "--scanned-text", "--no-wait"], call: call)
        #expect(seen?.values == ["sku": "a=b", "lot": ""] && seen?.scannedText == "--no-wait" && seen?.wait == true)
        for bad in [["snap", "--value"], ["snap", "--value", "sku"], ["snap", "--value", "=1"], ["snap", "--scanned-text"], ["status", "--value", "a=1"]] {
            #expect(CommandLineTool.run(bad, call: call).code == 2)
        }
    }
}
