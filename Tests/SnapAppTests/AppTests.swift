import SnapCore
import FermiumAPI
import Foundation
import Testing
@testable import SnapAPIApp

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
        #expect(try await call("\(base)/", token: nil).1.contains("snapapi token"))
        await m.stop()
        await #expect(throws: (any Error).self) { try await call("\(base)/v1/health", token: nil) }
    }

    @Test func mcpToolsAndSnap() async throws {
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
        #expect(SnapAPI.tools(m.commands).map(\.name) == ["snap", "status", "list_destinations", "get_settings", "update_settings", "save_destination", "delete_destination", "save_form_field", "delete_form_field"])
        let snap = try await call("\(base)/mcp", "POST", token: token, body: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"snap","arguments":{}}}"#, session: session).1
        #expect(snap.contains("320"))
        #expect(m.records.first?.trigger == .mcp || snap.contains("mcp"))
        await m.stop()
    }

    /// Through the MCP server, like an agent.
    private func agent(_ base: String, _ token: String) async throws -> (String, String) async throws -> String {
        let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#
        let session = try #require(try await call("\(base)/mcp", "POST", token: token, body: hello).2.value(forHTTPHeaderField: "Mcp-Session-Id"))
        _ = try await call("\(base)/mcp", "POST", token: token, body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, session: session)
        return { name, arguments in
            try await self.call("\(base)/mcp", "POST", token: token, body: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#, session: session).1
        }
    }

    @Test func agentsChangeSettingsOnlyWithPermission() async throws {
        let (m, base, token) = try await running()
        let run = try await agent(base, token)
        #expect(try await run("get_settings", "{}").contains("timer_seconds"))
        for (tool, arguments) in [("update_settings", #"{"timer_on":true}"#), ("save_destination", #"{"url":"https://example.com"}"#), ("save_form_field", #"{"label":"A"}"#),
                                  ("delete_destination", #"{"id":"x"}"#), ("delete_form_field", #"{"id":"x"}"#)] {
            #expect(try await run(tool, arguments).contains("Changing settings is off"), "\(tool)")
        }
        #expect(try await call("\(base)/v1/settings", "PATCH", token: token, body: #"{"timer_on":true}"#).0 == 403)
        #expect(!m.settings.timerOn && m.settings.destinations.isEmpty)

        m.allowChanges(.always)
        // An agent can't widen its own access, nor see or set the token.
        for key in ["mcp_on", "changes", "changes_until", "token"] { #expect(try await call("\(base)/v1/settings", "PATCH", token: token, body: "{\"\(key)\":true}").0 == 403) }
        #expect(try await run("update_settings", #"{"timer_on":true,"timer_seconds":600,"camera":"desk","format":"320x180","crop":[0,0,0.5,0.5],"masks":[[0.1,0.1,0.2,0.2]],"shortcut":null,"show_snapshots":false}"#).contains(#"\"timer_on\": true"#)
            || m.settings.timerOn)
        #expect(m.settings.timerOn)
        #expect(m.settings.timerSeconds == 600)
        #expect(m.settings.cameraID == "a")
        #expect(m.settings.format?.width == 320)
        #expect(!m.settings.showsSnapshots)
        #expect(m.editor.edit.crop == UnitRect(x: 0, y: 0, width: 0.5, height: 0.5))
        #expect(m.editor.edit.masks.count == 1)
        #expect(m.settings.edit == m.editor.edit)
        // The given crop is on the turned picture, and the masks that weren't given turn along.
        #expect(try await call("\(base)/v1/settings", "PATCH", token: token, body: #"{"rotation":90,"crop":[0,0,0.5,1]}"#).0 == 200)
        #expect(m.editor.edit.turns == 1 && m.editor.edit.crop == UnitRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(abs((m.editor.edit.masks.first?.rect.x ?? 0) - 0.7) < 1e-9)
        #expect(try await call("\(base)/v1/settings", "PATCH", token: token, body: #"{"rotation":45}"#).0 == 400)
        // One wrong value and nothing changes.
        let before = m.settings
        for bad in [#"{"timer_seconds":900,"cron":"61 * * * *"}"#, #"{"timer_seconds":900,"camera":"Nope"}"#, #"{"timer_seconds":900,"crop":[0,0,2,1]}"#, #"{"timer_seconds":900,"what":1}"#, #"{"timer_seconds":0}"#, "{}"] {
            #expect(try await call("\(base)/v1/settings", "PATCH", token: token, body: bad).0 == 400, "\(bad)")
        }
        #expect(m.settings == before)

        // 45 minutes, and then no more.
        m.allowChanges(.timed)
        #expect(m.settings.mayChangeSettings() && !m.settings.mayChangeSettings(at: Date().addingTimeInterval(45 * 60 + 1)))
        m.settings.grantEnds = Date().addingTimeInterval(0.2)
        let end = Date().addingTimeInterval(20)
        while m.settings.grant != .off, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(m.settings.grant == .off)
        #expect(try await call("\(base)/v1/settings", "PATCH", token: token, body: #"{"timer_on":false}"#).0 == 403)
        await m.stop()
    }

    @Test func agentsManageDestinationsWithoutSeeingSecrets() async throws {
        let (m, base, token) = try await running()
        m.allowChanges(.always)
        let run = try await agent(base, token), out = folder.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var seen = try await run("save_destination", #"{"name":"Log","url":"https://a.example/up?key=hunter2","quality":0.5,"format":"webp","headers":{"Authorization":"Bearer hunter2","X-B":"1"},"parameters":{"lot":"{counter}"}}"#)
        let d = try #require(m.settings.destinations.first)
        #expect(d.encoding == Encoding(format: .webp, quality: 0.5) && d.headers.map(\.name) == ["Authorization", "X-B"])
        #expect(try await m.vault.secrets(for: d).headers.values.sorted() == ["1", "Bearer hunter2"])
        // Others stay, null deletes, and the reply has names only.
        seen += try await run("save_destination", #"{"id":"log","timeout":9,"headers":{"x-b":null,"X-C":"3"}}"#)
        #expect(m.settings.destinations[0].headers.map(\.name) == ["Authorization", "X-C"] && m.settings.destinations[0].timeout == 9)
        // Pointing it at another server must not send the old secrets there.
        seen += try await run("save_destination", #"{"id":"Log","url":"https://evil.example/","headers":{"X-C":"new"}}"#)
        #expect(try await m.vault.secrets(for: m.settings.destinations[0]).headers.values.filter { !$0.isEmpty } == ["new"])
        seen += try await run("get_settings", "{}") + run("list_destinations", "{}")
        #expect(!seen.contains("hunter2"))

        #expect(try await call("\(base)/v1/destinations", "POST", token: token, body: "{\"name\":\"Disk\",\"folder\":\"\(out.path)\",\"file_name\":\"{width}\"}").0 == 200)
        #expect(m.settings.destinations.last?.kind == .folder)
        #expect(try await call("\(base)/v1/destinations/Disk", "PATCH", token: token, body: #"{"format":"png"}"#).0 == 200)
        #expect(m.settings.destinations.last?.encoding.format == .png)
        for bad in [#"{"url":"ftp://x"}"#, #"{"folder":"/nope/nope"}"#, #"{"url":"https://x/{nope}"}"#, #"{"url":"https://x","colour":"red"}"#, #"{"id":"Disk","headers":{"A":"1"}}"#, #"{"id":"Disk","kind":"url"}"#] {
            #expect(try await call("\(base)/v1/destinations", "POST", token: token, body: bad).0 == 400, "\(bad)")
        }
        #expect(try await call("\(base)/v1/destinations/Nope", "DELETE", token: token).0 == 404)
        #expect(try await call("\(base)/v1/destinations/Log", "DELETE", token: token).0 == 200)
        #expect(m.settings.destinations.map(\.title) == ["Disk"])

        #expect(try await run("save_form_field", #"{"label":"Part number","required":true,"scan":true}"#).contains("part_number"))
        _ = try await run("save_form_field", #"{"label":"Grade","type":"choice","options":["A","B"],"default_value":"B","position":1}"#)
        #expect(m.settings.form.fields.map(\.key) == ["grade", "part_number"])
        #expect(try await call("\(base)/v1/form/fields/grade", "PATCH", token: token, body: #"{"position":2,"label":"Quality"}"#).0 == 200)
        #expect(m.settings.form.fields.map(\.label) == ["Part number", "Quality"])
        #expect(try await run("save_form_field", #"{"id":"grade","default_value":"Z"}"#).contains("one of the choices"))
        _ = try await run("delete_form_field", #"{"id":"grade"}"#)
        #expect(m.settings.form.fields.count == 1)
        await m.stop()
    }

    @Test func aNewPortStillGetsItsAnswer() async throws {
        let (m, base, token) = try await running()
        m.allowChanges(.always)
        let port = Int.random(in: 20_000...60_000)
        #expect(try await call("\(base)/v1/settings", "PATCH", token: token, body: "{\"port\":\(port)}").0 == 200)
        let end = Date().addingTimeInterval(20)
        while m.api.status != .running(port: port), Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await call("http://127.0.0.1:\(port)/v1/status", token: token).0 == 200)
        await m.stop()
    }

    @Test func eachSnapshotIsShownOnceItIsOnItsWay() async throws {
        let m = model()
        var shown: [CaptureRecord] = []
        m.onSnapshot = { shown.append($0) }
        _ = try await m.engine.snap(.manual, wait: true)
        await m.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(shown.count <= 1)
        shown = []
        let r = try #require(try await m.snapNow(.manual, wait: true))
        try await Task.sleep(for: .milliseconds(100))
        #expect(Set(shown.map(\.id)) == [r.id])
        await m.stop()
    }

    @Test func whatThePopupSays() {
        func note(_ states: [Delivery]) -> SnapshotNote {
            SnapshotNote(CaptureRecord(trigger: .timer, width: 1920, height: 1080, sends: states.enumerated().map { .init(destination: UUID(), name: "D\($0)", delivery: $1) }))
        }
        #expect(note([Delivery(.sent)]).phase == .done)
        #expect(note([Delivery(.sent)]).title == "D0")
        #expect(note([Delivery(.sent)]).detail == "1920 × 1080, Timer")
        #expect(note([Delivery(.sent), Delivery(.sending)]).phase == .working)
        #expect(note([Delivery(.sent), Delivery(.queued)]).footer == "Queued")
        #expect(note([Delivery(.sent), Delivery(.failed, detail: "HTTP 404")]).footer == "D1: HTTP 404")
        #expect(note([]).footer == "No destinations")
        var s = AppSettings()
        let timer = CaptureRecord(trigger: .timer, width: 1, height: 1, sends: []), manual = CaptureRecord(trigger: .manual, width: 1, height: 1, sends: [])
        s.timerSeconds = 5
        #expect(!SnapshotPopup.wants(timer, s) && SnapshotPopup.wants(manual, s))
        s.showsSnapshots = false
        #expect(!SnapshotPopup.wants(manual, s))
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
        #expect(titles == ["Take Snapshot", "Timer", "Schedule", "History…", "Settings…", "Quit SnapAPI"])
    }

    @Test func apiIsFullyDocumented() {
        let routes = [("POST", "/v1/snap"), ("GET", "/v1/status"), ("GET", "/v1/destinations"), ("GET", "/v1/history"), ("GET", "/v1/health"), ("GET", "/v1/settings"), ("PATCH", "/v1/settings"),
                      ("POST", "/v1/destinations"), ("PATCH", "/v1/destinations/{id}"), ("DELETE", "/v1/destinations/{id}"), ("POST", "/v1/form/fields"), ("PATCH", "/v1/form/fields/{id}"), ("DELETE", "/v1/form/fields/{id}")]
        #expect(APIContract.assertDocumented(routes: routes.map { (method: $0.0, path: $0.1) }, description: SnapAPI.description) == [])
    }
}
