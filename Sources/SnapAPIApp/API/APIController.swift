import SnapCore
import FermiumAPI
import FermiumCore
import Foundation
import Observation

/// Starts, stops and restarts the local server as Settings change. HTTP and MCP share one port and one token.
@MainActor @Observable
final class APIController {
    enum Status: Equatable {
        case off, starting, running(port: Int), failed(String)
    }

    private(set) var status: Status = .off
    private(set) var token: String?
    @ObservationIgnored private let support: URL
    @ObservationIgnored private let vault: Vault
    @ObservationIgnored private var server: APIServer?
    @ObservationIgnored private var work: Task<Void, Never>?

    init(support: URL, vault: Vault) {
        self.support = support
        self.vault = vault
    }

    /// For screenshots.
    func pretend(_ status: Status, token: String) {
        self.status = status
        self.token = token
    }

    func apply(_ settings: AppSettings, commands: Commands) {
        let previous = work
        work = Task {
            await previous?.value
            await change(http: settings.httpOn, mcp: settings.mcpOn, port: settings.port, commands: commands)
        }
    }

    func settle() async { await work?.value }

    private func change(http: Bool, mcp: Bool, port: Int, commands: Commands) async {
        if let running = server, !(http || mcp) || running.configuration.port != port {
            await running.stop()
            server = nil
            status = .off
        }
        guard http || mcp else { return }
        if let server {
            server.state.update { $0.http = http; $0.mcp = mcp }
            return
        }
        status = .starting
        let token: String
        do { token = try await loadToken() } catch {
            status = .failed("Can't read the Keychain")
            return
        }
        let server = makeServer(port: port, commands: commands)
        server.state.update { $0.http = http; $0.mcp = mcp; $0.token = token }
        do {
            let bound = try await server.start()
            self.server = server
            status = .running(port: bound)
            AppLog.info("api", "listening on 127.0.0.1:\(bound)")
        } catch {
            status = .failed("\(error)".contains("in use") || "\(error)".contains("EADDRINUSE") ? "Port \(port) is in use" : "Can't listen on port \(port)")
            AppLog.error("api", "can't listen on port \(port)")
        }
    }

    /// The kit's server reads its token from a file and writes one when there is none. Ours lives in the Keychain, so the server
    /// starts on a throwaway file that is gone before it listens, and gets the real token through its state.
    private func makeServer(port: Int, commands: Commands) -> APIServer {
        let scratch = support.appendingPathComponent(".api-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = TokenStore(url: scratch.appendingPathComponent("unused"))
        return APIServer(configuration: SnapAPI.configuration(port: port, tokenStore: store, commands: commands), handler: SnapHandler(commands: commands))
    }

    @discardableResult
    func loadToken() async throws -> String {
        if let token { return token }
        let t = try await vault.apiToken()
        token = t
        return t
    }

    func newToken() async { try? await renewToken() }

    func renewToken() async throws {
        let t = try await vault.newAPIToken()
        token = t
        server?.state.update { $0.token = t }
    }

    func stop() async {
        await work?.value
        await server?.stop()
        server = nil
        status = .off
    }
}
