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
      --version     Print the version
      --help        Print this help

    Exit codes
      0  Done, sent or queued
      1  The capture or a send failed
      2  Wrong usage
      3  Cam to API isn't running
    """

    public static func run(_ arguments: [String], call: (ControlRequest) throws -> ControlReply) -> Output {
        var names: [String] = [], json = false, wait = true
        for a in arguments {
            switch a {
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
        guard names.count == 1, let command = CommandName(rawValue: first) else { return usage("Unknown command \(names.joined(separator: " "))") }
        guard wait || command == .snap else { return usage("--no-wait works with snap only") }
        do {
            let reply = try call(ControlRequest(command: command, wait: command == .snap ? wait : nil))
            if let error = reply.error { return Output(err: error.message, code: 1) }
            let text = reply.result ?? "{}"
            let data = Data(text.utf8)
            var code: Int32 = 0
            if command == .snap, let r = try? WireJSON.decode(CaptureReport.self, from: data),
               r.sends.contains(where: { $0.state == "failed" || $0.state == "dropped" }) { code = 1 }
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
                "\(d.name)  \(d.method) \(d.url)  \(d.format)  \(d.on_failure)\(d.queued > 0 ? "  \(d.queued) queued" : "")"
            }.joined(separator: "\n")
        case .token: return try WireJSON.decode(TokenReport.self, from: data).token
        case .status:
            let s = try WireJSON.decode(StatusReport.self, from: data)
            var rows = [("Camera", [s.camera.name ?? "None", s.camera.format].compactMap { $0 }.joined(separator: ", ")), ("Access", s.camera.access)]
            if let t = s.triggers.timer_seconds { rows.append(("Timer", "every \(Int(t)) s")) }
            if let c = s.triggers.cron { rows.append(("Schedule", c)) }
            if let n = s.triggers.next { rows.append(("Next", local(n))) }
            if let k = s.triggers.shortcut { rows.append(("Shortcut", k)) }
            rows += [("Destinations", "\(s.destinations)"), ("Queued", "\(s.queued)")]
            if let l = s.last { rows.append(("Last", local(l.taken))) }
            if let p = s.problem { rows.append(("Problem", p)) }
            return rows.map { $0.0.padding(toLength: 14, withPad: " ", startingAt: 0) + $0.1 }.joined(separator: "\n")
        }
    }

    private static func local(_ d: Date) -> String { DateStamp.string(d, "yyyy-MM-dd HH:mm:ss", zone: .current) }

    private static func capture(_ r: CaptureReport) -> String {
        (["\(local(r.taken))  \(r.width) x \(r.height)"] + r.sends.map { s in
            "  \(s.destination)  \(s.state)\(s.detail.map { ", \($0)" } ?? "")"
        }).joined(separator: "\n")
    }
}
