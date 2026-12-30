import Foundation

/// The camtoapi command, without the process around it so tests can run it.
public enum CommandLineTool {
    public struct Output: Equatable, Sendable {
        public var out = ""
        public var err = ""
        public var code: Int32 = 0
    }

    public static let help = """
    Usage: camtoapi <command> [options]

    Commands
      snap          Take a snapshot and send it
      status        Show the camera, the triggers and the queue
      destinations  List where snapshots go
      history       List the last snapshots
      token         Print the token of the local API

    Options
      --json        Print JSON
      --no-wait     snap: return without waiting for the first try
      --value <field>=<value>
                    snap: fill a form field by its key, once per field
      --scanned-text <text>
                    snap: put a barcode's text in the first empty text field
      --version     Print the version
      --help        Print this help

    Values
      With a form turned on, a snapshot that gives every required field goes
      straight out. Otherwise the form opens with the values filled in, and
      snap returns "waiting for form". See camtoapi status for the fields.

    Exit codes
      0  Done, sent, queued or waiting for the form
      1  The capture or a send failed, or the snapshot was skipped
      2  Wrong usage
      3  Cam to API isn't running
    """

    public static func run(_ arguments: [String], call: (ControlRequest) throws -> ControlReply) -> Output {
        var names: [String] = [], json = false, wait = true, values: [String: String]?, scanned: String?
        var rest = arguments[...]
        while let a = rest.popFirst() {
            switch a {
            case "--value":
                guard let pair = rest.popFirst(), let split = pair.firstIndex(of: "="), split != pair.startIndex else { return usage("--value needs <field>=<value>") }
                values = values ?? [:]
                values![String(pair[..<split])] = String(pair[pair.index(after: split)...])
            case "--scanned-text":
                guard let text = rest.popFirst() else { return usage("--scanned-text needs a text") }
                scanned = text
            case "--json": json = true
            case "--no-wait": wait = false
            case "--version", "-v": return Output(out: CamApp.version)
            case "--help", "-h", "help": return Output(out: help)
            default:
                if a.hasPrefix("-") { return usage("Unknown option \(a)") }
                names.append(a)
            }
        }
        guard let first = names.first else { return usage("Missing command") }
        guard names.count == 1, let command = CommandName(rawValue: first), CommandName.forCommandLine.contains(command) else { return usage("Unknown command \(names.joined(separator: " "))") }
        guard wait || command == .snap else { return usage("--no-wait works with snap only") }
        guard command == .snap || (values == nil && scanned == nil) else { return usage("Values work with snap only") }
        do {
            let reply = try call(ControlRequest(command: command, wait: command == .snap ? wait : nil, values: values, scannedText: scanned))
            if let error = reply.error { return Output(err: error.message, code: 1) }
            let text = reply.result ?? "{}"
            let data = Data(text.utf8)
            var code: Int32 = 0
            if command == .snap, let r = try? WireJSON.decode(CaptureReport.self, from: data),
               r.state == "skipped" || r.sends.contains(where: { $0.state == "failed" || $0.state == "dropped" }) { code = 1 }
            return Output(out: json ? text : try plain(command, data), code: code)
        } catch ControlSocket.Failure.notRunning {
            return Output(err: "Cam to API isn't running", code: 3)
        } catch {
            return Output(err: "Cam to API didn't answer", code: 1)
        }
    }

    private static func usage(_ problem: String) -> Output {
        Output(err: "\(problem)\nTry camtoapi --help", code: 2)
    }

    private static func plain(_ command: CommandName, _ data: Data) throws -> String {
        switch command {
        case .snap: return capture(try WireJSON.decode(CaptureReport.self, from: data))
        case .history:
            let list = try WireJSON.decode(CaptureList.self, from: data).captures
            return list.isEmpty ? "No snapshots yet" : list.map(capture).joined(separator: "\n")
        case .destinations:
            let list = try WireJSON.decode(DestinationList.self, from: data).destinations
            return list.isEmpty ? "No destinations" : list.map { d in
                "\(d.name)  \(d.folder ?? "\(d.method ?? "") \(d.url ?? "")")  \(d.format)  \(d.on_failure)\(d.queued > 0 ? "  \(d.queued) queued" : "")"
            }.joined(separator: "\n")
        case .token: return try WireJSON.decode(TokenReport.self, from: data).token
        case .settings, .updateSettings, .saveDestination, .deleteDestination, .saveFormField, .deleteFormField: return String(decoding: data, as: UTF8.self)
        case .status:
            let s = try WireJSON.decode(StatusReport.self, from: data)
            var rows = [("Camera", [s.camera.name ?? "None", s.camera.format].compactMap { $0 }.joined(separator: ", ")), ("Access", s.camera.access)]
            if let t = s.triggers.timer_seconds { rows.append(("Timer", "every \(Int(t)) s")) }
            if let c = s.triggers.cron { rows.append(("Schedule", c)) }
            if let n = s.triggers.next { rows.append(("Next", local(n))) }
            if let k = s.triggers.shortcut { rows.append(("Shortcut", k)) }
            if let f = s.form, f.on {
                rows.append(("Form", f.open ? "open" : "on"))
                for field in f.fields {
                    let kind = field.options.map { "one of \($0.joined(separator: ", "))" } ?? field.type
                    rows.append(("  \(field.key)", kind + (field.required ? ", required" : "")))
                }
            }
            rows += [("Destinations", "\(s.destinations)"), ("Queued", "\(s.queued)")]
            if let l = s.last { rows.append(("Last", local(l.taken))) }
            if let p = s.problem { rows.append(("Problem", p)) }
            let width = max(14, (rows.map(\.0.count).max() ?? 0) + 2)
            return rows.map { $0.0.padding(toLength: width, withPad: " ", startingAt: 0) + $0.1 }.joined(separator: "\n")
        }
    }

    private static func local(_ d: Date) -> String { DateStamp.string(d, "yyyy-MM-dd HH:mm:ss", zone: .current) }

    private static func capture(_ r: CaptureReport) -> String {
        if r.state == "skipped" { return "\(local(r.taken))  skipped, a form was open\(r.skips.map { $0 > 1 ? ", \($0) times" : "" } ?? "")" }
        if r.state == "waiting for form" { return "\(local(r.taken))  \(r.width) x \(r.height)  waiting for form" }
        return (["\(local(r.taken))  \(r.width) x \(r.height)"] + r.sends.map { s in
            "  \(s.destination)  \(s.state)\(s.detail.map { ", \($0)" } ?? "")"
        }).joined(separator: "\n")
    }
}
