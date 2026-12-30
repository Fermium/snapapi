import AppKit
import SnapCore
import Testing
@testable import SnapAPIApp

/// Answers a scan when told to.
final class FakeScanner: BarcodeScanning, @unchecked Sendable {
    var result: Result<String, Error> = .success("4006381333931")
    func scan() async throws -> String { try result.get() }
}

@MainActor
@Suite(.serialized) struct FormWindowTests {
    private final class Box { var answers: [[String: String]?] = [] }
    private let box = Box()
    private let scanner = FakeScanner()

    private func open(_ fields: [FormField], _ values: [String: String] = [:]) -> FormController {
        let form = FormSettings(on: true, fields: fields), box = box
        let start = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.start) }).merging(values) { $1 }
        // The window is made but never put on screen.
        return FormController(FormRequest(capture: UUID(), picture: SyntheticFrameSource.quadrants(width: 320, height: 180)!, form: form, values: start), scanner: scanner) { box.answers.append($0) }
    }

    private static let codes: [Character: UInt16] = ["\r": 36, "\t": 48, "\u{1b}": 53, " ": 49]

    /// A reader: every key straight after the other, through the window like real ones.
    private func type(_ text: String, into form: FormController, shift: Bool = false) {
        for c in text { key(String(c), Self.codes[c] ?? 0, into: form, shift: shift) }
    }

    private func key(_ text: String, _ code: UInt16, into form: FormController, shift: Bool = false, command: Bool = false) {
        let flags: NSEvent.ModifierFlags = command ? .command : shift ? .shift : []
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: form.window.windowNumber,
                                         context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            if command, kind == .keyDown { _ = form.window.performKeyEquivalent(with: event) } else { form.window.sendEvent(event) }
        }
    }

    private func text(_ key: String, required: Bool = false, scan: Bool = false) -> FormField { FormField(label: key, key: key, required: required, fromBuBuCode: scan) }

    @Test(arguments: ["\r", "\t"]) func aFastReaderFillsEveryFieldWithoutLosingAKey(_ ending: String) {
        let form = open((1...6).map { text("f\($0)") })
        let barcodes = (1...6).map { "A-\($0)_\(String(repeating: "0123456789", count: 6))--\"x\" \($0)" }
        for b in barcodes { type(b + ending, into: form) }
        if ending == "\r" {
            // Return on the last field saves.
            #expect(box.answers.count == 1)
        } else {
            // Tab on the last field goes to Save, and Return there saves.
            #expect(box.answers.isEmpty)
            usleep(60_000)
            type("\r", into: form)
        }
        #expect(box.answers == [Dictionary(uniqueKeysWithValues: barcodes.enumerated().map { ("f\($0 + 1)", $1) })])
    }

    @Test func returnAndLineFeedCountOnce() {
        let form = open([text("a"), text("b"), text("c")])
        for (i, b) in ["1", "2", "3"].enumerated() {
            type(b + "\r", into: form)
            if i < 2 { key("\n", 38, into: form) }
        }
        #expect(box.answers == [["a": "1", "b": "2", "c": "3"]])
    }

    @Test func aSpaceInABarcodeCannotSend() {
        let form = open([text("a")])
        type("1\t", into: form)
        type("AB CD", into: form)
        #expect(box.answers.isEmpty)
        #expect(form.values == ["a": "1"])
    }

    @Test func anEmptyRequiredFieldGetsTheFocus() {
        let form = open([text("a", required: true), text("b")])
        type("\r", into: form)
        type("x\r", into: form)
        #expect(box.answers.isEmpty)
        #expect(form.rows[0].noteText == "Fill this in")
        type("now\r", into: form)
        #expect(form.rows[0].noteText == nil)
        usleep(60_000)
        type("\r", into: form)
        #expect(box.answers == [["a": "now", "b": "x"]])
    }

    @Test func everythingWorksFromTheKeyboard() {
        let form = open([text("a"), FormField(label: "ok", key: "ok", type: .toggle), FormField(label: "g", key: "g", type: .choice, required: true, options: ["A", "B", "C"])])
        type("1\r", into: form)
        type(" ", into: form)
        #expect(form.values["ok"] == "true")
        usleep(60_000)
        type("\r", into: form)
        #expect(form.window.firstResponder === form.rows[2].target)
        key("\u{F701}", 125, into: form)
        key("\u{F701}", 125, into: form)
        #expect(form.values["g"] == "B")
        key("\u{F700}", 126, into: form)
        key("\u{F700}", 126, into: form)
        #expect(form.values["g"] == "C")
        type("\t", into: form, shift: true)
        #expect(form.window.firstResponder === form.rows[1].target)
        usleep(60_000)
        type("\r", into: form)
        usleep(60_000)
        type("\r", into: form)
        #expect(box.answers == [["a": "1", "ok": "true", "g": "C"]])
    }

    @Test func escapeDiscardsFromAnyField() {
        for start in 0..<3 {
            let form = open([text("a"), FormField(label: "ok", key: "ok", type: .toggle), FormField(label: "g", key: "g", type: .choice, options: ["A", "B"])])
            for _ in 0..<start { type("\t", into: form) }
            type("\u{1b}", into: form)
            #expect(box.answers.count == start + 1 && box.answers.last! == nil)
        }
    }

    @Test func startsInTheFirstTextFieldWithTheGivenValues() {
        let form = open([FormField(label: "ok", key: "ok", type: .toggle, defaultValue: "true"), text("a"), text("b")], ["a": "given"])
        #expect((form.window.firstResponder as? NSTextView)?.delegate === form.rows[1].text)
        #expect(form.values == ["ok": "true", "a": "given", "b": ""])
        // The value is selected, so a scan replaces it.
        type("new\r", into: form)
        #expect(form.values["a"] == "new")
    }

    @Test func theScanButtonFillsAndMovesOn() async {
        let form = open([text("a", scan: true), text("b")])
        key("b", 11, into: form, command: true)
        #expect(form.rows[0].noteText == "Scanning with BuBuCode")
        await form.scanning?.value
        #expect(form.values["a"] == "4006381333931")
        #expect((form.window.firstResponder as? NSTextView)?.delegate === form.rows[1].text)
        #expect(!form.rows[1].canScan)
        #expect(box.answers.isEmpty)
        #expect(!form.window.isVisible)
    }

    @Test(arguments: [(ScanError.notInstalled, "BuBuCode isn't installed"), (.notAllowed, "Allow BuBuCode in System Settings, Privacy & Security, Automation"), (.cancelled, "Scan cancelled"),
                      (.timedOut, "No barcode found in time"), (.refused("Allow the camera for BuBuCode"), "Allow the camera for BuBuCode")])
    func aFailedScanSaysWhyAndTheFormGoesOn(_ error: ScanError, _ message: String) async {
        scanner.result = .failure(error)
        let form = open([text("a", scan: true)])
        form.scan(0)
        await form.scanning?.value
        #expect(form.rows[0].noteText == message)
        type("typed\r", into: form)
        #expect(box.answers == [["a": "typed"]])
    }

    @Test func aScanThatEndsAfterTheFormClosedIsIgnored() async {
        let form = open([text("a", scan: true)])
        form.scan(0)
        let scan = form.scanning
        form.cancel()
        await scan?.value
        #expect(box.answers == [nil])
    }
}
