import AppKit
import SnapCore
import Carbon.HIToolbox
import FermiumCore

struct ScriptError: Error {
    var number = 1000
    let message: String

    init(_ message: String, number: Int = 1000) {
        self.message = message
        self.number = number
    }

    /// The object went away between finding it and using it.
    static let gone = ScriptError("That object doesn't exist any more", number: Int(errAENoSuchObject))

    init(_ error: Error) {
        self = switch error {
        case let e as ScriptError: e
        case let e as DestinationProblem: ScriptError(e.message)
        case let e as FormProblem: ScriptError(e.rawValue)
        case let e as CaptureError: ScriptError(e.message)
        case let e as InputError: ScriptError(e.message)
        case let e as CommandError: ScriptError(e.message)
        case let e as Cron.ParseError: ScriptError(e.message)
        case let e as Template.Problem: ScriptError(e.message)
        case is KeychainError: ScriptError("Can't use the Keychain")
        default: ScriptError("Something went wrong, see the log")
        }
    }
}

/// What the scripting classes work on. Cocoa makes and calls them, so there is nowhere to hand this in.
@MainActor
enum Script {
    static var model: AppModel!
    static var showSettings: (String?) -> Void = { _ in }

    /// Any Sendable-unaware value on its way to Cocoa, which calls everything here on the main thread.
    static nonisolated func onMain<T>(_ work: @MainActor () throws -> T) rethrows -> T {
        nonisolated(unsafe) var out: T?
        try MainActor.assumeIsolated { out = try work() }
        return out!
    }
}

/// An object scripts can hold. It keeps only an id and looks the rest up each time, so it is never out of date.
/// Cocoa reads properties through value(forKey:) and changes them through setValue(_:forKey:).
class ScriptObject: NSObject, @unchecked Sendable {
    @objc let uniqueID: String
    let element: String
    let parent: ScriptObject?

    init(_ id: String, in element: String, of parent: ScriptObject? = nil) {
        uniqueID = id
        self.element = element
        self.parent = parent
    }

    override var objectSpecifier: NSScriptObjectSpecifier? {
        let container: Any? = parent ?? Script.onMain { NSApp }
        guard let description = NSScriptClassDescription(for: type(of: container!) as! AnyClass) else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: description, containerSpecifier: parent?.objectSpecifier, key: element, uniqueID: uniqueID)
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? ScriptObject else { return false }
        return o.element == element && o.uniqueID == uniqueID && o.parent == parent
    }
    override var hash: Int { uniqueID.hashValue }

    override func value(forKey key: String) -> Any? {
        guard key != "uniqueID", let known = NSScriptClassDescription(for: type(of: self)),
              known.hasReadableProperty(forKey: key) || known.toManyRelationshipKeys.contains(key) else { return super.value(forKey: key) }
        if key == "scriptClass" { return NSNumber(value: known.appleEventCode) }
        return Script.onMain { read(key) }
    }

    /// The change is checked and made by the command once Cocoa is done with it, because some take a while.
    override func setValue(_ value: Any?, forKey key: String) {
        nonisolated(unsafe) let value = value
        SnapSetCommand.queue { try await self.write(key, value) }
    }

    @MainActor func read(_ key: String) -> Any? { nil }
    @MainActor func write(_ key: String, _ value: Any?) async throws { throw ScriptError("That property can't be changed") }
    @MainActor func delete() async throws { throw ScriptError("That object can't be deleted") }
}

// MARK: Values from scripts

enum Given {
    static func text(_ v: Any?) throws -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        throw ScriptError("Give a text")
    }
    static func bool(_ v: Any?) throws -> Bool {
        guard let n = v as? NSNumber else { throw ScriptError("Give true or false") }
        return n.boolValue
    }
    static func number(_ v: Any?, _ range: ClosedRange<Double>, _ what: String) throws -> Double {
        guard let n = (v as? NSNumber)?.doubleValue, range.contains(n) else { throw ScriptError("\(what) must be from \(plain(range.lowerBound)) to \(plain(range.upperBound))") }
        return n
    }
    static func whole(_ v: Any?, _ range: ClosedRange<Int>, _ what: String) throws -> Int {
        Int(try number(v, Double(range.lowerBound)...Double(range.upperBound), what).rounded())
    }
    /// Degrees to quarter turns.
    static func turns(_ v: Any?) throws -> Int {
        let degrees = try number(v, 0...270, "The rotation")
        guard degrees.truncatingRemainder(dividingBy: 90) == 0 else { throw ScriptError("The rotation must be 0, 90, 180 or 270") }
        return Int(degrees) / 90
    }
    private static func plain(_ n: Double) -> String { n == n.rounded() ? String(Int(n)) : String(n) }

    static func texts(_ v: Any?) throws -> [String] {
        guard let list = v as? [Any] else { return [try text(v)] }
        return try list.map(text)
    }
    static func fractions(_ v: Any?, _ names: [String]) throws -> [Double] {
        let list = (v as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        guard list.count == names.count, list.allSatisfy({ (0...1).contains($0) }) else {
            throw ScriptError("Give a list of \(names.count) numbers from 0 to 1: \(names.joined(separator: ", "))")
        }
        return list
    }
    static func area(_ v: Any?, smallest: Double) throws -> UnitRect {
        let n = try fractions(v, ["left", "top", "width", "height"])
        let r = UnitRect(x: n[0], y: n[1], width: n[2], height: n[3])
        guard r.maxX <= 1.000001, r.maxY <= 1.000001 else { throw ScriptError("The area goes outside the picture") }
        guard r.width >= smallest, r.height >= smallest else { throw ScriptError("The area must be at least \(smallest) wide and high") }
        return r.clamped
    }
    /// One of a few words, in any case.
    static func word<T>(_ v: Any?, _ choices: [(String, T)], _ what: String) throws -> T {
        let s = try text(v)
        guard let hit = choices.first(where: { $0.0.caseInsensitiveCompare(s) == .orderedSame }) else {
            throw ScriptError("\(what) must be \(choices.map(\.0).formatted(.list(type: .or).locale(Locale(identifier: "en_GB"))))")
        }
        return hit.1
    }
    static func file(_ v: Any?) throws -> URL {
        if let u = v as? URL { return u }
        guard let s = v as? String, s.hasPrefix("/") || s.hasPrefix("~") else { throw ScriptError("Give a file, or its full path") }
        return URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
    }

    static let formats = ImageFormat.allCases.map { ($0.title, $0) }
}

func list(_ r: UnitRect) -> [Double] { [r.x, r.y, r.width, r.height] }

// MARK: The app

@objc(SnapApplication)
final class SnapApplication: NSApplication {
    private nonisolated static let elements: Set<String> = ["scriptCameras", "scriptMasks", "scriptTriggers", "scriptDestinations", "scriptFormFields", "scriptQueueItems", "scriptSnapshots"]
    private nonisolated static let properties: Set<String> = ["scriptName", "scriptVersion", "currentCamera", "automaticCamera", "currentFormat", "automaticFormat", "cameraAccess", "cameraOn", "rotation", "cropArea",
                                                  "logoSet", "logoFile", "logoPosition", "formEnabled", "formOpen", "showSnapshots", "startAtLogin", "httpEnabled", "mcpEnabled", "apiPort", "apiStatus",
                                                  "apiAddress", "apiTokenSet", "lastProblem"]

    override func value(forKey key: String) -> Any? {
        Self.elements.contains(key) || Self.properties.contains(key) ? Script.onMain { read(key) } : super.value(forKey: key)
    }

    override func setValue(_ value: Any?, forKey key: String) {
        guard Self.properties.contains(key) else { return super.setValue(value, forKey: key) }
        nonisolated(unsafe) let value = value
        SnapSetCommand.queue { try await self.write(key, value) }
    }

    private func read(_ key: String) -> Any? {
        let m = Script.model!, s = m.settings
        switch key {
        case "scriptName": return SnapApp.name
        case "scriptVersion": return SnapApp.version
        case "scriptCameras":
            m.refreshCameras()
            return m.cameras.map { ScriptCamera($0.id) }
        case "currentCamera":
            m.refreshCameras()
            return m.camera.map { ScriptCamera($0.id) }
        case "automaticCamera": return s.cameraID == nil
        case "currentFormat":
            m.refreshCameras()
            guard let camera = m.camera, let f = s.format ?? camera.formats.first(where: { $0.kind == .video }) else { return nil }
            return ScriptFormat(f, of: ScriptCamera(camera.id))
        case "automaticFormat": return s.format == nil
        case "cameraAccess":
            m.refreshCameras()
            return switch m.access { case .granted: "allowed"; case .denied: "denied"; case .notAsked: "not asked" }
        case "cameraOn": return m.isCameraOn
        case "rotation": return s.edit.turns * 90
        case "cropArea": return list(s.edit.crop)
        case "logoSet": return m.logo != nil
        case "logoFile": return m.logo == nil ? nil : m.logoFile
        case "logoPosition": return s.edit.logo.map { [$0.x, $0.y, $0.width] }
        case "formEnabled": return s.form.on
        case "formOpen": return m.isFormOpen
        case "showSnapshots": return s.showsSnapshots
        case "startAtLogin":
            m.loginItem.refresh()
            return m.loginItem.isOn
        case "httpEnabled": return s.httpOn
        case "mcpEnabled": return s.mcpOn
        case "apiPort": return s.port
        case "apiStatus":
            return switch m.api.status { case .off: "off"; case .starting: "starting"; case .running: "running"; case .failed(let why): why }
        case "apiAddress": return "http://127.0.0.1:\(s.port)"
        case "apiTokenSet": return m.api.token != nil
        case "lastProblem": return m.problem
        case "scriptMasks": return s.edit.masks.map { ScriptMask($0.id) }
        case "scriptTriggers": return ScriptTrigger.names.map { ScriptTrigger($0) }
        case "scriptDestinations": return s.destinations.map { ScriptDestination($0.id) }
        case "scriptFormFields": return s.form.fields.map { ScriptFormField($0.id) }
        case "scriptQueueItems": return m.queueItems.map { ScriptQueueItem($0.id) }
        case "scriptSnapshots": return m.records.map { ScriptSnapshot($0.id) }
        default: return nil
        }
    }

    private func write(_ key: String, _ value: Any?) async throws {
        let m = Script.model!
        switch key {
        case "currentCamera":
            guard let c = value as? ScriptCamera, m.cameras.contains(where: { $0.id == c.uniqueID }) else { throw ScriptError("Give one of the cameras") }
            m.choose(camera: c.uniqueID)
        case "automaticCamera":
            if try Given.bool(value) { m.choose(camera: nil) } else if m.settings.cameraID == nil {
                guard let c = m.camera else { throw ScriptError("No camera found") }
                m.choose(camera: c.id)
            }
        case "currentFormat":
            guard let f = value as? ScriptFormat else { throw ScriptError("Give a picture format of the current camera") }
            guard f.parent?.uniqueID == m.camera?.id else { throw ScriptError("That picture format belongs to another camera, set the current camera first") }
            m.settings.format = f.format
        case "automaticFormat":
            if try Given.bool(value) { m.settings.format = nil } else if m.settings.format == nil {
                guard let f = m.camera?.formats.first(where: { $0.kind == .video }) else { throw ScriptError("No camera found") }
                m.settings.format = f
            }
        case "rotation": m.turn(to: try Given.turns(value))
        case "cropArea":
            m.editor.edit.crop = try Given.area(value, smallest: 0.05)
            m.editor.fitLogo()
        case "logoFile":
            guard let data = try? Data(contentsOf: Given.file(value)) else { throw ScriptError("The logo file can't be read") }
            do { try m.setLogo(data) } catch { throw ScriptError("That file isn't a PNG") }
        case "logoPosition":
            guard m.logo != nil else { throw ScriptError("Set a logo file first") }
            let n = try Given.fractions(value, ["left", "top", "width"])
            guard n[2] >= 0.01 else { throw ScriptError("The logo must be at least 0.01 wide") }
            m.editor.edit.logo = LogoPlacement(x: n[0], y: n[1], width: n[2])
            m.editor.fitLogo()
        case "formEnabled": m.settings.form.on = try Given.bool(value)
        case "showSnapshots": m.settings.showsSnapshots = try Given.bool(value)
        case "startAtLogin":
            m.loginItem.set(try Given.bool(value))
            if m.loginItem.lastError != nil { throw ScriptError("macOS refused to add the login item") }
        case "httpEnabled", "mcpEnabled", "apiPort":
            switch key {
            case "httpEnabled": m.settings.httpOn = try Given.bool(value)
            case "mcpEnabled": m.settings.mcpOn = try Given.bool(value)
            default: m.settings.port = try Given.whole(value, AppSettings.ports, "The port")
            }
            await m.api.settle()
            if case .failed(let why) = m.api.status { throw ScriptError(why) }
        default: throw ScriptError("That property can't be changed")
        }
    }
}

// MARK: Elements

@objc(SnapScriptCamera)
final class ScriptCamera: ScriptObject, @unchecked Sendable {
    init(_ id: String) { super.init(id, in: "scriptCameras") }
    override func read(_ key: String) -> Any? {
        guard let c = Script.model.cameras.first(where: { $0.id == uniqueID }) else { return nil }
        return switch key {
        case "name": c.name
        case "scriptFormats": c.formats.map { ScriptFormat($0, of: self) }
        default: nil
        }
    }
}

@objc(SnapScriptFormat)
final class ScriptFormat: ScriptObject, @unchecked Sendable {
    let format: CaptureFormat
    init(_ f: CaptureFormat, of camera: ScriptCamera) {
        format = f
        super.init(f.id, in: "scriptFormats", of: camera)
    }
    override func read(_ key: String) -> Any? {
        switch key {
        case "name": "\(format.width) x \(format.height) \(format.kind.rawValue)"
        case "formatKind": format.kind.rawValue
        case "pixelWidth": format.width
        case "pixelHeight": format.height
        default: nil
        }
    }
}

@objc(SnapScriptMask)
final class ScriptMask: ScriptObject, @unchecked Sendable {
    init(_ id: UUID) { super.init(id.uuidString, in: "scriptMasks") }
    @MainActor private var index: Int? { Script.model.editor.edit.masks.firstIndex { $0.id.uuidString == uniqueID } }
    override func read(_ key: String) -> Any? { key == "area" ? index.map { list(Script.model.editor.edit.masks[$0].rect) } : nil }
    override func write(_ key: String, _ value: Any?) async throws {
        guard key == "area" else { return try await super.write(key, value) }
        let area = try Given.area(value, smallest: 0.01)
        guard let i = index else { throw ScriptError.gone }
        Script.model.editor.edit.masks[i].rect = area
    }
    override func delete() async throws {
        guard let i = index else { throw ScriptError.gone }
        let id = Script.model.editor.edit.masks.remove(at: i).id
        if Script.model.editor.selectedMask == id { Script.model.editor.selectedMask = nil }
    }
}

@objc(SnapScriptTrigger)
final class ScriptTrigger: ScriptObject, @unchecked Sendable {
    static let names = ["timer", "schedule", "shortcut"]
    init(_ name: String) { super.init(name, in: "scriptTriggers") }

    override func read(_ key: String) -> Any? {
        let m = Script.model!, s = m.settings
        switch (key, uniqueID) {
        case ("name", _): return uniqueID
        case ("enabled", "timer"): return s.timerOn
        case ("enabled", "schedule"): return s.cronOn
        case ("enabled", "shortcut"): return s.shortcut != nil
        case ("interval", "timer"): return s.timerSeconds
        case ("cronExpression", "schedule"): return s.cron
        case ("keyCombination", "shortcut"): return s.shortcut.map(KeyNames.text)
        case ("nextRun", "schedule"): return m.nextRun
        default: return nil
        }
    }

    override func write(_ key: String, _ value: Any?) async throws {
        let m = Script.model!
        switch (key, uniqueID) {
        case ("enabled", "timer"): m.settings.timerOn = try Given.bool(value)
        case ("enabled", "schedule"):
            let on = try Given.bool(value)
            if on { _ = try Cron(m.settings.cron) }
            m.settings.cronOn = on
        case ("enabled", "shortcut"):
            if try Given.bool(value) {
                guard m.settings.shortcut != nil else { throw ScriptError("Set its key combination, which turns it on") }
            } else {
                m.settings.shortcut = nil
            }
        case ("interval", "timer"): m.settings.timerSeconds = try Given.number(value, AppSettings.timerRange, "The interval")
        case ("cronExpression", "schedule"):
            let text = try Given.text(value)
            _ = try Cron(text)
            m.settings.cron = text
        case ("keyCombination", "shortcut"):
            let old = m.settings.shortcut
            m.settings.shortcut = try KeyNames.shortcut(try Given.text(value))
            if m.shortcutTaken {
                m.settings.shortcut = old
                throw ScriptError("Another app uses this shortcut")
            }
        default: throw ScriptError("The \(uniqueID) trigger doesn't have that property")
        }
    }
}

/// Key combinations as text, like control-option-S.
enum KeyNames {
    private static let modifiers: [(String, [String], Int)] = [("control", ["ctrl", "⌃"], controlKey), ("option", ["alt", "opt", "⌥"], optionKey),
                                                                ("shift", ["⇧"], shiftKey), ("command", ["cmd", "⌘"], cmdKey)]

    static func text(_ s: Shortcut) -> String {
        (modifiers.filter { s.modifiers & UInt32($0.2) != 0 }.map(\.0) + [s.keys(keyName: Shortcut.layoutName).last ?? "?"]).joined(separator: "-")
    }

    static func shortcut(_ text: String) throws -> Shortcut {
        var flags: UInt32 = 0, rest = Substring(text.trimmingCharacters(in: .whitespaces))
        search: while true {
            for (name, others, flag) in modifiers {
                for word in [name] + others where rest.lowercased().hasPrefix(word) {
                    var after = rest.dropFirst(word.count)
                    let joined = after.first.map { "-+ ".contains($0) } ?? false
                    guard joined || word.count == 1, !after.isEmpty else { continue }
                    if joined { after = after.dropFirst() }
                    guard !after.isEmpty else { continue }
                    flags |= UInt32(flag)
                    rest = after
                    continue search
                }
            }
            break
        }
        let key = rest.trimmingCharacters(in: .whitespaces)
        for code in UInt32(0)..<128 {
            let s = Shortcut(keyCode: code, modifiers: flags)
            if s.keys(keyName: Shortcut.layoutName).last?.caseInsensitiveCompare(key) == .orderedSame, key != "?" {
                guard s.isAllowed else { throw ScriptError("Add control, option or command to the key") }
                return s
            }
        }
        throw ScriptError("Give a key combination like control-option-S")
    }
}

@objc(SnapScriptDestination)
final class ScriptDestination: ScriptObject, @unchecked Sendable {
    init(_ id: UUID) { super.init(id.uuidString, in: "scriptDestinations") }

    /// `test destination` with an object. With a name, the command itself does the same.
    @objc func testFromScript(_ command: NSScriptCommand) -> Any? {
        let me = self
        SnapCommand.wait(for: command) {
            guard let d = me.destination else { throw ScriptError.gone }
            return try await Script.model.test(d)
        }
        return nil
    }

    @MainActor var destination: Destination? { Script.model.settings.destinations.first { $0.id.uuidString == uniqueID } }

    override func read(_ key: String) -> Any? {
        guard let d = destination else { return nil }
        let web = d.kind == .url
        switch key {
        case "name": return d.title
        case "destinationKind": return web ? "URL" : "folder"
        case "address": return d.url
        case "querySet": return d.hasQuery
        case "folderPath": return d.folder
        case "fileNameTemplate": return d.fileName
        case "requestMethod": return d.method.rawValue
        case "bodyKind": return d.body == .raw ? "image only" : "form file"
        case "fileField": return d.fieldName
        case "imageFormat": return d.encoding.format.title
        case "imageQuality": return Int((d.encoding.quality * 100).rounded())
        case "timeLimit": return d.timeout
        case "failureAction": return d.onFailure.rawValue
        case "maximumRetryTime": return d.maxRetryTime
        case "queuedCount": return Script.model.queueItems.count { $0.destination == d.id }
        case "scriptHeaders": return d.headers.map { ScriptHeader($0.id, of: self) }
        case "scriptParameters": return d.parameters.map { ScriptParameter($0.id, of: self) }
        default: return nil
        }
    }

    /// Changes one property of a draft. The same code serves `set` and `make`.
    static func apply(_ key: String, _ value: Any?, to draft: inout DestinationDraft) throws {
        let web = draft.destination.kind == .url
        func need(_ kind: Bool) throws { if !kind { throw ScriptError(web ? "Only a folder destination has that property" : "Only a URL destination has that property") } }
        switch key {
        case "name": draft.destination.name = try Given.text(value)
        case "address":
            try need(web)
            draft.url = try Given.text(value)
        case "folderPath":
            try need(!web)
            let url = try Given.file(value)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { throw ScriptError("That folder doesn't exist") }
            draft.destination.folder = url.path
        case "fileNameTemplate": draft.destination.fileName = try Given.text(value)
        case "requestMethod":
            try need(web)
            draft.destination.method = try Given.word(value, HTTPMethod.allCases.map { ($0.rawValue, $0) }, "The request method")
        case "bodyKind":
            try need(web)
            draft.destination.body = try Given.word(value, [("form file", BodyKind.multipart), ("image only", .raw)], "The body kind")
        case "fileField":
            try need(web)
            draft.destination.fieldName = try Given.text(value)
        case "imageFormat": draft.destination.encoding.format = try Given.word(value, Given.formats, "The image format")
        case "imageQuality": draft.destination.encoding.quality = Double(try Given.whole(value, 10...100, "The image quality")) / 100
        case "timeLimit":
            try need(web)
            draft.destination.timeout = try Given.number(value, 1...600, "The time limit")
        case "failureAction": draft.destination.onFailure = try Given.word(value, FailurePolicy.allCases.map { ($0.rawValue, $0) }, "The failure action")
        case "maximumRetryTime": draft.destination.maxRetryTime = try Given.number(value, 1...2_592_000, "The maximum retry time")
        case "destinationKind": throw ScriptError("The kind of a destination can't be changed, make a new one")
        default: throw ScriptError("That property can't be changed")
        }
    }

    /// Loads the secrets, changes a copy, checks all of it, and only then saves.
    @MainActor func edit(_ change: (inout DestinationDraft) throws -> Void) async throws {
        guard let d = destination else { throw ScriptError.gone }
        let m = Script.model!
        var draft = DestinationDraft(d, secrets: try await m.vault.secrets(for: d))
        try change(&draft)
        if d.kind == .url { draft.dropValuesIfServerChanged(from: d) }
        guard destination != nil else { throw ScriptError.gone }
        try await m.save(draft)
    }

    override func write(_ key: String, _ value: Any?) async throws { try await edit { try Self.apply(key, value, to: &$0) } }

    override func delete() async throws {
        guard let d = destination else { throw ScriptError.gone }
        await Script.model.deleteNow(d)
    }
}

/// A header or a parameter: a name, and a value that goes in but never comes out.
class ScriptPair: ScriptObject, @unchecked Sendable {
    class var list: WritableKeyPath<Destination, [HeaderName]> { \.headers }

    @MainActor private var owner: ScriptDestination { parent as! ScriptDestination }
    @MainActor private var row: HeaderName? { owner.destination?[keyPath: Self.list].first { $0.id.uuidString == uniqueID } }

    override func read(_ key: String) -> Any? {
        switch key {
        case "name": row?.name
        case "valueSet": row.map { owner.destination?.valued.contains($0.id) ?? false }
        default: nil
        }
    }

    override func write(_ key: String, _ value: Any?) async throws {
        guard key == "name" || key == "secretValue" else { return try await super.write(key, value) }
        let text = try Given.text(value), list = Self.list
        guard let id = row?.id else { throw ScriptError.gone }
        try await owner.edit { draft in
            guard let i = draft.destination[keyPath: list].firstIndex(where: { $0.id == id }) else { throw ScriptError.gone }
            if key == "name" { draft.destination[keyPath: list][i].name = text } else { draft.values[id] = text }
        }
    }

    override func delete() async throws {
        let list = Self.list
        guard let id = row?.id else { throw ScriptError.gone }
        try await owner.edit { draft in
            draft.destination[keyPath: list].removeAll { $0.id == id }
            draft.values[id] = nil
        }
    }
}

@objc(SnapScriptHeader)
final class ScriptHeader: ScriptPair, @unchecked Sendable {
    init(_ id: UUID, of d: ScriptDestination) { super.init(id.uuidString, in: "scriptHeaders", of: d) }
}

@objc(SnapScriptParameter)
final class ScriptParameter: ScriptPair, @unchecked Sendable {
    override class var list: WritableKeyPath<Destination, [HeaderName]> { \.parameters }
    init(_ id: UUID, of d: ScriptDestination) { super.init(id.uuidString, in: "scriptParameters", of: d) }
}

@objc(SnapScriptFormField)
final class ScriptFormField: ScriptObject, @unchecked Sendable {
    init(_ id: UUID) { super.init(id.uuidString, in: "scriptFormFields") }
    @MainActor private var index: Int? { Script.model.settings.form.fields.firstIndex { $0.id.uuidString == uniqueID } }
    @MainActor private var field: FormField? { index.map { Script.model.settings.form.fields[$0] } }

    override func read(_ key: String) -> Any? {
        guard let i = index, let f = field else { return nil }
        return switch key {
        case "name": f.label
        case "fieldKey": f.key
        case "fieldType": f.type.rawValue
        case "isRequired": f.isRequired
        case "startingValue": f.start
        case "choices": f.options
        case "fillFromBuBuCode": f.fromBuBuCode
        case "position": i + 1
        default: nil
        }
    }

    static func apply(_ key: String, _ value: Any?, to f: inout FormField) throws {
        switch key {
        case "name": f.label = try Given.text(value)
        case "fieldKey":
            f.key = try Given.text(value)
            guard FormField.isKey(f.key) else { throw FormProblem.key }
        case "fieldType": f.type = try Given.word(value, FieldType.allCases.map { ($0.rawValue, $0) }, "The field type")
        case "isRequired": f.required = try Given.bool(value)
        case "startingValue": f.defaultValue = try Given.text(value)
        case "choices": f.options = try Given.texts(value)
        case "fillFromBuBuCode": f.fromBuBuCode = try Given.bool(value)
        default: throw ScriptError("That property can't be changed")
        }
    }

    /// Things the form in Settings can't get wrong, but a script can.
    static func check(_ f: FormField) throws {
        if f.type == .toggle || f.type == .choice, !f.defaultValue.isEmpty, f.accept(f.defaultValue) == nil {
            throw ScriptError(f.type == .toggle ? "The starting value must be true or false" : "The starting value must be one of the choices")
        }
        if f.fromBuBuCode, f.type != .text { throw ScriptError("Only a text field can be filled from BuBuCode") }
    }

    override func write(_ key: String, _ value: Any?) async throws {
        guard let i = index, var f = field else { throw ScriptError.gone }
        let m = Script.model!
        if key == "position" {
            let to = try Given.whole(value, 1...m.settings.form.fields.count, "The position") - 1
            m.settings.form.fields.insert(m.settings.form.fields.remove(at: i), at: to)
            return
        }
        try Self.apply(key, value, to: &f)
        if key == "fieldType" {
            // What the old type left behind doesn't have to fit the new one.
            if f.type != .text { f.fromBuBuCode = false }
            if f.accept(f.defaultValue) == nil { f.defaultValue = "" }
        }
        if key == "choices", f.accept(f.defaultValue) == nil { f.defaultValue = "" }
        try Self.check(f)
        f.defaultValue = f.defaultValue.isEmpty ? "" : f.accept(f.defaultValue) ?? f.defaultValue
        try m.save(f)
    }

    override func delete() async throws {
        guard let f = field else { throw ScriptError.gone }
        Script.model.delete(f)
    }
}

@objc(SnapScriptQueueItem)
final class ScriptQueueItem: ScriptObject, @unchecked Sendable {
    init(_ id: UUID) { super.init(id.uuidString, in: "scriptQueueItems") }
    override func read(_ key: String) -> Any? {
        guard let q = Script.model.queueItems.first(where: { $0.id.uuidString == uniqueID }) else { return nil }
        switch key {
        case "destinationName": return Script.model.settings.destinations.first { $0.id == q.destination }?.title
        case "dateTaken": return q.parcel.taken
        case "attempts": return q.attempts
        case "nextTry": return q.notBefore
        case "byteSize": return q.bytes
        default: return nil
        }
    }
}

@objc(SnapScriptSnapshot)
final class ScriptSnapshot: ScriptObject, @unchecked Sendable {
    init(_ id: UUID) { super.init(id.uuidString.lowercased(), in: "scriptSnapshots") }
    @MainActor var record: CaptureRecord? { Script.model.records.first { $0.id.uuidString.lowercased() == uniqueID } }
    override func read(_ key: String) -> Any? {
        guard let r = record else { return nil }
        switch key {
        case "dateTaken": return r.taken
        case "triggerName": return r.trigger.title
        case "pixelWidth": return r.width
        case "pixelHeight": return r.height
        case "state": return r.outcome.rawValue
        case "problem": return r.hold == .skipped ? "A form was open" : r.sends.first { [.failed, .dropped].contains($0.delivery.state) }.map { "\($0.name): \($0.delivery.detail ?? "Failed")" }
        case "scriptDeliveries": return r.hold == nil ? r.sends.map { ScriptDelivery($0.destination, of: self) } : []
        default: return nil
        }
    }
}

@objc(SnapScriptDelivery)
final class ScriptDelivery: ScriptObject, @unchecked Sendable {
    init(_ id: UUID, of s: ScriptSnapshot) { super.init(id.uuidString, in: "scriptDeliveries", of: s) }
    override func read(_ key: String) -> Any? {
        guard let s = (parent as? ScriptSnapshot)?.record?.sends.first(where: { $0.destination.uuidString == uniqueID }) else { return nil }
        switch key {
        case "name": return s.name
        case "state": return s.delivery.state.rawValue
        case "detail": return s.delivery.detail
        case "attempts": return s.delivery.attempts
        case "nextTry": return s.delivery.next
        default: return nil
        }
    }
}
