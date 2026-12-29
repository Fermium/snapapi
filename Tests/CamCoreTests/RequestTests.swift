import FermiumCore
import Foundation
import Testing
@testable import CamCore

@Suite struct RequestTests {
    let parcel = Parcel(capture: UUID(), taken: Date(timeIntervalSince1970: 1_798_452_000), format: .webp)

    @Test func multipartBody() throws {
        let d = Destination(url: "https://example.com/a", method: .put, fieldName: "pho\"to")
        let r = try #require(RequestBuilder.request(parcel, image: Data("IMG".utf8), to: d, secrets: .init(), boundary: "B"))
        #expect(r.httpMethod == "PUT")
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        #expect(String(decoding: r.httpBody!, as: UTF8.self) == "--B\r\nContent-Disposition: form-data; name=\"pho%22to\"; filename=\"\(parcel.plainName)\"\r\nContent-Type: image/webp\r\n\r\nIMG\r\n--B--\r\n")
        #expect(parcel.plainName == "snap-20261228T100000Z.webp")
    }

    @Test func rawBody() throws {
        let r = try #require(RequestBuilder.request(parcel, image: Data("IMG".utf8), to: Destination(url: "https://example.com/a", body: .raw), secrets: .init()))
        #expect(r.httpBody == Data("IMG".utf8))
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "image/webp")
    }

    @Test func secretsAreSplitFromTheSettings() throws {
        let h = HeaderName(name: " X-Key ")
        var draft = DestinationDraft(Destination(headers: [h]))
        draft.url = " https://example.com/up?token=s3cret&x=a%20b#frag "
        draft.values[h.id] = " v4lue "
        let (d, s) = try draft.validated()
        #expect(d.url == "https://example.com/up")
        #expect(d.headers[0].name == "X-Key")
        #expect(s == DestinationSecrets(server: "https://example.com:443", query: "token=s3cret&x=a%20b", headers: [h.id: "v4lue"]))
        let saved = String(decoding: try JSONEncoder().encode(d), as: UTF8.self)
        #expect(!saved.contains("s3cret") && !saved.contains("v4lue"))
        // And they come back together.
        #expect(DestinationDraft(d, secrets: s).url == "https://example.com/up?token=s3cret&x=a%20b")
        #expect(RequestBuilder.request(parcel, image: Data(), to: d, secrets: s)?.url?.absoluteString == "https://example.com/up?token=s3cret&x=a%20b")
    }

    @Test(arguments: [("", DestinationProblem.url), ("example.com", .url), ("ftp://example.com", .url), ("file:///etc/passwd", .url), ("https://", .url), ("https://me:pw@example.com", .login)])
    func badURLs(_ url: String, _ problem: DestinationProblem) {
        var draft = DestinationDraft()
        draft.url = url
        #expect(throws: problem) { try draft.validated() }
    }

    @Test(arguments: [("Bad Name", "x", DestinationProblem.headerName), ("", "x", .headerName), ("Host", "x", .reservedHeader), ("content-type", "x", .reservedHeader), ("X-A", "a\r\nX-B: c", .headerValue)])
    func badHeaders(_ name: String, _ value: String, _ problem: DestinationProblem) {
        let h = HeaderName(name: name)
        var draft = DestinationDraft(Destination(headers: [h]))
        draft.url = "https://example.com"
        draft.values[h.id] = value
        #expect(throws: problem) { try draft.validated() }
    }

    @Test func settingsRoundTripAndTolerateOldFiles() throws {
        let folder = scratch(), file = SettingsFile(folder: folder)
        var s = AppSettings()
        s.destinations = [Destination(name: "A", url: "https://example.com", encoding: Encoding(format: .avif, quality: 0.5), maxRetryTime: 600)]
        s.shortcut = Shortcut(keyCode: 1, modifiers: 2)
        s.edit.masks = [Mask(rect: .full)]
        try file.save(s)
        #expect(file.load() == s)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("settings.json").path)[.posixPermissions] as? Int == 0o600)

        try Data(#"{"destinations":[{"id":"\#(UUID().uuidString)","url":"https://example.com"}],"timerSeconds":0,"port":80}"#.utf8).write(to: folder.appendingPathComponent("settings.json"))
        let old = file.load()
        #expect(old.destinations[0].maxRetryTime == 3600)
        #expect(old.timerSeconds == 1)
        #expect(old.port == AppSettings.defaultPort)

        try Data("oops".utf8).write(to: folder.appendingPathComponent("settings.json"))
        #expect(file.load() == AppSettings())
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("settings.unreadable.json").path))
    }

    /// Runs only when asked for, with Keychain dialogs switched off, on a throwaway item.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CAM_KEYCHAIN_TEST"] == "1")) func keychainRoundTrip() throws {
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        let store = KeychainStore(service: "com.fermium.camtoapi.test.\(UUID().uuidString)", label: "Cam to API test")
        #expect(try store.read("a") == nil)
        try store.write(Data("one".utf8), "a")
        try store.write(Data("two".utf8), "a")
        #expect(try store.read("a") == Data("two".utf8))
        try store.write(nil, "a")
        try store.write(nil, "a")
        #expect(try store.read("a") == nil)
    }
}
