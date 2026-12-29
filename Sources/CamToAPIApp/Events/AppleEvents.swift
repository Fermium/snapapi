import AppKit
import CamCore
import FermiumCore

/// The codes both apps agreed on. They are in SPEC-v0.2.md too, and a change breaks BuBuCode.
enum EventCode {
    static let ourClass = code("CamA"), snap = code("Snap")
    static let values = code("Valu"), scannedText = code("ScnT")
    static let id = code("ID  "), state = code("Stat")
    static let userFields = code("usrf")
    static let errorNumber = code("errn"), errorText = code("errs")
    static let buBuClass = code("BuBu"), scan = code("Scan")
    static let timeout = code("TmOt"), text = code("ctxt")
    static let direct = code("----")

    static func code(_ text: String) -> AEKeyword { text.utf8.reduce(0) { $0 << 8 | AEKeyword($1) } }

    static func text(_ code: AEKeyword) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
    }

    /// AppleScript turns these words into codes when a script uses them as record keys, so {name:"x"} arrives as pnam.
    static let words = [code("pnam"): "name", id: "id", text: "text", state: "state", code("pcls"): "class", code("ldt "): "date",
                        code("vers"): "version", code("pcnt"): "contents", code("rslt"): "result", code("leng"): "length"]
}

/// `take snapshot` from other apps and scripts. Handled by hand and not by Cocoa Scripting, which drops record keys it doesn't know.
@MainActor
final class SnapshotEvents: NSObject {
    private let commands: Commands

    init(commands: Commands) { self.commands = commands }

    func install() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handle(_:reply:)),
                                                     forEventClass: AEEventClass(EventCode.ourClass), andEventID: AEEventID(EventCode.snap))
    }

    func remove() {
        NSAppleEventManager.shared().removeEventHandler(forEventClass: AEEventClass(EventCode.ourClass), andEventID: AEEventID(EventCode.snap))
    }

    @objc private func handle(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        let manager = NSAppleEventManager.shared()
        // The answer comes later, so the main thread is free while the camera works.
        guard let suspension = manager.suspendCurrentAppleEvent() else { return }
        Task {
            let answer = await Self.answer(event, commands)
            Self.write(answer, to: manager.replyAppleEvent(forSuspensionID: suspension))
            manager.resume(withSuspensionID: suspension)
        }
    }

    enum Answer: Equatable {
        case result(id: String, state: String)
        case error(Int, String)
    }

    struct BadValue: Error { let message: String }

    static func answer(_ event: NSAppleEventDescriptor, _ commands: Commands) async -> Answer {
        let input: SnapInput
        do { input = try self.input(event) } catch { return .error(1000, (error as? BadValue)?.message ?? "The values can't be read") }
        switch await commands.snapForEvent(input) {
        case .success(let record): return .result(id: record.id.uuidString.lowercased(), state: record.outcome.rawValue)
        case .failure(let error): return .error(1000, error.message)
        }
    }

    static func write(_ answer: Answer, to reply: NSAppleEventDescriptor) {
        // The caller may not want an answer.
        guard reply.descriptorType != typeNull else { return }
        switch answer {
        case .result(let id, let state):
            let record = NSAppleEventDescriptor.record()
            record.setDescriptor(NSAppleEventDescriptor(string: id), forKeyword: EventCode.id)
            record.setDescriptor(NSAppleEventDescriptor(string: state), forKeyword: EventCode.state)
            reply.setParam(record, forKeyword: EventCode.direct)
        case .error(let number, let text):
            reply.setParam(NSAppleEventDescriptor(int32: Int32(number)), forKeyword: EventCode.errorNumber)
            reply.setParam(NSAppleEventDescriptor(string: text), forKeyword: EventCode.errorText)
        }
    }

    static func input(_ event: NSAppleEventDescriptor) throws -> SnapInput {
        SnapInput(values: try event.paramDescriptor(forKeyword: EventCode.values).map(values),
                  scannedText: event.paramDescriptor(forKeyword: EventCode.scannedText)?.stringValue)
    }

    static func values(_ record: NSAppleEventDescriptor) throws -> [String: String] {
        // AppleScript's {} is an empty list.
        if record.descriptorType == typeAEList, record.numberOfItems == 0 { return [:] }
        guard let record = record.descriptorType == typeAERecord ? record : record.coerce(toDescriptorType: typeAERecord) else {
            throw BadValue(message: "The values must be a record")
        }
        var out: [String: String] = [:]
        for i in stride(from: 1, through: record.numberOfItems, by: 1) {
            let key = record.keywordForDescriptor(at: i)
            guard let item = record.atIndex(i) else { continue }
            if key == EventCode.userFields {
                // Keys and values in turn.
                for j in stride(from: 1, to: item.numberOfItems, by: 2) {
                    guard let name = item.atIndex(j)?.stringValue, let value = item.atIndex(j + 1) else { continue }
                    out[name] = try text(value, name)
                }
            } else if let name = EventCode.words[key] {
                out[name] = try text(item, name)
            } else {
                throw BadValue(message: "Put the field name \(EventCode.text(key)) between bars, like |name|")
            }
        }
        return out
    }

    private static func text(_ value: NSAppleEventDescriptor, _ name: String) throws -> String {
        switch value.descriptorType {
        case typeTrue: return "true"
        case typeFalse: return "false"
        case typeBoolean: return value.booleanValue ? "true" : "false"
        default:
            guard let text = value.stringValue else { throw BadValue(message: "The value of \(name) isn't text, a number or a Boolean") }
            return text
        }
    }
}
