import CamCore
import FermiumAPI
import FermiumCore
import Foundation

/// The local HTTP API's description. The docs page and /openapi.json come from it.
enum CamAPI {
    static let tokenCommand = "-H \"Authorization: Bearer $(camtoapi token)\""

    private static func get(_ path: String, _ id: String, _ summary: String, _ detail: String, returns schema: String,
                            parameters: [Parameter] = [], tool: String? = nil, authenticated: Bool = true) -> Endpoint {
        endpoint(.get, path, id, summary, detail, returns: schema, parameters: parameters, tool: tool, authenticated: authenticated)
    }

    private static func endpoint(_ verb: Verb, _ path: String, _ id: String, _ summary: String, _ detail: String, returns schema: String,
                                 parameters: [Parameter], body: [Content] = [], tool: String?, authenticated: Bool = true, more: [Snippet] = []) -> Endpoint {
        let command = ["curl -s", verb == .get ? nil : "-X \(verb.rawValue)", authenticated ? tokenCommand : nil, "{base}\(path)"]
        return Endpoint(verb: verb, path: path, operationID: id, tag: "Snapshots", summary: summary, detail: detail, parameters: parameters, body: body,
                        responses: [Response(status: 200, description: "Done", content: [Content(mediaType: "application/json", schema: .ref(schema))])],
                        authenticated: authenticated, mcpTool: tool, snippets: [Snippet(command: command.compactMap { $0 }.joined(separator: " "))] + more)
    }

    static let endpoints: [Endpoint] = [
        endpoint(.post, "/v1/snap", "snap", "Take a snapshot", """
                 Takes a picture, edits it as set up in the app and sends it to every destination
                 With the form on, a call that gives every required field sends at once
                 Otherwise the form opens on the Mac with the given values filled in, and the state is waiting for form
                 The history has the result once someone saves it, and nothing if they cancel
                 """, returns: "Capture",
                 parameters: [Parameter(name: "wait", location: .query, schema: .boolean("Wait for the first try at every destination, on by default"))],
                 body: [Content(mediaType: "application/json", schema: .object([
                     Field("values", .object([], "Form values by field key, from form.fields in the status: text, a Boolean for a toggle, or one of the options for a choice")),
                     Field("scanned_text", .string("A barcode's text, for the first empty text field")),
                 ]), example: example)], tool: "snap",
                 more: [Snippet(title: "With form values", command: "curl -s -X POST \(tokenCommand) -H 'Content-Type: application/json' -d '\(example.inline())' {base}/v1/snap")]),
        get("/v1/status", "status", "Status", "The camera, the triggers, the form and its fields, the queue and the last snapshot", returns: "Status", tool: "status"),
        get("/v1/destinations", "list_destinations", "Destinations", "Where snapshots go, with the names of headers and parameters but never their values", returns: "Destinations", tool: "list_destinations"),
        get("/v1/history", "history", "History", "The last snapshots and what happened to them", returns: "Captures"),
        get("/v1/health", "health", "Health", "Answers without a token when the API is on", returns: "Health", authenticated: false),
    ]

    private static let example: JSONValue = .object([("values", .object([("sku", "4006381333931"), ("checked", true)]))])

    private static let time = Schema.string("ISO 8601 time", format: "date-time")
    static let components: [(String, Schema)] = [
        ("Capture", .object([
            Field("id", .string(), required: true), Field("state", .string(values: CaptureRecord.Outcome.allCases.map(\.rawValue)), required: true),
            Field("skips", .integer("How many triggers in a row a skipped entry stands for")), Field("taken", time, required: true),
            Field("trigger", .string(values: Trigger.allCases.map(\.rawValue)), required: true),
            Field("width", .integer(), required: true), Field("height", .integer(), required: true),
            Field("sends", .array(.object([
                Field("destination", .string(), required: true),
                Field("state", .string(values: ["sending", "queued", "sent", "failed", "dropped"]), required: true),
                Field("detail", .string("The HTTP status or what went wrong")), Field("attempts", .integer(), required: true),
                Field("next_try", time),
            ])), required: true),
        ])),
        ("Captures", .object([Field("captures", .array(.ref("Capture")), required: true)])),
        ("Status", .object([
            Field("version", .string(), required: true), Field("capturing", .boolean(), required: true),
            Field("camera", .object([Field("name", .string()), Field("format", .string()), Field("access", .string(values: ["allowed", "denied", "not asked"]), required: true)]), required: true),
            Field("triggers", .object([Field("timer_seconds", .number()), Field("cron", .string()), Field("next", time), Field("shortcut", .string())]), required: true),
            Field("form", .object([Field("on", .boolean(), required: true), Field("open", .boolean("Every trigger is skipped until it closes"), required: true),
                Field("fields", .array(.object([
                    Field("key", .string(), required: true), Field("label", .string(), required: true),
                    Field("type", .string(values: FieldType.allCases.map(\.rawValue)), required: true), Field("required", .boolean(), required: true),
                    Field("default_value", .string(), required: true), Field("options", .array(.string())),
                ])), required: true)])),
            Field("destinations", .integer(), required: true), Field("queued", .integer("Pictures waiting for another try"), required: true),
            Field("last", .ref("Capture")), Field("problem", .string("Why the latest capture failed")),
        ])),
        ("Destinations", .object([Field("destinations", .array(.object([
            Field("id", .string(), required: true), Field("name", .string(), required: true),
            Field("kind", .string(values: ["url", "folder"]), required: true), Field("url", .string("Without its query, may have placeholders")),
            Field("method", .string(values: ["POST", "PUT"])), Field("body", .string(values: ["multipart", "raw"])),
            Field("folder", .string()), Field("file_name", .string("A template, left out when the name is automatic")),
            Field("parameters", .array(.string()), required: true),
            Field("format", .string(values: ImageFormat.allCases.map(\.rawValue)), required: true), Field("quality", .number()),
            Field("headers", .array(.string()), required: true), Field("on_failure", .string(values: ["drop", "queue"]), required: true),
            Field("max_retry_seconds", .number()), Field("queued", .integer(), required: true),
        ])), required: true)])),
        ("Health", .object([Field("status", .string(), required: true), Field("version", .string(), required: true)])),
        ("Error", .object([Field("error", .object([Field("code", .string(), required: true), Field("message", .string(), required: true)]), required: true)])),
    ]

    /// The kit's reply names a token file. This app keeps its token in the Keychain.
    static let copyRule: @Sendable (String) -> String = { text in
        text.hasPrefix("Send the token from") ? "Send the token from Settings, API as a bearer token" : Copy.lines(text)
    }

    static let description = APIDescription(
        title: "Cam to API", version: CamApp.version, summary: "Take snapshots from a webcam and send them to your APIs",
        tokenPath: "", bearerDescription: "The token in Settings, API, or from camtoapi token", license: License(name: "MIT", identifier: "MIT"),
        endpoints: endpoints, components: components,
        responseComponents: [ResponseComponent(code: 400, description: "The body or a value isn't valid"), ResponseComponent(code: 401, description: "The token is missing or wrong"),
                             ResponseComponent(code: 409, description: "The camera can't take a picture"),
                             ResponseComponent(code: 429, description: "Too many requests")],
        commonResponses: [401, 429], copyRule: copyRule)

    static func configuration(port: Int, tokenStore: TokenStore, commands: Commands) -> APIConfiguration {
        APIConfiguration(
            port: port, identity: CamApp.identity, tokenStore: tokenStore, limits: APILimits(maxBodyBytes: 1_048_576), description: description,
            docs: APIDocs(theme: .graphite) { _ in "Every request needs the token from Settings, API" },
            mcp: MCPConfiguration(name: "cam-to-api", instructions: """
            Cam to API takes snapshots from this Mac's webcam and sends them to the destinations its owner set up
            snap takes one now and reports what each destination answered
            If status shows form.on, pass values for its fields: with every required one given nobody is asked, otherwise a form opens on the Mac and the state is waiting for form
            Don't call snap again while form.open is true, history and status show the result later
            Destinations and secrets can only be changed in the app
            """, tools: tools(commands)))
    }

    static func tools(_ commands: Commands) -> [MCPTool] {
        endpoints.filter { $0.mcpTool != nil }.map { endpoint in
            let name = CommandName(rawValue: endpoint.operationID == "list_destinations" ? "destinations" : endpoint.operationID)!
            var tool = MCPTool.from(endpoint, in: description) { arguments in
                let input: SnapInput
                do throws(CommandError) { input = try self.input(arguments) } catch { return .error(error.message) }
                switch await commands.run(name, wait: arguments["wait"] != false, input: input, from: .mcp) {
                case .success(let data):
                    let text = String(decoding: data, as: UTF8.self)
                    return MCPToolResult([.text(text)], structured: JSONValue(parsing: text))
                case .failure(let e): return .error(e.message)
                }
            }
            tool.annotations = MCPToolAnnotations(readOnly: name != .snap, destructive: false, idempotent: name != .snap, openWorld: name == .snap)
            return tool
        }
    }
}

extension CamAPI {
    /// The snap call's body: the same for HTTP and MCP.
    static func input(_ body: JSONValue) throws(CommandError) -> SnapInput {
        var input = SnapInput()
        switch body["values"] {
        case nil, .null: break
        case .object(let pairs):
            var out: [String: String] = [:]
            for (key, value) in pairs {
                switch value {
                case .string(let s): out[key] = s
                case .bool(let b): out[key] = b ? "true" : "false"
                case .number: out[key] = value.inline()
                default: throw CommandError(code: "bad_value", message: "The value of \(key) must be text, a number or a Boolean")
                }
            }
            input.values = out
        default: throw CommandError(code: "bad_value", message: "values must be an object")
        }
        switch body["scanned_text"] {
        case nil, .null: break
        case .string(let s): input.scannedText = s
        default: throw CommandError(code: "bad_value", message: "scanned_text must be text")
        }
        return input
    }
}

struct CamHandler: APIHandler {
    let commands: Commands

    private static func status(_ code: String) -> Int {
        switch code {
        case "internal": 500
        case "quitting": 503
        case "unknown_field", "form_off": 400
        default: 409
        }
    }

    func handle(_ request: APIRequest, route: Endpoint, params: [String: String]) async -> APIReply {
        let name: CommandName
        switch route.operationID {
        case "health": return .json(.object([("status", "ok"), ("version", .string(CamApp.version))]))
        case "snap": name = .snap
        case "status": name = .status
        case "list_destinations": name = .destinations
        case "history": name = .history
        default: return .error(.notFound("No endpoint"))
        }
        let wait = !["false", "0", "no"].contains(request.query["wait"]?.lowercased() ?? "")
        var input = SnapInput()
        if name == .snap, !request.body.isEmpty {
            guard let body = JSONValue(parsing: String(decoding: request.body, as: UTF8.self)), case .object = body else {
                return .error(code: "bad_json", message: "The body must be a JSON object", status: 400)
            }
            do throws(CommandError) { input = try CamAPI.input(body) } catch { return .error(code: error.code, message: error.message, status: 400) }
        }
        switch await commands.run(name, wait: wait, input: input, from: .http) {
        case .success(let data):
            return APIReply(status: 200, headers: [("Content-Type", "application/json; charset=utf-8")], body: data + Data("\n".utf8))
        case .failure(let e):
            return .error(code: e.code, message: e.message, status: Self.status(e.code))
        }
    }
}
