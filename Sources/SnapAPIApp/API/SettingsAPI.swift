import SnapCore
import FermiumAPI
import FermiumCore
import Foundation

/// Reading and changing settings over HTTP and MCP, behind one permission, like Peel Good Inc. does it.
extension SnapAPI {
    private static let area = Schema.array(.number(min: 0, max: 1), "Left, top, width and height, as fractions of the turned picture")
    private static let needs = "Needs Let agents change settings, in Settings, API"

    private static let settingsFields: [Field] = [
        Field("camera", .string("A camera's name or id, or automatic")),
        Field("format", .string("Like 1280x720 video or 2592x1944 photo, or automatic")),
        Field("rotation", .integer("Degrees clockwise: 0, 90, 180 or 270\nThe crop and the masks turn along, unless you give new ones", min: 0, max: 270)),
        Field("crop", area),
        Field("masks", .array(area, "Replaces all the masks, which are always black")),
        Field("logo_position", .array(.number(min: 0, max: 1), "Left, top and width, as fractions of the cropped picture")),
        Field("timer_on", .boolean()), Field("timer_seconds", .number(min: 1, max: 604_800)),
        Field("schedule_on", .boolean()), Field("cron", .string("Minute, hour, day of month, month and weekday")),
        Field("shortcut", .string("Like control-option-S, or null for none", nullable: true)),
        Field("form_on", .boolean("Whether the form asks for data")),
        Field("show_snapshots", .boolean("Show each snapshot under the menu bar icon")),
        Field("start_at_login", .boolean()),
        Field("http_on", .boolean("The HTTP API\nMCP can't be switched off or on this way")),
        Field("port", .integer("The port of the HTTP API and MCP\nReconnect on the new one", min: 1024, max: 65535)),
    ]

    private static let destinationFields: [Field] = [
        Field("name", .string()), Field("kind", .string("Fixed once made", values: ["url", "folder"])),
        Field("url", .string("A template\nMoving to another server clears the header and parameter values")),
        Field("folder", .string("The full path of a folder that exists")), Field("file_name", .string("A template like {date}/{form.sku}\nEmpty means automatic for a URL")),
        Field("method", .string(values: ["POST", "PUT"])), Field("body", .string("multipart is a form with a file, raw is only the image", values: ["multipart", "raw"])),
        Field("file_field", .string("The form field with the file")), Field("format", .string(values: ImageFormat.allCases.map(\.rawValue))),
        Field("quality", .number("PNG ignores it", min: 0.1, max: 1)), Field("timeout", .number("Seconds", min: 1, max: 600)),
        Field("on_failure", .string(values: ["queue", "drop"])), Field("max_retry_seconds", .number(min: 1, max: 2_592_000)),
        Field("headers", .object([], "Names and values to set, null deletes one\nOthers stay\nValues are templates, kept in the Keychain and never returned")),
        Field("parameters", .object([], "Like headers: form fields sent with the file, or query parameters when the body is raw")),
    ]

    private static let formFields: [Field] = [
        Field("label", .string()), Field("key", .string("Its name in templates, as {form.key}\nMade from the label if left out")), Field("type", .string(values: FieldType.allCases.map(\.rawValue))),
        Field("required", .boolean()), Field("default_value", .string("true or false for a toggle, one of the options for a choice")), Field("options", .array(.string(), "For a choice, at least two")),
        Field("scan", .boolean("A text field with a BuBuCode scan button")), Field("position", .integer("Its place in the form, from 1", min: 1)),
    ]

    private static let savedFormFields: [Field] = {
        var all: [Field] = [Field("id", .string())]
        all.append(contentsOf: formFields)
        return all
    }()

    private static func body(_ fields: [Field], _ example: JSONValue) -> [Content] { [Content(mediaType: "application/json", schema: .object(fields), example: example)] }

    static let settingsEndpoints: [Endpoint] = {
        func make(_ verb: Verb, _ path: String, _ id: String, _ summary: String, _ detail: String, returns: String, fields: [Field] = [], example: JSONValue = .object([]), isTool: Bool = true) -> Endpoint {
            let named = path.contains("{id}")
            var e = endpoint(verb, path, id, summary, detail, returns: returns,
                             parameters: named ? [Parameter(name: "id", location: .path, required: true, schema: .string("Its id or name"), example: "ID")] : [],
                             body: fields.isEmpty ? [] : body(fields, example), tool: isTool ? id : nil, tag: "Settings")
            let data = fields.isEmpty ? nil : "-H 'Content-Type: application/json' -d '\(example.inline())'"
            e.snippets = [Snippet(command: ["curl -s", verb == .get ? nil : "-X \(verb.rawValue)", tokenCommand, data, "{base}\(path.replacingOccurrences(of: "{id}", with: "ID"))"].compactMap { $0 }.joined(separator: " "))]
            return e
        }
        let either = Field("id", .string("The id or name of the one to change\nLeave out to add one"))
        return [
            make(.get, "/v1/settings", "get_settings", "Settings", "Every setting, the cameras with their formats and the form's fields\nSecrets are left out", returns: "Settings"),
            make(.patch, "/v1/settings", "update_settings", "Change settings", "Changes the settings given and no others\nIf one is wrong, nothing changes\n\(needs)", returns: "Settings",
                 fields: settingsFields, example: .object([("timer_on", true), ("timer_seconds", 600)])),
            make(.post, "/v1/destinations", "save_destination", "Save a destination", "Adds a URL or a folder, or changes the one with the given id or name\nFields left out stay as they are\n\(needs)", returns: "Destinations",
                 fields: [either] + destinationFields, example: .object([("name", "Archive"), ("kind", "folder"), ("folder", "/Users/me/Pictures"), ("file_name", "{date}/{time}"), ("format", "avif")])),
            make(.patch, "/v1/destinations/{id}", "change_destination", "Change a destination", "Changes the fields given and no others\n\(needs)", returns: "Destinations",
                 fields: destinationFields, example: .object([("quality", .number(0.6))]), isTool: false),
            make(.delete, "/v1/destinations/{id}", "delete_destination", "Delete a destination", "Also throws away its queue and its secrets\nFiles in a folder stay\n\(needs)", returns: "Destinations"),
            make(.post, "/v1/form/fields", "save_form_field", "Save a form field", "Adds a field to the form, or changes the one with the given id, key or label\n\(needs)", returns: "Settings",
                 fields: [either] + formFields, example: .object([("label", "Part number"), ("key", "sku"), ("required", true), ("scan", true)])),
            make(.patch, "/v1/form/fields/{id}", "change_form_field", "Change a form field", "Changes the fields given and no others\n\(needs)", returns: "Settings",
                 fields: formFields, example: .object([("position", 1)]), isTool: false),
            make(.delete, "/v1/form/fields/{id}", "delete_form_field", "Delete a form field", "Templates that use it get an empty value\n\(needs)", returns: "Settings"),
        ]
    }()

    static let settingsComponents: [(String, Schema)] = [
        ("Settings", .object([
            Field("camera", .string("automatic, or the camera's name"), required: true), Field("format", .string(), required: true),
            Field("cameras", .array(.object([Field("id", .string()), Field("name", .string()), Field("formats", .array(.string()))])), required: true),
            Field("rotation", .integer("Degrees clockwise"), required: true),
            Field("crop", area, required: true), Field("masks", .array(area), required: true), Field("logo", .boolean("Whether there is a logo"), required: true), Field("logo_position", .array(.number())),
            Field("timer_on", .boolean(), required: true), Field("timer_seconds", .number(), required: true), Field("schedule_on", .boolean(), required: true), Field("cron", .string(), required: true),
            Field("shortcut", .string(nullable: true), required: true), Field("form_on", .boolean(), required: true), Field("form_fields", .array(.object(savedFormFields)), required: true),
            Field("show_snapshots", .boolean(), required: true), Field("start_at_login", .boolean(), required: true),
            Field("http_on", .boolean(), required: true), Field("mcp_on", .boolean(), required: true), Field("port", .integer(), required: true),
            Field("changes", .string("Whether agents may change settings", values: SettingsGrant.allCases.map(\.rawValue)), required: true), Field("changes_until", .string("ISO 8601 time", format: "date-time", nullable: true), required: true),
        ])),
    ]
}

extension AppModel {
    func settingsAPI(_ name: CommandName, _ body: JSONValue) async throws -> JSONValue {
        guard case .object(let pairs) = body else { throw CommandError(code: "bad_value", message: "Give an object") }
        if name == .settings { return settingsJSON }
        guard settings.mayChangeSettings() else {
            AppLog.warning("api", "\(name.rawValue) refused, changing settings is off")
            throw CommandError(code: "permission_required", message: "Changing settings is off\nAsk the person at the Mac to set Let agents change settings in SnapAPI, Settings, API to For 45 minutes or Always")
        }
        let given = pairs.map { ($0.0, $0.1.plain) }
        do {
            switch name {
            case .updateSettings:
                try await update(given)
                AppLog.info("api", "settings changed: \(given.map(\.0).joined(separator: ", "))")
                return settingsJSON
            case .saveDestination: try await saveDestination(given)
            case .deleteDestination: await deleteNow(try destination(given))
            case .saveFormField:
                try saveField(given)
                return settingsJSON
            case .deleteFormField:
                delete(try field(given))
                return settingsJSON
            default: break
            }
        } catch let e as ScriptError { throw CommandError(code: "bad_value", message: e.message) } catch let e as DestinationProblem { throw CommandError(code: "bad_value", message: e.message) } catch let e as FormProblem {
            throw CommandError(code: "bad_value", message: e.rawValue)
        }
        AppLog.info("api", "\(name.rawValue) done")
        var out: [DestinationReport] = []
        for d in settings.destinations { out.append(DestinationReport(d, queued: await deliverer.queued(for: d.id))) }
        return JSONValue(parsing: String(decoding: try WireJSON.encode(DestinationList(destinations: out)), as: UTF8.self)) ?? .null
    }

    private static func numbers(_ list: [Double]) -> JSONValue { .array(list.map { .number($0) }) }

    var settingsJSON: JSONValue {
        refreshCameras()
        loginItem.refresh()
        let s = settings
        func name(_ f: CaptureFormat) -> String { "\(f.width)x\(f.height) \(f.kind.rawValue)" }
        func describe(_ c: CameraInfo) -> JSONValue {
            let formats: [JSONValue] = c.formats.map { JSONValue.string(name($0)) }
            return .object([("id", .string(c.id)), ("name", .string(c.name)), ("formats", .array(formats))])
        }
        func describe(_ f: FormField, _ position: Int) -> JSONValue {
            let options: [JSONValue] = f.options.map { JSONValue.string($0) }
            var out: [(String, JSONValue)] = []
            out.append(("id", .string(f.id.uuidString.lowercased())))
            out.append(("label", .string(f.label)))
            out.append(("key", .string(f.key)))
            out.append(("type", .string(f.type.rawValue)))
            out.append(("required", .bool(f.isRequired)))
            out.append(("default_value", .string(f.start)))
            out.append(("options", .array(options)))
            out.append(("scan", .bool(f.fromBuBuCode)))
            out.append(("position", .number(Double(position))))
            return .object(out)
        }
        // One at a time: as a single literal this is too much for older compilers.
        let cameraName: String = s.cameraID == nil ? "automatic" : camera?.name ?? s.cameraName ?? ""
        let masks: [JSONValue] = s.edit.masks.map { Self.numbers(list($0.rect)) }
        let fields: [JSONValue] = s.form.fields.enumerated().map { describe($0.element, $0.offset + 1) }
        let mayChange = s.mayChangeSettings()
        var out: [(String, JSONValue)] = []
        out.append(("camera", .string(cameraName)))
        out.append(("format", .string(s.format.map(name) ?? "automatic")))
        out.append(("cameras", .array(cameras.map { describe($0) })))
        out.append(("rotation", .number(Double(s.edit.turns * 90))))
        out.append(("crop", Self.numbers(list(s.edit.crop))))
        out.append(("masks", .array(masks)))
        out.append(("logo", .bool(logo != nil)))
        if let p = s.edit.logo { out.append(("logo_position", Self.numbers([p.x, p.y, p.width]))) }
        out.append(("timer_on", .bool(s.timerOn)))
        out.append(("timer_seconds", .number(s.timerSeconds)))
        out.append(("schedule_on", .bool(s.cronOn)))
        out.append(("cron", .string(s.cron)))
        if let k = s.shortcut { out.append(("shortcut", .string(KeyNames.text(k)))) } else { out.append(("shortcut", .null)) }
        out.append(("form_on", .bool(s.form.on)))
        out.append(("form_fields", .array(fields)))
        out.append(("show_snapshots", .bool(s.showsSnapshots)))
        out.append(("start_at_login", .bool(loginItem.isOn)))
        out.append(("http_on", .bool(s.httpOn)))
        out.append(("mcp_on", .bool(s.mcpOn)))
        out.append(("port", .number(Double(s.port))))
        out.append(("changes", .string(mayChange ? s.grant.rawValue : "off")))
        if mayChange, let ends = s.grantEnds { out.append(("changes_until", .string(ends.formatted(.iso8601)))) } else { out.append(("changes_until", .null)) }
        return .object(out)
    }

    /// Works on a copy: one wrong value and nothing changes.
    private func update(_ given: [(String, Any?)]) async throws {
        guard !given.isEmpty else { throw CommandError(code: "bad_value", message: "Nothing to change") }
        var s = settings, startAtLogin: Bool?
        refreshCameras()
        func isAutomatic(_ v: Any?) -> Bool { (v as? String)?.lowercased() == "automatic" }
        // The camera first, because formats belong to one, and the rotation before the areas on the turned picture.
        let first = given.filter { $0.0 == "camera" || $0.0 == "rotation" }
        let rest = given.filter { $0.0 != "camera" && $0.0 != "rotation" }
        for (key, value) in first + rest {
            switch key {
            case "camera":
                if isAutomatic(value) { (s.cameraID, s.cameraName) = (nil, nil) } else {
                    let text = try Given.text(value)
                    guard let c = cameras.first(where: { $0.id == text || $0.name.caseInsensitiveCompare(text) == .orderedSame }) else { throw ScriptError("There is no camera \(text)") }
                    (s.cameraID, s.cameraName) = (c.id, c.name)
                }
                if let f = s.format, let c = Self.camera(s, cameras), !c.formats.contains(f) { s.format = nil }
            case "format":
                if isAutomatic(value) { s.format = nil } else {
                    let text = try Given.text(value).lowercased()
                    let formats = Self.camera(s, cameras)?.formats ?? []
                    guard let f = formats.first(where: { "\($0.width)x\($0.height) \($0.kind.rawValue)" == text }) ?? formats.first(where: { "\($0.width)x\($0.height)" == text }) else {
                        throw ScriptError("The camera has no format \(text)")
                    }
                    s.format = f
                }
            case "rotation": s.edit.turn(to: try Given.turns(value))
            case "crop": s.edit.crop = try Given.area(value, smallest: 0.05)
            case "masks":
                guard let list = value as? [Any] else { throw ScriptError("masks must be a list of areas") }
                s.edit.masks = try list.map { Mask(rect: try Given.area($0, smallest: 0.01)) }
            case "logo_position":
                guard logo != nil else { throw ScriptError("There is no logo, add one in Settings, Editor") }
                let n = try Given.fractions(value, ["left", "top", "width"])
                guard n[2] >= 0.01 else { throw ScriptError("The logo must be at least 0.01 wide") }
                s.edit.logo = LogoPlacement(x: n[0], y: n[1], width: n[2])
            case "timer_on": s.timerOn = try Given.bool(value)
            case "timer_seconds": s.timerSeconds = try Given.number(value, AppSettings.timerRange, "timer_seconds")
            case "schedule_on": s.cronOn = try Given.bool(value)
            case "cron": s.cron = try Given.text(value)
            case "shortcut": s.shortcut = value == nil ? nil : try KeyNames.shortcut(try Given.text(value))
            case "form_on": s.form.on = try Given.bool(value)
            case "show_snapshots": s.showsSnapshots = try Given.bool(value)
            case "start_at_login": startAtLogin = try Given.bool(value)
            case "http_on": s.httpOn = try Given.bool(value)
            case "port": s.port = try Given.whole(value, AppSettings.ports, "The port")
            case "mcp_on", "changes", "changes_until", "token": throw CommandError(code: "protected_setting", message: "\(key) can only be changed in SnapAPI, Settings, API")
            default: throw CommandError(code: "unknown_setting", message: "There is no setting \(key)")
            }
        }
        if s.cronOn || s.cron != settings.cron { do { _ = try Cron(s.cron) } catch { throw ScriptError(error.message) } }
        // The caller must get its answer before the server it came through goes away.
        let port = s.port, http = s.httpOn
        (s.port, s.httpOn) = (settings.port, settings.httpOn)
        editor.edit = s.edit
        editor.fitLogo()
        s.edit = editor.edit
        settings = s
        if let startAtLogin { loginItem.set(startAtLogin) }
        if port != s.port || http != s.httpOn {
            Task {
                try? await Task.sleep(for: .seconds(1))
                (settings.port, settings.httpOn) = (port, http)
            }
        }
    }

    private static func camera(_ s: AppSettings, _ all: [CameraInfo]) -> CameraInfo? { s.cameraID.map { id in all.first { $0.id == id } } ?? all.first }

    private func destination(_ given: [(String, Any?)]) throws -> Destination {
        let text = try Given.text(given.first { $0.0 == "id" }?.1 as Any?)
        guard let d = settings.destinations.first(where: { $0.id.uuidString.caseInsensitiveCompare(text) == .orderedSame }) ?? settings.destinations.first(where: { $0.title.caseInsensitiveCompare(text) == .orderedSame }) else {
            throw CommandError(code: "not_found", message: "There is no destination \(text)")
        }
        return d
    }

    private func saveDestination(_ given: [(String, Any?)]) async throws {
        let old = given.contains { $0.0 == "id" } ? try destination(given) : nil
        var rest = given.filter { $0.0 != "id" }
        var draft: DestinationDraft
        if let old {
            draft = DestinationDraft(old, secrets: try await vault.secrets(for: old))
        } else {
            let kind = try rest.first { $0.0 == "kind" }.map { try Given.word($0.1, [("url", DestinationKind.url), ("folder", .folder)], "kind") } ?? (rest.contains { $0.0 == "folder" } ? .folder : .url)
            rest.removeAll { $0.0 == "kind" }
            draft = DestinationDraft(kind == .folder ? Destination(kind: .folder, fileName: Destination.folderFileName) : Destination())
        }
        var pairs: [(String, Any?)] = []
        for (key, value) in rest {
            switch key {
            case "name": try ScriptDestination.apply("name", value, to: &draft)
            case "kind": guard try Given.text(value) == draft.destination.kind.rawValue else { throw ScriptError("The kind of a destination can't be changed, make a new one") }
            case "url": try ScriptDestination.apply("address", value, to: &draft)
            case "folder": try ScriptDestination.apply("folderPath", value, to: &draft)
            case "file_name": try ScriptDestination.apply("fileNameTemplate", value, to: &draft)
            case "method": try ScriptDestination.apply("requestMethod", value, to: &draft)
            case "body": draft.destination.body = try Given.word(value, BodyKind.allCases.map { ($0.rawValue, $0) }, "body")
            case "file_field": try ScriptDestination.apply("fileField", value, to: &draft)
            case "format": try ScriptDestination.apply("imageFormat", value, to: &draft)
            case "quality": draft.destination.encoding.quality = try Given.number(value, 0.1...1, "quality")
            case "timeout": try ScriptDestination.apply("timeLimit", value, to: &draft)
            case "on_failure": try ScriptDestination.apply("failureAction", value, to: &draft)
            case "max_retry_seconds": try ScriptDestination.apply("maximumRetryTime", value, to: &draft)
            case "headers", "parameters": pairs.append((key, value))
            default: throw CommandError(code: "unknown_setting", message: "A destination has no \(key)")
            }
        }
        // Before the new values: the old ones may not go to another server, the given ones are meant for it.
        if let old, old.kind == .url { draft.dropValuesIfServerChanged(from: old) }
        for (key, value) in pairs {
            guard draft.destination.kind == .url else { throw ScriptError("Only a URL destination has headers and parameters") }
            guard let object = value as? [String: Any?] else { throw ScriptError("\(key) must be an object of names and values") }
            let list: WritableKeyPath<Destination, [HeaderName]> = key == "headers" ? \.headers : \.parameters
            for (name, value) in object.sorted(by: { $0.key < $1.key }) {
                let at = draft.destination[keyPath: list].firstIndex { key == "headers" ? $0.name.caseInsensitiveCompare(name) == .orderedSame : $0.name == name }
                guard let value else {
                    if let at { draft.values[draft.destination[keyPath: list].remove(at: at).id] = nil }
                    continue
                }
                let row = at.map { draft.destination[keyPath: list][$0] } ?? HeaderName(name: name)
                if at == nil { draft.destination[keyPath: list].append(row) }
                draft.values[row.id] = try Given.text(value)
            }
        }
        try await save(draft)
    }

    private func field(_ given: [(String, Any?)]) throws -> FormField {
        let text = try Given.text(given.first { $0.0 == "id" }?.1 as Any?), all = settings.form.fields
        guard let f = all.first(where: { $0.id.uuidString.caseInsensitiveCompare(text) == .orderedSame }) ?? all.first(where: { $0.key == text }) ?? all.first(where: { $0.label.caseInsensitiveCompare(text) == .orderedSame }) else {
            throw CommandError(code: "not_found", message: "The form has no field \(text)")
        }
        return f
    }

    private func saveField(_ given: [(String, Any?)]) throws {
        let isNew = !given.contains { $0.0 == "id" }
        var f = isNew ? FormField() : try field(given), position: Int?
        let old = f, count = settings.form.fields.count + (isNew ? 1 : 0)
        for (key, value) in given where key != "id" {
            switch key {
            case "label": try ScriptFormField.apply("name", value, to: &f)
            case "key": try ScriptFormField.apply("fieldKey", value, to: &f)
            case "type": try ScriptFormField.apply("fieldType", value, to: &f)
            case "required": try ScriptFormField.apply("isRequired", value, to: &f)
            case "default_value": // true and false, but not 1 and 0, which a text field can start with.
                if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { f.defaultValue = n.boolValue ? "true" : "false" } else { f.defaultValue = try Given.text(value) }
            case "options": try ScriptFormField.apply("choices", value, to: &f)
            case "scan": try ScriptFormField.apply("fillFromBuBuCode", value, to: &f)
            case "position": position = try Given.whole(value, 1...max(count, 1), "position")
            default: throw CommandError(code: "unknown_setting", message: "A form field has no \(key)")
            }
        }
        if !isNew, !given.contains(where: { $0.0 == "default_value" }), f.type != old.type || f.options != old.options, f.accept(f.defaultValue) == nil { f.defaultValue = "" }
        try ScriptFormField.check(f)
        try save(f)
        if let position, let i = settings.form.fields.firstIndex(where: { $0.id == f.id }) {
            settings.form.fields.insert(settings.form.fields.remove(at: i), at: position - 1)
        }
    }
}

extension JSONValue {
    /// As Foundation would read it. nil for null.
    var plain: Any? {
        switch self {
        case .string(let s): s
        case .number(let n): NSNumber(value: n)
        case .bool(let b): NSNumber(value: b)
        case .null: nil
        case .array(let a): a.compactMap(\.plain)
        case .object(let pairs): Dictionary(pairs.map { ($0.0, $0.1.plain) }, uniquingKeysWith: { _, last in last })
        }
    }
}
