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
                                 parameters: [Parameter], tool: String?, authenticated: Bool = true) -> Endpoint {
        let command = ["curl -s", verb == .get ? nil : "-X \(verb.rawValue)", authenticated ? tokenCommand : nil, "{base}\(path)"]
        return Endpoint(verb: verb, path: path, operationID: id, tag: "Snapshots", summary: summary, detail: detail, parameters: parameters,
                        responses: [Response(status: 200, description: "Done", content: [Content(mediaType: "application/json", schema: .ref(schema))])],
                        authenticated: authenticated, mcpTool: tool, snippets: [Snippet(command: command.compactMap { $0 }.joined(separator: " "))])
    }

    static let endpoints: [Endpoint] = [
        endpoint(.post, "/v1/snap", "snap", "Take a snapshot", "Takes a picture, edits it as set up in the app and sends it to every destination", returns: "Capture",
                 parameters: [Parameter(name: "wait", location: .query, schema: .boolean("Wait for the first try at every destination, on by default"))], tool: "snap"),
        get("/v1/status", "status", "Status", "The camera, the triggers, the queue and the last snapshot", returns: "Status", tool: "status"),
        get("/v1/destinations", "list_destinations", "Destinations", "Where snapshots go, with header names but never their values", returns: "Destinations", tool: "list_destinations"),
        get("/v1/history", "history", "History", "The last snapshots and what happened to them", returns: "Captures"),
        get("/v1/health", "health", "Health", "Answers without a token when the API is on", returns: "Health", authenticated: false),
    ]

    private static let time = Schema.string("ISO 8601 time", format: "date-time")
    static let components: [(String, Schema)] = [
        ("Capture", .object([
            Field("id", .string(), required: true), Field("taken", time, required: true),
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
            Field("destinations", .integer(), required: true), Field("queued", .integer("Pictures waiting for another try"), required: true),
            Field("last", .ref("Capture")), Field("problem", .string("Why the latest capture failed")),
        ])),
        ("Destinations", .object([Field("destinations", .array(.object([
            Field("id", .string(), required: true), Field("name", .string(), required: true), Field("url", .string("Without its query"), required: true),
            Field("method", .string(values: ["POST", "PUT"]), required: true), Field("body", .string(values: ["multipart", "raw"]), required: true),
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
        responseComponents: [ResponseComponent(code: 401, description: "The token is missing or wrong"),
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
            Destinations and secrets can only be changed in the app
            """, tools: tools(commands)))
    }

    static func tools(_ commands: Commands) -> [MCPTool] {
        endpoints.filter { $0.mcpTool != nil }.map { endpoint in
            let name = CommandName(rawValue: endpoint.operationID == "list_destinations" ? "destinations" : endpoint.operationID)!
            var tool = MCPTool.from(endpoint, in: description) { arguments in
                switch await commands.run(name, wait: arguments["wait"] != false, from: .mcp) {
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

struct CamHandler: APIHandler {
    let commands: Commands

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
        switch await commands.run(name, wait: wait, from: .http) {
        case .success(let data):
            return APIReply(status: 200, headers: [("Content-Type", "application/json; charset=utf-8")], body: data + Data("\n".utf8))
        case .failure(let e):
            return .error(code: e.code, message: e.message, status: e.code == "internal" ? 500 : e.code == "quitting" ? 503 : 409)
        }
    }
}
