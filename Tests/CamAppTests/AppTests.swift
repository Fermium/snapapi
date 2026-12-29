import CamCore
import FermiumAPI
import Foundation
import Testing
@testable import CamToAPIApp

@MainActor
@Suite(.serialized) struct AppTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cam-app-\(UUID().uuidString)")
    let store = MemoryStore()

    private final class Forms { var open: [FormController] = [] }
    private let forms = Forms()

    private func model() -> AppModel {
        let forms = forms
        return AppModel(.init(support: folder, store: store, source: { _ in SyntheticFrameSource(width: 320, height: 180) },
                       cameras: { [CameraInfo(id: "a", name: "Desk", formats: [CaptureFormat(kind: .video, width: 320, height: 180)])] },
                       access: { .granted }, scanner: FakeScanner(), showForm: { forms.open.append($0) }, live: false))
    }

    private func running(http: Bool = true, mcp: Bool = true) async throws -> (AppModel, String, String) {
        let m = model()
        m.settings.port = Int.random(in: 20_000...60_000)
        m.settings.httpOn = http
        m.settings.mcpOn = mcp
        await m.start()
        await m.api.settle()
        guard case .running(let port) = m.api.status else { throw CocoaError(.featureUnsupported) }
        return (m, "http://127.0.0.1:\(port)", try #require(m.api.token))
    }

    private func call(_ url: String, _ method: String = "GET", token: String?, body: String? = nil, session: String? = nil) async throws -> (Int, String, HTTPURLResponse) {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = method
        r.httpBody = body.map { Data($0.utf8) }
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let session { r.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        let (data, response) = try await URLSession.shared.data(for: r)
        let http = response as! HTTPURLResponse
        return (http.statusCode, String(decoding: data, as: UTF8.self), http)
    }

    @Test func httpAPI() async throws {
        let (m, base, token) = try await running()
        m.settings.destinations = [Destination(name: "Log", url: "https://example.invalid/x", headers: [HeaderName(name: "X-Key")], onFailure: .drop)]
        #expect(try await call("\(base)/v1/health", token: nil).0 == 200)
        let refused = try await call("\(base)/v1/status", token: nil)
        #expect(refused.0 == 401)
        #expect(refused.1.contains("Send the token from Settings, API"))
        #expect(try await call("\(base)/v1/status", token: "wrong").0 == 401)
        let status = try await call("\(base)/v1/status", token: token)
        #expect(status.0 == 200 && status.1.contains("\"Desk\""))
        let list = try await call("\(base)/v1/destinations", token: token)
        #expect(list.1.contains("X-Key") && list.1.contains("\"max_retry_seconds\"") == false)
        m.settings.destinations = []
        let snap = try await call("\(base)/v1/snap", "POST", token: token)
        #expect(snap.0 == 200)
        #expect(try WireJSON.decode(CaptureReport.self, from: Data(snap.1.utf8)).width == 320)
        #expect(try await call("\(base)/v1/history", token: token).1.contains("\"http\""))
        #expect(try await call("\(base)/v1/snap", token: token).0 == 405)
        #expect(try await call("\(base)/v1/token", token: token).0 == 404)
        #expect(try await call("\(base)/", token: nil).1.contains("camtoapi token"))
        await m.stop()
        await #expect(throws: (any Error).self) { try await call("\(base)/v1/health", token: nil) }
    }

    @Test func mcpHasThreeToolsAndNoneOfThemWrites() async throws {
        let (m, base, token) = try await running(http: false)
        #expect(try await call("\(base)/v1/status", token: token).0 == 404)
        let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#
        #expect(try await call("\(base)/mcp", "POST", token: nil, body: hello).0 == 401)
        let first = try await call("\(base)/mcp", "POST", token: token, body: hello)
        #expect(first.0 == 200)
        let session = try #require(first.2.value(forHTTPHeaderField: "Mcp-Session-Id"))
        _ = try await call("\(base)/mcp", "POST", token: token, body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, session: session)
        let tools = try await call("\(base)/mcp", "POST", token: token, body: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, session: session).1
        for name in ["snap", "status", "list_destinations"] { #expect(tools.contains("\"\(name)\"")) }
        #expect(CamAPI.tools(m.commands).map(\.name) == ["snap", "status", "list_destinations"])
        let snap = try await call("\(base)/mcp", "POST", token: token, body: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"snap","arguments":{}}}"#, session: session).1
        #expect(snap.contains("320"))
        #expect(m.records.first?.trigger == .mcp || snap.contains("mcp"))
        await m.stop()
    }

    @Test func aNewTokenReplacesTheOld() async throws {
        let (m, base, old) = try await running()
        await m.api.newToken()
        let new = try #require(m.api.token)
        #expect(new != old)
        #expect(try await call("\(base)/v1/status", token: old).0 == 401)
        #expect(try await call("\(base)/v1/status", token: new).0 == 200)
        await m.stop()
    }

    @Test func secretsNeverReachTheDisk() async throws {
        let (m, _, token) = try await running()
        let h = HeaderName(name: "Authorization")
        var draft = DestinationDraft(Destination(name: "Log", headers: [h]))
        draft.url = "http://127.0.0.1:9/up?key=hunter2"
        draft.values[h.id] = "Bearer hunter2"
        try await m.save(draft)
        _ = try await m.engine.snap(.manual, wait: true)
        let list = try await m.commands.run(.destinations, from: .mcp).get()
        #expect(!String(decoding: list, as: UTF8.self).contains("hunter2"))
        await m.stop()
        var files = 0
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let url = folder.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url) else { continue }
            files += 1
            #expect(data.range(of: Data("hunter2".utf8)) == nil, "\(url.lastPathComponent)")
            #expect(data.range(of: Data(token.utf8)) == nil, "\(url.lastPathComponent)")
        }
        #expect(files >= 4)
        // Deleting the destination clears its Keychain item.
        m.delete(m.settings.destinations[0])
        try await Task.sleep(for: .milliseconds(200))
        #expect(try store.read(draft.destination.id.uuidString) == nil)
    }

    @Test func tokenIsForTheCommandLineOnly() async throws {
        let m = model()
        for trigger in [Trigger.http, .mcp] {
            guard case .failure = await m.commands.run(.token, from: trigger) else { Issue.record("token given to \(trigger)"); continue }
        }
        #expect(try WireJSON.decode(TokenReport.self, from: await m.commands.run(.token, from: .cli).get()).token.count == 64)
    }

    @Test func theTimerTakesSnapshots() async throws {
        let m = model()
        m.settings.timerSeconds = 1
        m.settings.timerOn = true
        await m.start()
        let end = Date().addingTimeInterval(30)
        while m.records.count < 2, Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        #expect(m.records.count >= 2)
        #expect(m.records.allSatisfy { $0.trigger == .timer })
        await m.stop()
    }

    @Test func editsAndLogoSurviveARelaunch() async throws {
        let m = model()
        try m.setLogo(Pipeline.encode(SyntheticFrameSource.quadrants(width: 60, height: 20)!, Encoding(format: .png)))
        m.editor.edit.crop = UnitRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        await m.stop()
        let again = model()
        #expect(again.settings.edit == m.settings.edit)
        #expect(again.logo?.width == 60)
        #expect(again.editor.logoRect != nil)
        again.removeLogo()
        #expect(again.settings.edit.logo == nil)
    }

    @Test func theFormOverHTTPAndMCP() async throws {
        let (m, base, token) = try await running()
        let folder = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try m.save(FormField(label: "SKU", key: "sku", required: true))
        try m.save(FormField(label: "Checked", key: "ok", type: .toggle))
        m.settings.form.on = true
        try await m.save(DestinationDraft(Destination(kind: .folder, folder: folder.path, fileName: "{form.sku}-{form.ok}")))
        func snap(_ body: String) async throws -> (Int, String) {
            let r = try await call("\(base)/v1/snap", "POST", token: token, body: body)
            return (r.0, r.1)
        }
        let direct = try await snap(#"{"values":{"sku":12.5,"ok":true}}"#)
        #expect(direct.0 == 200 && direct.1.contains(#""state" : "sent""#))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["12.5-true.jpg"])
        #expect(try await snap(#"{"values":{"nope":"1"}}"#).0 == 400)
        #expect(try await snap(#"{"values":{"sku":[1]}}"#).1.contains("The value of sku must be text"))
        #expect(try await snap(#"[1]"#).0 == 400)
        #expect(try await call("\(base)/v1/status", token: token).1.contains(#""key" : "sku""#))

        // Without the required value the call returns at once and the form opens.
        #expect(try await snap(#"{"scanned_text":""}"#).1.contains("waiting for form"))
        #expect(try await snap("{}").1.contains("skipped"))
        let controller = try #require(forms.open.first)
        #expect(!controller.window.isVisible)
        controller.rows[0].set("ASKED")
        controller.save()
        let end = Date().addingTimeInterval(20)
        while try FileManager.default.contentsOfDirectory(atPath: folder.path).count < 2, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["12.5-true.jpg", "ASKED-false.jpg"])
        await m.stop()
    }

    @Test func menuListsEveryTrigger() {
        let titles = MenuModel.entries(model()).compactMap { if case .action(let t, _, _, _) = $0 { t } else { nil } }
        #expect(titles == ["Take Snapshot", "Timer", "Schedule", "History…", "Settings…", "Quit Cam to API"])
    }

    @Test func apiIsFullyDocumented() {
        let routes = [("POST", "/v1/snap"), ("GET", "/v1/status"), ("GET", "/v1/destinations"), ("GET", "/v1/history"), ("GET", "/v1/health")]
        #expect(APIContract.assertDocumented(routes: routes.map { (method: $0.0, path: $0.1) }, description: CamAPI.description) == [])
    }
}
