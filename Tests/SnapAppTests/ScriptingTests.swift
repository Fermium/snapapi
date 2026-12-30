import SnapCore
import Foundation
import Testing

/// Runs real scripts, as real Apple events, against the built app in its pretend mode (see ScriptTests.swift in the app).
/// The app is a copy with an identifier of its own, so nothing reaches a SnapAPI that is running on this Mac.
@Suite(.serialized) struct ScriptingTests {
    private final class Token {}

    enum Expect: Sendable {
        case gives(String)
        /// An error whose message has this text.
        case refuses(String)
        case matches(String)
    }

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// In order, each on the state the ones before left.
    private static let steps: [(String, Expect)] = [
        // The app.
        ("name", .gives("\"SnapAPI Test\"")), ("version", .matches(#""\d+\.\d+.*""#)), ("frontmost", .gives("false")), ("camera access", .gives("\"allowed\"")), ("camera on", .gives("false")), ("last problem", .gives("missing value")),
        // Cameras and formats.
        ("{name, id} of every camera", .gives(#"{{"Desk", "Door"}, {"desk", "door"}}"#)),
        ("{name, format kind, pixel width, pixel height} of last picture format of camera \"Desk\"", .gives(#"{"2592 x 1944 photo", "photo", 2592, 1944}"#)),
        ("{automatic camera, automatic format, name of current camera, name of current format}", .gives(#"{true, true, "Desk", "1920 x 1080 video"}"#)),
        ("set current format to picture format \"1280 x 720 video\" of camera \"Desk\"\n{automatic format, pixel width of current format}", .gives("{false, 1280}")),
        ("set current camera to camera \"Door\"\n{automatic camera, name of current camera}", .gives(#"{false, "Door"}"#)),
        ("set current format to picture format 1 of camera \"Desk\"", .refuses("belongs to another camera")),
        ("set current camera to \"Nope\"", .refuses("")), ("name of current camera", .gives("\"Door\"")),
        ("set automatic camera to true\nset automatic format to true\n{automatic camera, automatic format}", .gives("{true, true}")),
        ("set automatic format to false\npixel width of current format", .gives("1920")), ("set automatic format to true", .gives("")),
        ("make new camera", .refuses("")), ("delete camera 1", .refuses("")),
        // Rotation, crop, masks and logo.
        ("rotation", .gives("0")), ("set rotation to 45", .refuses("0, 90, 180 or 270")), ("set rotation to 360", .refuses("")),
        ("set crop area to {0.0, 0.0, 0.5, 1.0}\nset rotation to 90\n{rotation, crop area}", .gives("{90, {0.0, 0.0, 1.0, 0.5}}")),
        ("set rotation to 0\ncrop area", .gives("{0.0, 0.0, 0.5, 1.0}")), ("set crop area to {0.0, 0.0, 1.0, 1.0}", .gives("")),
        ("crop area", .gives("{0.0, 0.0, 1.0, 1.0}")),
        ("set crop area to {0.0, 0.0, 0.5, 0.5}\ncrop area", .gives("{0.0, 0.0, 0.5, 0.5}")),
        ("set crop area to {0.5, 0.5, 0.6, 0.5}", .refuses("outside the picture")), ("set crop area to {1, 2}", .refuses("left, top, width, height")),
        ("set crop area to \"all\"", .refuses("")), ("set crop area to {0, 0, 0.01, 1}", .refuses("at least 0.05")), ("crop area", .gives("{0.0, 0.0, 0.5, 0.5}")),
        ("set m to make new mask with properties {area:{0.1, 0.1, 0.2, 0.2}}\n{class of m, area of m, id of m = id of mask 1}", .gives("{mask, {0.1, 0.1, 0.2, 0.2}, true}")),
        ("make new mask", .refuses("4 numbers")), ("make new mask with properties {area:{0, 0, 2, 2}}", .refuses("from 0 to 1")), ("count masks", .gives("1")),
        ("set area of mask 1 to {0, 0, 0.3, 0.3}\narea of mask 1", .gives("{0.0, 0.0, 0.3, 0.3}")),
        ("{exists mask 1, exists mask 2}", .gives("{true, false}")), ("delete mask 2", .refuses("")), ("delete every mask\ncount masks", .gives("0")),
        ("{logo set, logo file, logo position}", .gives("{false, missing value, missing value}")), ("set logo position to {0, 0, 0.5}", .refuses("logo file first")),
        ("set logo file to POSIX file \"@DIR@/not.png\"", .refuses("isn't a PNG")), ("set logo file to POSIX file \"@DIR@/none.png\"", .refuses("can't be read")), ("logo set", .gives("false")),
        ("set logo file to POSIX file \"@DIR@/logo.png\"\n{logo set, POSIX path of (logo file as alias) ends with \"logo.png\"}", .gives("{true, true}")),
        ("set logo position to {0.5, 0.5, 0.25}\nlogo position", .gives("{0.5, 0.5, 0.25}")), ("remove logo\nlogo set", .gives("false")),
        // Triggers.
        ("{name, enabled} of triggers", .gives(#"{{"timer", "schedule", "shortcut"}, {false, false, false}}"#)), ("id of trigger 1", .gives("\"timer\"")),
        ("set interval of trigger \"timer\" to 3600\nset enabled of trigger \"timer\" to true\n{interval, enabled} of trigger \"timer\"", .gives("{3600.0, true}")),
        ("set enabled of trigger \"timer\" to false", .gives("")), ("set interval of trigger \"timer\" to 0", .refuses("from 1 to 604800")), ("set interval of trigger \"schedule\" to 5", .refuses("doesn't have that")),
        ("set cron expression of trigger \"schedule\" to \"0 9 1 1 *\"\nset enabled of trigger \"schedule\" to true\nset n to next run of trigger \"schedule\"\n{cron expression of trigger \"schedule\", enabled of trigger \"schedule\", class of n}", .gives(#"{"0 9 1 1 *", true, date}"#)),
        ("set cron expression of trigger \"schedule\" to \"61 * * * *\"", .refuses("Can't read 61")), ("cron expression of trigger \"schedule\"", .gives("\"0 9 1 1 *\"")),
        ("set enabled of every trigger to false\nenabled of triggers", .gives("{false, false, false}")), ("next run of trigger 1", .gives("missing value")),
        ("key combination of trigger \"shortcut\"", .gives("missing value")), ("set enabled of trigger \"shortcut\" to true", .refuses("key combination")),
        ("set key combination of trigger \"shortcut\" to \"control-option-shift-command-F19\"\n{key combination, enabled} of trigger \"shortcut\"", .gives(#"{"control-option-shift-command-F19", true}"#)),
        ("set key combination of trigger \"shortcut\" to \"S\"", .refuses("Add control")), ("set key combination of trigger \"shortcut\" to \"control-nothing\"", .refuses("like control-option-S")),
        ("set enabled of trigger \"shortcut\" to false\nkey combination of trigger \"shortcut\"", .gives("missing value")),
        ("make new trigger", .refuses("always three")), ("delete trigger 1", .refuses("")),
        // The form.
        ("set f to make new form field with properties {name:\"Part number\", required:true, fill from BuBuCode:true}\n{name, field key, field type, required, starting value, choices, fill from BuBuCode, position} of f", .gives(#"{"Part number", "part_number", "text", true, "", {}, true, 1}"#)),
        ("make new form field with properties {name:\"Grade\", field type:\"choice\", choices:{\"A\", \"B\"}, starting value:\"B\"}\nmake new form field with properties {name:\"Checked\", field key:\"ok\", field type:\"toggle\", starting value:true, position:1}\nfield key of form fields", .gives(#"{"ok", "part_number", "grade"}"#)),
        ("make new form field with properties {name:\"X\", field key:\"ok\"}", .refuses("Another field has this key")), ("make new form field with properties {name:\"X\", field type:\"date\"}", .refuses("text, toggle or choice")),
        ("make new form field with properties {name:\"X\", field type:\"choice\", choices:{\"a\"}}", .refuses("two choices")), ("make new form field", .refuses("Enter a label")), ("count form fields", .gives("3")),
        ("set position of form field \"Checked\" to 3\nset name of form field \"Checked\" to \"Seen\"\nset field key of form field \"Seen\" to \"seen\"\n{name, field key} of form fields", .gives(#"{{"Part number", "Grade", "Seen"}, {"part_number", "grade", "seen"}}"#)),
        ("set field key of form field 1 to \"a b\"", .refuses("Use letters")), ("set starting value of form field \"Grade\" to \"Z\"", .refuses("one of the choices")), ("set position of form field 1 to 9", .refuses("from 1 to 3")),
        ("set choices of form field \"Grade\" to {\"C\", \"D\"}\n{choices, starting value} of form field \"Grade\"", .gives(#"{{"C", "D"}, ""}"#)),
        ("set field type of form field \"Seen\" to \"text\"\nset fill from BuBuCode of form field \"Seen\" to true\nset required of form field \"Seen\" to true\nset starting value of form field \"Seen\" to \"x\"\n{field type, fill from BuBuCode, required, starting value} of form field \"Seen\"", .gives(#"{"text", true, true, "x"}"#)),
        ("delete form field \"Seen\"\nset form enabled to true\n{form enabled, form open, count form fields}", .gives("{true, false, 2}")),
        // Destinations.
        ("set d to make new destination with properties {name:\"Log\", address:\"http://127.0.0.1:9/{form.part_number}?key=hunter2\"}\n{name, destination kind, address, query set, folder path, file name template} of d", .gives(#"{"Log", "URL", "http://127.0.0.1:9/{form.part_number}", true, "", ""}"#)),
        ("{request method, body kind, file field, image format, image quality, time limit, failure action, maximum retry time, queued count} of destination \"Log\"", .gives(#"{"POST", "form file", "file", "JPEG", 80, 30.0, "queue", 3600.0, 0}"#)),
        ("tell destination \"Log\"\nset request method to \"put\"\nset body kind to \"image only\"\nset file field to \"f\"\nset image format to \"webp\"\nset image quality to 55\nset time limit to 5\nset failure action to \"drop\"\nset failure action to \"queue\"\nset maximum retry time to 600\nset file name template to \"{counter}\"\nget {request method, body kind, file field, image format, image quality, time limit, failure action, maximum retry time, file name template}\nend tell", .gives(#"{"PUT", "image only", "f", "WebP", 55, 5.0, "queue", 600.0, "{counter}"}"#)),
        ("set request method of destination 1 to \"GET\"", .refuses("POST or PUT")), ("set image format of destination 1 to \"GIF\"", .refuses("JPEG, PNG, AVIF or WebP")), ("set image quality of destination 1 to 500", .refuses("from 10 to 100")),
        ("set address of destination 1 to \"ftp://x\"", .refuses("http or https")), ("set address of destination 1 to \"http://a.example/{nope}\"", .refuses("Unknown placeholder {nope}")), ("set folder path of destination 1 to \"/tmp\"", .refuses("Only a folder")),
        ("set destination kind of destination 1 to \"folder\"", .refuses("")), ("make new destination with properties {name:\"X\"}", .refuses("http or https")), ("make new destination with properties {folder path:\"/nope/nope\"}", .refuses("doesn't exist")),
        ("count destinations", .gives("1")), ("address of destination 1", .gives("\"http://127.0.0.1:9/{form.part_number}\"")),
        // Secrets go in and never come out.
        ("make new header at end of headers of destination \"Log\" with properties {name:\"Authorization\", secret value:\"Bearer hunter2\"}\ntell destination \"Log\" to make new parameter with properties {name:\"lot\"}\n{name of headers, value set of headers, name of parameters, value set of parameters} of destination \"Log\"", .gives(#"{{"Authorization"}, {true}, {"lot"}, {false}}"#)),
        ("secret value of header 1 of destination 1", .refuses("Access not allowed")), ("secret value of parameter 1 of destination 1", .refuses("Access not allowed")), ("properties of header 1 of destination 1", .matches("(?!.*hunter2).*")),
        ("set secret value of parameter \"lot\" of destination 1 to \"{counter}\"\nset name of parameter \"lot\" of destination 1 to \"n\"\n{name, value set} of parameter 1 of destination 1", .gives(#"{"n", true}"#)),
        ("make new header at end of headers of destination 1 with properties {name:\"Host\", secret value:\"x\"}", .refuses("set for you")), ("make new header with properties {name:\"A\"}", .refuses("which destination")), ("count headers of destination 1", .gives("1")),
        ("set address of destination 1 to \"http://127.0.0.1:9/other\"\n{value set of header 1, query set} of destination 1", .gives("{true, false}")),
        ("set address of destination 1 to \"http://127.0.0.1:8/{form.part_number}\"\n{value set of header 1, value set of parameter 1, query set} of destination 1", .gives("{false, false, false}")),
        ("delete parameter 1 of destination 1", .gives("")), ("delete header \"Authorization\" of destination 1\n{count headers of destination 1, count parameters of destination 1}", .gives("{0, 0}")),
        ("set d to make new destination with properties {name:\"Files\", folder path:\"@DIR@/out\", image format:\"PNG\"}\n{destination kind, folder path, file name template} of d", .gives(#"{"folder", "@DIR@/out", "{datetime:yyyy-MM-dd_HH-mm-ss}"}"#)),
        ("set file name template of destination \"Files\" to \"{form.part_number}/{resolution}\"\nset name of destination \"Files\" to \"Disk\"\nset folder path of destination \"Disk\" to \"@DIR@/out\"\nmake new header at end of headers of destination \"Disk\" with properties {name:\"A\"}", .refuses("Only a URL")),
        ("test destination \"Disk\"", .gives(#""4006381333931/640x360.png""#)), ("test destination \"Log\"", .refuses("Can't connect")), ("test destination \"Nope\"", .refuses("no destination Nope")), ("test destination (destination \"Log\")", .refuses("Can't connect")),
        // Templates.
        ("{fill template \"{{a}} {width} {form.part_number}\", fill template \"a/{form.part_number}\" used as \"file name\" in format \"AVIF\", fill template \"http://x/{resolution}\" used as \"URL\", fill template \"v {counter}\" used as \"header\"}", .gives(#"{"{a} 960 4006381333931", "a/4006381333931.avif", "http://x/960x540", "v 1"}"#)),
        ("fill template \"{nope}\"", .refuses("Unknown placeholder")), ("fill template \"x\" used as \"poem\"", .refuses("Used as must be")),
        // Snapshots, the queue and the history.
        ("take snapshot with values {nope:1}", .refuses("no field nope")), ("take snapshot with values 5", .refuses("")),
        ("set r to take snapshot with values {part_number:\"A/1\", grade:\"c\"}\n{state of r, id of r is id of snapshot 1, state of snapshot 1, trigger name of snapshot 1}", .gives(#"{"queued", true, "queued", "Another app"}"#)),
        ("set d to date taken of snapshot 1\n{pixel width of snapshot 1, pixel height of snapshot 1, class of d, problem of snapshot 1}", .gives("{320, 180, date, missing value}")),
        ("{name, state, detail, attempts} of deliveries of snapshot 1", .gives(#"{{"Log", "Disk"}, {"queued", "sent"}, {"Can't connect", "A-1/320x180.png"}, {1, 1}}"#)), ("class of (get next try of delivery \"Log\" of snapshot 1)", .gives("date")), ("id of delivery 1 of snapshot 1 is id of destination 1", .gives("true")),
        ("{count queue items, destination name of queue item 1, attempts of queue item 1, class of (get next try of queue item 1), class of (get date taken of queue item 1), byte size of queue item 1 > 100, queued count of destination 1, class of (get id of queue item 1)}", .gives(#"{1, "Log", 1, date, date, true, 1, text}"#)),
        ("retry queue for destination \"Disk\"\nretry queue for destination (destination \"Log\")\nretry queue\ndelay 2\nattempts of queue item 1 > 1", .gives("true")),
        ("clear queue for destination \"Disk\"\ncount queue items", .gives("1")), ("clear queue\n{count queue items, state of snapshot 1, problem of snapshot 1}", .gives(#"{0, "failed", "Log: Queue cleared"}"#)),
        ("delete destination \"Log\"\nid of (take snapshot with values {part_number:true, |grade|:\"D\"} scanned text \"left over\") is id of (first snapshot whose state is \"sent\")", .gives("true")),
        ("state of (take snapshot with values {part_number:\"\"} scanned text \"4006\")", .gives("\"sent\"")),
        // Without the required value a person is asked, and the caller isn't kept waiting.
        ("set r to take snapshot\n{state of r, form open}", .gives(#"{"waiting for form", true}"#)), ("state of (take snapshot with values {part_number:\"1\"})", .gives("\"skipped\"")),
        ("{state, problem} of snapshot 1", .gives(#"{"skipped", "A form was open"}"#)),
        // A file, with nothing sent and no form.
        ("save snapshot to POSIX file \"@DIR@/a.webp\"", .gives("\"@DIR@/a.webp\"")), ("save snapshot to POSIX file \"@DIR@/a.webp\"", .refuses("exists already")), ("save snapshot to POSIX file \"@DIR@/b\" in format \"PNG\" with quality 50", .gives("\"@DIR@/b\"")),
        ("save snapshot to POSIX file \"@DIR@/c\"", .refuses("which format")), ("save snapshot to POSIX file \"@DIR@/no/c.jpg\"", .refuses("Can't write")), ("save snapshot", .refuses("where to save")),
        ("clear history\ncount snapshots", .gives("0")),
        // The local server. The port is one nobody is likely to use.
        ("{HTTP API enabled, MCP enabled, API port, API status, API address}", .gives(#"{false, false, 47350, "off", "http://127.0.0.1:47350"}"#)),
        ("set API port to 80", .refuses("from 1024 to 65535")), ("set API port to 58431\nset HTTP API enabled to true\nset MCP enabled to true\n{API status, API token set}", .gives(#"{"running", true}"#)),
        ("renew API token\nset HTTP API enabled to false\nset MCP enabled to false\nAPI status", .gives("\"off\"")), ("API token", .refuses("")),
        ("set show snapshots to false\nshow snapshots", .gives("false")), ("set show snapshots to true\nshow snapshots", .gives("true")), ("set start at login to true\nstart at login", .gives("true")), ("set start at login to false\nstart at login", .gives("false")), ("set name to \"x\"", .refuses("")),
        ("show settings pane \"Form\"", .gives("")), ("show settings pane \"Nope\"", .refuses("The pane must be")),
    ]

    private static let javaScript: [(String, Expect)] = [
        ("app.cameras.name().join()", .gives(#""Desk,Door""#)), ("app.formEnabled()", .gives("true")), ("app.cropArea = [0, 0, 1, 1]; app.cropArea().join()", .gives(#""0,0,1,1""#)),
        ("app.masks.push(app.Mask({area: [0, 0, 0.5, 0.5]})); app.masks.length", .gives("1")), ("app.destinations.byName('Disk').imageQuality = 5", .refuses("from 10 to 100")),
        ("app.destinations.byName('Disk').headers.length", .gives("0")), ("app.takeSnapshot({withValues: {part_number: 'J'}}).state", .gives(#""skipped""#)),
        ("app.fillTemplate('{width}', {usedAs: 'text'})", .gives(#""640""#)), ("app.destinations.whose({name: 'Disk'})[0].folderPath()", .gives(#""@DIR@/out""#)),
    ]

    private static let products = Bundle(for: Token.self).bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()

    /// The app as a bundle, with an identifier of its own.
    private func bundle(in work: URL) throws -> URL {
        let fm = FileManager.default, app = work.appendingPathComponent("SnapAPI Test.app"), contents = app.appendingPathComponent("Contents")
        for f in ["MacOS", "Resources"] { try fm.createDirectory(at: contents.appendingPathComponent(f), withIntermediateDirectories: true) }
        try fm.copyItem(at: Self.products.appendingPathComponent("SnapAPIApp"), to: contents.appendingPathComponent("MacOS/SnapAPI"))
        try fm.copyItem(at: Self.root.appendingPathComponent("Resources/SnapAPI.sdef"), to: contents.appendingPathComponent("Resources/SnapAPI.sdef"))
        try String(contentsOf: Self.root.appendingPathComponent("Resources/Info.plist"), encoding: .utf8)
            .replacingOccurrences(of: "com.fermium.snapapi", with: "com.fermium.snapapi.scripttest").replacingOccurrences(of: ">SnapAPI<", with: ">SnapAPI Test<")
            .write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        return app
    }

    @Test func everyCommandAndProperty() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("cam-scripts-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        let app = try bundle(in: work), scripts = work.appendingPathComponent("scripts"), dir = work.appendingPathComponent("files")
        for f in [scripts, dir.appendingPathComponent("out")] { try fm.createDirectory(at: f, withIntermediateDirectories: true) }
        try Pipeline.encode(SyntheticFrameSource.quadrants(width: 60, height: 20)!, Encoding(format: .png)).write(to: dir.appendingPathComponent("logo.png"))
        try Data("text".utf8).write(to: dir.appendingPathComponent("not.png"))

        func fill(_ s: String) -> String { s.replacingOccurrences(of: "@DIR@", with: dir.path) }
        var expected: [String: (String, Expect)] = [:]
        for (i, (source, expect)) in (Self.steps + Self.javaScript).enumerated() {
            let isJS = i >= Self.steps.count, name = String(format: "%03d.%@", i, isJS ? "js" : "applescript")
            let text = isJS ? "const app = Application.currentApplication();\n\(source)" : "using terms from application \"\(app.path)\"\ntell current application\n\(source)\nend tell\nend using terms from"
            try fill(text).write(to: scripts.appendingPathComponent(name), atomically: true, encoding: .utf8)
            expected[name] = (source, expect)
        }

        let process = Process(), pipe = Pipe()
        process.executableURL = app.appendingPathComponent("Contents/MacOS/SnapAPI")
        process.arguments = ["--run-scripts", scripts.path]
        process.environment = ProcessInfo.processInfo.environment.merging(["DYLD_FRAMEWORK_PATH": Self.products.path, "SNAPAPI_SUPPORT_DIR": work.appendingPathComponent("support").path]) { $1 }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Stuck scripts must not hold up the tests.
        DispatchQueue.global().asyncAfter(deadline: .now() + 100) { if process.isRunning { process.terminate() } }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        var results: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { results[String(parts[0])] = String(parts[1]) }
        }
        for (name, (source, expect)) in expected.sorted(by: { $0.key < $1.key }) {
            let got = results[name] ?? "nothing"
            let fine = switch expect {
            case .gives(let text): got == fill(text)
            case .refuses(let text): got.hasPrefix("error ") && (text.isEmpty || got.replacingOccurrences(of: "’", with: "'").contains(text))
            case .matches(let pattern): (try? Regex(pattern).wholeMatch(in: got)) != nil && !got.hasPrefix("error ")
            }
            #expect(fine, "\(name): \(source.replacingOccurrences(of: "\n", with: " ¶ ")) GAVE \(got)")
        }
        #expect(results["settings"] == "Form")
        // Every camera wait is 120 ms, so a blocked main thread would show.
        #expect(Int(results["longest"] ?? "") ?? 9999 < 3000)
        #expect(!output.contains("hunter2"))
        let sent = try fm.subpathsOfDirectory(atPath: dir.appendingPathComponent("out").path).filter { $0.hasSuffix(".png") }.sorted()
        #expect(sent == ["4006/320x180.png", "4006381333931/640x360.png", "A-1/320x180.png", "true/320x180.png"])
        for (file, type) in [("a.webp", "RIFF"), ("b", "\u{FFFD}PNG")] { #expect(String(decoding: try Data(contentsOf: dir.appendingPathComponent(file)).prefix(4), as: UTF8.self) == type) }
    }

    @Test func nothingInTheDictionaryIsUntested() throws {
        let xml = try XMLDocument(contentsOf: Self.root.appendingPathComponent("Resources/SnapAPI.sdef"), options: [])
        let scripts = Self.steps.map(\.0).joined(separator: "\n")
        for path in ["//command[not(@hidden)]", "//class/property", "//command/parameter[not(@hidden)]", "//class[@name != 'application']"] {
            for node in try xml.nodes(forXPath: path) {
                let name = try #require((node as? XMLElement)?.attribute(forName: "name")?.stringValue)
                // Quitting would end the run.
                if name == "quit" { continue }
                #expect(scripts.contains(name), "no script uses \(name)")
            }
        }
        // One code, one meaning, and one name for each code.
        var names: [String: String] = [:]
        for node in try xml.nodes(forXPath: "//class/property") {
            let e = try #require(node as? XMLElement), code = try #require(e.attribute(forName: "code")?.stringValue), name = try #require(e.attribute(forName: "name")?.stringValue)
            #expect(names[code] ?? name == name, "\(code) is both \(names[code] ?? "") and \(name)")
            names[code] = name
        }
    }

    /// Every sample in the README compiles, in its own language.
    @Test func theSamplesInTheReadmeCompile() throws {
        let app = try bundle(in: FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("cam-samples-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let readme = try String(contentsOf: Self.root.appendingPathComponent("README.md"), encoding: .utf8)
        var languages: Set<Substring> = []
        for sample in readme.matches(of: /(?s)```(applescript|javascript)\n(.*?)```/) {
            languages.insert(sample.output.1)
            let source = sample.output.2.replacingOccurrences(of: "application \"SnapAPI\"", with: "application \"\(app.path)\"").replacingOccurrences(of: "Application(\"SnapAPI\")", with: "Application(\"\(app.path)\")")
            let file = app.deletingLastPathComponent().appendingPathComponent("sample.txt"), process = Process(), pipe = Pipe()
            try source.write(to: file, atomically: true, encoding: .utf8)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
            process.arguments = ["-l", sample.output.1 == "javascript" ? "JavaScript" : "AppleScript", "-o", file.path + ".scpt", file.path]
            process.standardError = pipe
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(source)\n\(String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self))")
        }
        #expect(languages == ["applescript", "javascript"])
    }

    /// The contract with BuBuCode.
    @Test func theAgreedCodesAreInTheDictionary() throws {
        let xml = try XMLDocument(contentsOf: Self.root.appendingPathComponent("Resources/SnapAPI.sdef"), options: [])
        for path in ["//command[@name='take snapshot' and @code='CamASnap']/parameter[@name='with values' and @code='Valu']", "//command[@code='CamASnap']/parameter[@name='scanned text' and @code='ScnT']",
                     "//record-type[@name='snapshot result' and @code='SnRs']/property[@name='id' and @code='ID  ']", "//record-type[@code='SnRs']/property[@name='state' and @code='Stat']"] {
            #expect(try xml.nodes(forXPath: path).count == 1, "\(path)")
        }
    }
}
