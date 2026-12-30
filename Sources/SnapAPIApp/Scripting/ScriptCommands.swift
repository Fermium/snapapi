import AppKit
import SnapCore
import FermiumCore

/// A command that may take a while. The caller waits, the app doesn't: Cocoa parks the event until `run` is done.
class SnapCommand: NSScriptCommand, @unchecked Sendable {
    override func performDefaultImplementation() -> Any? {
        // Cocoa has already refused bad objects and types.
        guard scriptErrorNumber == 0 else { return nil }
        nonisolated(unsafe) let me: NSScriptCommand = self
        SnapCommand.wait(for: self) { try await (me as! SnapCommand).run() }
        return nil
    }

    @MainActor func run() async throws -> Any? { nil }

    static func wait(for command: NSScriptCommand, _ work: @escaping @MainActor () async throws -> Any?) {
        nonisolated(unsafe) let command = command
        command.suspendExecution()
        Task { @MainActor in
            do {
                nonisolated(unsafe) let result = try await work()
                command.resumeExecution(withResult: result)
            } catch {
                let e = ScriptError(error)
                command.scriptErrorNumber = e.number
                command.scriptErrorString = e.message
                command.resumeExecution(withResult: nil)
            }
        }
    }

    /// The objects a parameter names: a name, an object, or a specifier for one. `test destination "Log"` gives a name,
    /// because AppleScript reads "test destination" as the command.
    @MainActor func destinations(_ value: Any?) throws -> [ScriptDestination] {
        if let name = value as? String {
            let hits = Script.model.settings.destinations.filter { $0.title.caseInsensitiveCompare(name) == .orderedSame }
            guard !hits.isEmpty else { throw ScriptError("There is no destination \(name)") }
            return hits.map { ScriptDestination($0.id) }
        }
        let found = (value as? NSScriptObjectSpecifier)?.objectsByEvaluatingSpecifier ?? value
        if let one = found as? ScriptDestination { return [one] }
        if let many = found as? [ScriptDestination], !many.isEmpty { return many }
        throw ScriptError("Give a destination")
    }
}

/// `set`. Cocoa finds the objects and checks the types, and the objects queue their changes here.
/// Then the changes run one by one, and the first that is refused ends it.
@objc(SnapSetCommand)
final class SnapSetCommand: NSSetCommand, @unchecked Sendable {
    private var changes: [@MainActor () async throws -> Void] = []

    static func queue(_ change: @escaping @MainActor () async throws -> Void) {
        (NSScriptCommand.current() as? SnapSetCommand)?.changes.append(change)
    }

    override func performDefaultImplementation() -> Any? {
        let result = super.performDefaultImplementation()
        guard scriptErrorNumber == 0, !changes.isEmpty else { return result }
        let changes = changes
        SnapCommand.wait(for: self) {
            for change in changes { try await change() }
            return nil
        }
        return nil
    }
}

@objc(SnapDeleteCommand)
final class SnapDeleteCommand: NSDeleteCommand, @unchecked Sendable {
    override func performDefaultImplementation() -> Any? {
        let specifier = keySpecifier
        // For something inside a destination, Cocoa has split off the destination as the receiver.
        let found = evaluatedReceivers.flatMap { specifier.objectsByEvaluating(withContainers: $0) } ?? specifier.objectsByEvaluatingSpecifier
        let objects = found as? [ScriptObject] ?? (found as? ScriptObject).map { [$0] } ?? []
        guard scriptErrorNumber == 0, specifier.evaluationErrorNumber == 0 else { return nil }
        let isList = found is [Any]
        SnapCommand.wait(for: self) {
            guard !objects.isEmpty || isList else { throw ScriptError.gone }
            for o in objects { try await o.delete() }
            return nil
        }
        return nil
    }
}

@objc(SnapMakeCommand)
final class SnapMakeCommand: NSCreateCommand, @unchecked Sendable {
    override func performDefaultImplementation() -> Any? {
        guard scriptErrorNumber == 0 else { return nil }
        let kind = createClassDescription.className ?? "", properties = resolvedKeyDictionary
        let owner = container()
        nonisolated(unsafe) let given = properties
        SnapCommand.wait(for: self) { try await Self.make(kind, given, in: owner)?.objectSpecifier }
        return nil
    }

    /// `make ... at end of headers of d` names it in the location, `tell d to make ...` in the event's subject.
    private func container() -> ScriptDestination? {
        if let place = arguments?["Location"] as? NSPositionalSpecifier { return place.insertionContainer as? ScriptDestination }
        if let place = evaluatedArguments?["Location"] as? NSPositionalSpecifier { return place.insertionContainer as? ScriptDestination }
        guard let subject = appleEvent?.attributeDescriptor(forKeyword: EventCode.code("subj")), subject.descriptorType != typeNull else { return nil }
        return NSScriptObjectSpecifier(descriptor: subject)?.objectsByEvaluatingSpecifier as? ScriptDestination
    }

    /// Everything is checked on a copy, so a refused object leaves nothing behind.
    @MainActor private static func make(_ kind: String, _ given: [String: Any], in owner: ScriptDestination?) async throws -> ScriptObject? {
        let m = Script.model!
        switch kind {
        case "mask":
            let area = try Given.area(given["area"], smallest: 0.01), mask = Mask(rect: area)
            m.editor.edit.masks.append(mask)
            return ScriptMask(mask.id)
        case "destination":
            var given = given
            let isFolder = try given.removeValue(forKey: "destinationKind").map { try Given.word($0, [("URL", false), ("folder", true)], "The destination kind") } ?? (given["folderPath"] != nil)
            var draft = DestinationDraft(isFolder ? Destination(kind: .folder, fileName: Destination.folderFileName) : Destination())
            for (key, value) in given { try ScriptDestination.apply(key, value, to: &draft) }
            try await m.save(draft)
            return ScriptDestination(draft.destination.id)
        case "header", "parameter":
            guard let owner else { throw ScriptError("Say which destination it belongs to") }
            let row = HeaderName(name: try Given.text(given["name"] ?? "")), isHeader = kind == "header"
            guard !row.name.isEmpty else { throw isHeader ? DestinationProblem.headerName : .parameterName }
            let value = try given["secretValue"].map(Given.text) ?? ""
            guard owner.destination?.kind == .url else { throw ScriptError("Only a URL destination has headers and parameters") }
            try await owner.edit { draft in
                if isHeader { draft.destination.headers.append(row) } else { draft.destination.parameters.append(row) }
                draft.values[row.id] = value
            }
            return isHeader ? ScriptHeader(row.id, of: owner) : ScriptParameter(row.id, of: owner)
        case "form field":
            var f = FormField(), given = given
            let position = given.removeValue(forKey: "position")
            for (key, value) in given { try ScriptFormField.apply(key, value, to: &f) }
            try ScriptFormField.check(f)
            let to = try position.map { try Given.whole($0, 1...(m.settings.form.fields.count + 1), "The position") - 1 }
            try m.save(f)
            if let to { m.settings.form.fields.insert(m.settings.form.fields.removeLast(), at: to) }
            return ScriptFormField(f.id)
        case "trigger": throw ScriptError("There are always three triggers, set enabled of one to true")
        default: throw ScriptError("Scripts can't make that")
        }
    }
}

// MARK: Our own commands

@objc(SnapTakeSnapshotCommand)
final class SnapTakeSnapshotCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        // From the event itself: Cocoa drops the keys of a record that aren't in the dictionary, and a form's keys never are.
        guard let event = appleEvent else { throw ScriptError("The event can't be read") }
        let input = try SnapshotEvent.input(event)
        let record = try await Script.model.commands.snapForEvent(input).get()
        return ["id": record.id.uuidString.lowercased(), "state": record.outcome.rawValue]
    }
}

@objc(SnapSaveSnapshotCommand)
final class SnapSaveSnapshotCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        let given = evaluatedArguments ?? [:]
        guard let target = given["file"] else { throw ScriptError("Say where to save it, like to POSIX file \"/path/picture.jpg\"") }
        let file = try Given.file(target)
        let byName = ImageFormat.allCases.first { $0.fileExtension == file.pathExtension.lowercased() || $0.rawValue == file.pathExtension.lowercased() }
        let format = try given["format"].map { try Given.word($0, Given.formats, "The image format") } ?? byName
        guard let format else { throw ScriptError("Say which format, or end the name in .jpg, .png, .avif or .webp") }
        let quality = try given["quality"].map { try Given.whole($0, 10...100, "The quality") } ?? 80
        // Checked before the camera turns on.
        guard !FileManager.default.fileExists(atPath: file.path) else { throw ScriptError("That file exists already") }
        try await Script.model.savePicture(to: file, Encoding(format: format, quality: Double(quality) / 100))
        return file.path
    }
}

@objc(SnapTestDestinationCommand)
final class SnapTestDestinationCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        let all = try destinations(directParameter ?? evaluatedReceivers)
        guard all.count == 1, let d = all[0].destination else { throw ScriptError("Give one destination") }
        return try await Script.model.test(d)
    }
}

@objc(SnapFillTemplateCommand)
final class SnapFillTemplateCommand: SnapCommand, @unchecked Sendable {
    private enum Use { case text, name, url, header }

    override func run() async throws -> Any? {
        let m = Script.model!, given = evaluatedArguments ?? [:]
        let use = try given["use"].map { try Given.word($0, [("text", Use.text), ("file name", .name), ("URL", .url), ("header", .header)], "Used as") } ?? .text
        let format = try given["format"].map { try Given.word($0, Given.formats, "The image format") } ?? .jpeg
        let template = try Template(try Given.text(directParameter), formKeys: m.settings.form.keys), facts = m.exampleFacts
        return switch use {
        case .text: template.plain(facts, format)
        case .name: template.path(facts, format).joined(separator: "/")
        case .url: template.url(facts, format)
        case .header: template.header(facts, format)
        }
    }
}

@objc(SnapRetryQueueCommand)
final class SnapRetryQueueCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        let m = Script.model!
        let ids = try evaluatedArguments?["destination"].map { try destinations($0).compactMap(\.destination?.id) } ?? m.settings.destinations.map(\.id)
        for id in ids { await m.deliverer.retryNow(id) }
        return nil
    }
}

@objc(SnapClearQueueCommand)
final class SnapClearQueueCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        let m = Script.model!
        if let only = evaluatedArguments?["destination"] {
            for d in try destinations(only) { if let id = d.destination?.id { await m.deliverer.clear(id) } }
        } else {
            await m.deliverer.clear()
        }
        await m.countQueue()
        return nil
    }
}

@objc(SnapClearHistoryCommand)
final class SnapClearHistoryCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        await Script.model.history.clear()
        return nil
    }
}

@objc(SnapRemoveLogoCommand)
final class SnapRemoveLogoCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        Script.model.removeLogo()
        return nil
    }
}

@objc(SnapRenewTokenCommand)
final class SnapRenewTokenCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        try await Script.model.api.renewToken()
        return nil
    }
}

@objc(SnapShowSettingsCommand)
final class SnapShowSettingsCommand: SnapCommand, @unchecked Sendable {
    override func run() async throws -> Any? {
        let pane = try evaluatedArguments?["pane"].map { try Given.word($0, Panes.titles.map { ($0, $0) }, "The pane") }
        Script.showSettings(pane)
        return nil
    }
}
