import Foundation
import Testing
@testable import CamCore

/// What a hostile barcode could hold.
let hostile = ["../../../etc/passwd", "..", ".", "...", "/etc/passwd", "a/b\\c:d", ".hidden", "x\r\nX-Evil: 1", "\u{0}\u{1}\u{7f}", "a?b=c&d#e", "%2e%2e%2f", "{date}",
               "\"; filename=\"evil", "~/x", "", "   ", "\u{202E}gpj.exe", String(repeating: "é", count: 400), "CON", "@evil.com", "//evil.com", "\u{2028}a\u{2029}", "\u{85}b"]

func facts(_ form: [String: String] = [:], camera: String = "Desk Cam", width: Int = 1920, height: Int = 1080) -> SnapFacts {
    SnapFacts(id: UUID(uuidString: "3F2A6C1E-8B4D-4E57-9A10-6D2C5B7E8F90")!, taken: Date(timeIntervalSince1970: 1_798_452_645), zone: "Europe/Rome",
              width: width, height: height, camera: camera, trigger: .timer, counter: 42, form: form)
}

@Suite struct TemplateTests {
    @Test(arguments: [
        ("{date}", "2026-12-28"), ("{time}", "11-10-45"), ("{datetime:yyyy-MM-dd_HH-mm-ss}", "2026-12-28_11-10-45"), ("{datetime}", "2026-12-28_11-10-45"),
        ("{datetime:yy'T'}", "26T"), ("{width}x{height}", "1920x1080"), ("{resolution}", "1920x1080"), ("{camera}", "Desk Cam"), ("{format}", "webp"),
        ("{trigger}", "timer"), ("{counter}", "42"), ("{id}", "3f2a6c1e-8b4d-4e57-9a10-6d2c5b7e8f90"), ("{form.sku}", "A1"), ("{form.gone}", ""),
        ("{{date}}", "{date}"), ("a{{{counter}}}b", "a{42}b"), ("plain", "plain"), ("", ""),
    ]) func placeholders(_ text: String, _ expected: String) throws {
        #expect(try Template(text).plain(facts(["sku": "A1"]), .webp) == expected)
    }

    @Test(arguments: [("{nope}", Template.Problem.unknown("nope")), ("{}", .unknown("")), ("{Date}", .unknown("Date")), ("{ date }", .unknown(" date ")), ("{datetime:}", .unknown("datetime:")),
                      ("{form.}", .unknown("form.")), ("{form.a b}", .unknown("form.a b")), ("{date", .unclosed), ("a}b", .strayBracket), ("{a{b}", .unknown("a{b"))])
    func mistakes(_ text: String, _ problem: Template.Problem) {
        #expect(throws: problem) { try Template(text) }
    }

    @Test func formFieldsMustExist() throws {
        _ = try Template("{form.sku}", formKeys: ["sku"])
        #expect(throws: Template.Problem.unknown("form.lot")) { try Template("{form.sku}{form.lot}", formKeys: ["sku"]) }
    }

    @Test func aValueIsNeverReadAsATemplate() throws {
        #expect(try Template("{form.a}").plain(facts(["a": "{counter}{form.a}"]), .jpeg) == "{counter}{form.a}")
    }

    @Test func fileNamesAndSubfolders() throws {
        let f = facts(["sku": "A/1", "lot": ".7"], camera: "FaceTime HD: Camera")
        func path(_ t: String) throws -> String { try Template(t).path(f, .jpeg).joined(separator: "|") }
        #expect(try path("{date}/{form.sku}") == "2026-12-28|A-1.jpg")
        #expect(try path("{camera}/{form.lot}/x") == "FaceTime HD- Camera|7|x.jpg")
        #expect(try path("a.{format}") == "a.jpg")
        #expect(try path("a.JPG") == "a.jpg")
        #expect(try path("a.png") == "a.png.jpg")
        #expect(try path("../../{form.sku}") == "_|_|A-1.jpg")
        #expect(try path("/abs//x") == "abs|x.jpg")
        #expect(try path("{form.none}") == "_.jpg")
        #expect(try Template("{date}/{form.sku}").fileName(f, .png) == "2026-12-28-A-1.png")
    }

    @Test(arguments: hostile) func hostileTextInAFileName(_ text: String) throws {
        for template in ["{form.a}", "x{form.a}", "{form.a}/{form.a}/y", "{form.a}{form.a}"] {
            for part in try Template(template).path(facts(["a": text]), .avif) {
                #expect(!part.isEmpty && !part.hasPrefix(".") && !part.contains("/") && !part.contains("\\") && !part.contains(":"))
                #expect(part.utf8.count <= 210)
                #expect(!part.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
            }
        }
    }

    @Test(arguments: hostile) func hostileTextInAURL(_ text: String) throws {
        let h = HeaderName(name: "X-Code"), p = HeaderName(name: "code")
        for body in BodyKind.allCases {
            var draft = DestinationDraft(Destination(fileName: "{form.a}", body: body, headers: [h], parameters: [p]))
            draft.url = "https://api.example.com/items/{form.a}/photo?q={form.a}&fixed=1"
            draft.values = [h.id: "code {form.a}", p.id: "{form.a}"]
            let (d, s) = try draft.validated(formKeys: ["a"])
            let parcel = Parcel(capture: UUID(), taken: Date(), format: .jpeg, facts: facts(["a": text]))
            let r = try #require(RequestBuilder.request(parcel, image: Data("IMG".utf8), to: d, secrets: s, boundary: "B"))
            let url = try #require(r.url), parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(url.absoluteString.hasPrefix("https://api.example.com/items/"))
            #expect(url.port == nil)
            #expect(url.fragment() == nil)
            #expect(parts.user == nil)
            // Still items, one step, photo, however the server reads the path.
            #expect(url.standardized.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: false).count == 4)
            #expect(url.standardized.path().hasPrefix("/items/") && url.standardized.path().hasSuffix("/photo"))
            #expect(parts.queryItems?.first { $0.name == "q" }?.value == text)
            #expect(parts.queryItems?.contains { $0.name == "fixed" && $0.value == "1" } == true)
            let expected = body == .raw ? 3 : 2
            #expect(parts.queryItems?.count == expected)
            let header = try #require(r.value(forHTTPHeaderField: "X-Code"))
            #expect(header.hasPrefix("code") && !header.unicodeScalars.contains { $0.value < 32 || $0.value == 127 })
            #expect(r.allHTTPHeaderFields?["X-Evil"] == nil)
            guard body == .multipart else { continue }
            let sent = String(decoding: r.httpBody!, as: UTF8.self)
            // Two parts, and the text can't start another one.
            #expect(sent.components(separatedBy: "--B").count == 4)
            let name = try #require(sent.firstMatch(of: /filename="([^"\r\n]*)"\r\n/))
            #expect(!name.output.1.hasPrefix(".") && !name.output.1.contains("/"))
        }
    }

    @Test func brokenTemplatesCannotBeSaved() {
        func problem(_ change: (inout DestinationDraft) -> Void) -> DestinationProblem? {
            let h = HeaderName(name: "X-A"), p = HeaderName(name: "b")
            var draft = DestinationDraft(Destination(headers: [h], parameters: [p]))
            draft.url = "https://example.com"
            draft.values = [h.id: "1", p.id: "2"]
            change(&draft)
            do { _ = try draft.validated(formKeys: ["sku"]); return nil } catch { return error }
        }
        #expect(problem { _ in } == nil)
        #expect(problem { $0.url = "https://example.com/{form.sku}?a={date}" } == nil)
        #expect(problem { $0.url = "https://example.com/{x}" } == .template(.unknown("x")))
        #expect(problem { $0.url = "https://example.com/?a={form.lot}" } == .template(.unknown("form.lot")))
        #expect(problem { $0.url = "https://{form.sku}.example.com/" } == .serverTemplate)
        #expect(problem { $0.url = "{form.sku}" } == .serverTemplate || problem { $0.url = "{form.sku}" } == .url)
        #expect(problem { $0.destination.fileName = "{date" } == .template(.unclosed))
        #expect(problem { d in d.values = d.values.mapValues { _ in "}" } } == .template(.strayBracket))
        #expect(problem { $0.destination.parameters[0].name = "" } == .parameterName)
    }

    @Test func aFieldThatIsGoneIsNoticed() throws {
        var draft = DestinationDraft()
        draft.url = "https://example.com/{form.sku}"
        let (d, _) = try draft.validated(formKeys: ["sku", "lot"])
        #expect(d.formKeys == ["sku"])
        #expect(d.missingKey(["sku"]) == nil)
        #expect(d.missingKey(["lot"]) == "sku")
    }

    @Test func parametersGoBeforeTheFileOrInTheQuery() throws {
        let p = HeaderName(name: "lot no"), secrets = DestinationSecrets(server: "https://example.com:443", query: "k=1", parameters: [p.id: "{counter} & more"])
        let parcel = Parcel(capture: UUID(), taken: Date(), format: .png, facts: facts())
        var d = Destination(fileName: "{counter}", url: "https://example.com/a", parameters: [p])
        let form = try #require(RequestBuilder.request(parcel, image: Data("IMG".utf8), to: d, secrets: secrets, boundary: "B"))
        #expect(String(decoding: form.httpBody!, as: UTF8.self) == "--B\r\nContent-Disposition: form-data; name=\"lot no\"\r\n\r\n42 & more\r\n--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"42.png\"\r\nContent-Type: image/png\r\n\r\nIMG\r\n--B--\r\n")
        d.body = .raw
        #expect(RequestBuilder.request(parcel, image: Data(), to: d, secrets: secrets)?.url?.absoluteString == "https://example.com/a?k=1&lot%20no=42%20%26%20more")
    }
}

@Suite struct UpgradeTests {
    /// Exactly what 0.1.0 writes.
    static let id = "6F1D5B0A-2C3E-4F5A-8B7C-9D0E1F2A3B4C", header = "0A1B2C3D-4E5F-4A6B-8C7D-0E1F2A3B4C5D"
    static let settings = """
    {"cron":"0 9 * * 1-5","cronOn":true,"destinations":[{"body":"multipart","encoding":{"format":"jpeg","quality":0.8},"fieldName":"file",\
    "headers":[{"id":"\(header)","name":"Authorization"}],"id":"\(id)","maxRetryTime":3600,"method":"POST","name":"Log","onFailure":"queue",\
    "timeout":30,"url":"https://example.com/up%7Bx%7D"}],"edit":{"crop":{"height":0.5,"width":0.5,"x":0,"y":0},"masks":[]},\
    "httpOn":true,"mcpOn":false,"port":47340,"timerOn":false,"timerSeconds":300}
    """
    static let secrets = #"{"headers":["\#(header)","{\"token\":\"a\"}"],"query":"k=1","server":"https:\/\/example.com:443"}"#

    @Test func settingsFrom010() throws {
        let folder = scratch()
        try Data(Self.settings.utf8).write(to: folder.appendingPathComponent("settings.json"))
        let s = SettingsFile(folder: folder).load()
        let d = try #require(s.destinations.first)
        #expect(s.cronOn && s.httpOn && s.edit.crop.width == 0.5)
        #expect(d.kind == .url && d.fileName.isEmpty && d.parameters.isEmpty && d.maxRetryTime == 3600)
        #expect(s.form == FormSettings() && s.showsSnapshots && s.grant == .off)
        // 0.1.0 used Holler's port. It moves once, and a later choice of that port is kept.
        #expect(s.port == 47350)
        var chosen = s
        chosen.port = 47340
        try SettingsFile(folder: folder).save(chosen)
        #expect(SettingsFile(folder: folder).load().port == 47340)

        // Header values with curly brackets were only text then, and still are.
        let secrets = try JSONDecoder().decode(DestinationSecrets.self, from: Data(Self.secrets.utf8))
        #expect(secrets.belong(to: d))
        let parcel = Parcel(capture: UUID(), taken: Date(timeIntervalSince1970: 1_798_452_000), format: .jpeg, facts: facts())
        let r = try #require(RequestBuilder.request(parcel, image: Data("IMG".utf8), to: d, secrets: secrets))
        #expect(r.value(forHTTPHeaderField: "Authorization") == #"{"token":"a"}"#)
        #expect(r.url?.absoluteString == "https://example.com/up%7Bx%7D?k=1")
        #expect(String(decoding: r.httpBody!, as: UTF8.self).contains("filename=\"snap-20261228T100000Z.jpg\""))

        // Saving again changes nothing, and escapes only once.
        var (again, saved) = try DestinationDraft(d, secrets: secrets).validated()
        #expect(again.hasQuery && again.valued.count == 1)
        (again.hasQuery, again.valued) = (false, [])
        #expect(again == d)
        let reread = try JSONDecoder().decode(DestinationSecrets.self, from: JSONEncoder().encode(saved))
        #expect(reread == saved && saved.headers == secrets.headers)
    }

    @Test func queueAndHistoryFrom010() async throws {
        let server = try await TestServer(), folder = scratch(), item = UUID(), capture = UUID()
        let queue = folder.appendingPathComponent("queue"), old = folder.appendingPathComponent("history")
        for f in [queue, old] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        try Data(#"{"attempts":1,"bytes":3,"destination":"\#(Self.id)","id":"\#(item)","parcel":{"capture":"\#(capture)","format":"jpeg","taken":820144800},"queued":\#(Date().timeIntervalSinceReferenceDate)}"#.utf8)
            .write(to: queue.appendingPathComponent("\(item).json"))
        try Data("IMG".utf8).write(to: queue.appendingPathComponent("\(item).image"))
        try Data(#"[{"height":480,"id":"\#(capture)","sends":[{"delivery":{"attempts":1,"state":"queued"},"destination":"\#(Self.id)","name":"Log"}],"taken":820144800,"trigger":"timer","width":640}]"#.utf8)
            .write(to: old.appendingPathComponent("history.json"))
        let history = History(folder: old)
        await history.load()
        #expect(await history.records.count == 1)
        let d = Destination(id: UUID(uuidString: Self.id)!, name: "Log", url: server.url)
        let q = Deliverer(folder: queue, sender: AnySender(vault: Vault(store: MemoryStore()))) { await history.update($0, $1, $2) }
        await q.start([d])
        try await until { await history.records[0].sends[0].delivery.state == .sent }
        #expect(server.requests.count == 1)
        #expect(await history.records[0].outcome == .sent)
    }
}
