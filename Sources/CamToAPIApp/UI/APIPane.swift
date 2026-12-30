import AppKit
import CamCore
import SwiftUI

/// The local server for scripts and agents.
struct APIPane: View {
    @Bindable var model: AppModel
    @State private var port = ""
    @State private var renewing = false

    var body: some View {
        PaneForm {
            Section {
                Toggle("HTTP API", isOn: $model.settings.httpOn).tint(Style.accent)
                Toggle("MCP server", isOn: $model.settings.mcpOn).tint(Style.accent)
            } footer: {
                Note(statusText, isProblem: isFailed)
            }
            if isOn {
                Section {
                    Picker("Let agents change settings", selection: Binding(get: { model.settings.grant }, set: { model.allowChanges($0) })) {
                        Text("Off").tag(SettingsGrant.off)
                        Text("For 45 minutes").tag(SettingsGrant.timed)
                        Text("Always").tag(SettingsGrant.always)
                    }
                } footer: {
                    if model.settings.grant == .timed, let ends = model.settings.grantEnds {
                        Note("Until \(ends.formatted(date: .omitted, time: .shortened))")
                    } else {
                        Note("Over MCP and the HTTP API, which can set secrets but not read them")
                    }
                }
            }
            Section {
                TextField("Port", text: $port)
                    .monospacedDigit()
                    .onSubmit(savePort)
                if isOn {
                    if model.settings.httpOn {
                        row("Address", "http://127.0.0.1:\(model.settings.port)", mono: true) {
                            IconButton("Open the API docs", "book") { NSWorkspace.shared.open(URL(string: "http://127.0.0.1:\(model.settings.port)/")!) }
                            copy("Copy the address") { "http://127.0.0.1:\(model.settings.port)" }
                        }
                    }
                    if model.settings.mcpOn {
                        row("MCP", "Claude Code command", mono: false) { copy("Copy the MCP command") { mcpCommand } }
                    }
                    row("Token", "••••••••", mono: true) {
                        IconButton("Make a new token", "arrow.clockwise") { renewing = true }
                        copy("Copy the token") { model.api.token }
                    }
                }
            } footer: {
                if !port.isEmpty, validPort == nil { Note("Use a port from 1024 to 65535", isProblem: true) }
            }
        }
        .animation(Style.ease, value: isOn)
        .onAppear { port = String(model.settings.port) }
        .onDisappear(perform: savePort)
        .confirmationDialog("Make a new token?", isPresented: $renewing) {
            Button("Make New Token") { Task { await model.api.newToken() } }
        } message: { Text("Scripts and agents with the old one stop working") }
    }

    private var isOn: Bool { model.settings.httpOn || model.settings.mcpOn }
    private var isFailed: Bool { if case .failed = model.api.status { true } else { false } }
    private var validPort: Int? { Int(port).flatMap { AppSettings.ports.contains($0) ? $0 : nil } }

    private func savePort() {
        if let p = validPort, p != model.settings.port { model.settings.port = p }
    }

    private var statusText: String {
        switch model.api.status {
        case .off: "Off, the command line still works"
        case .starting: "Starting"
        case .running: "Only this Mac can connect"
        case .failed(let text): text
        }
    }

    private var mcpCommand: String? {
        model.api.token.map { "claude mcp add --transport http cam-to-api http://127.0.0.1:\(model.settings.port)/mcp --header \"Authorization: Bearer \($0)\"" }
    }

    private func row<Buttons: View>(_ title: String, _ value: String, mono: Bool, @ViewBuilder buttons: () -> Buttons) -> some View {
        Row(title) {
            Text(value).font(mono ? .body.monospaced() : .body).foregroundStyle(.secondary).padding(.trailing, 4)
            buttons()
        }
    }

    private func copy(_ label: String, _ text: @escaping () -> String?) -> some View { CopyButton(label: label, text: text) }
}

/// Copies, and shows a tick for a moment.
private struct CopyButton: View {
    let label: String
    let text: () -> String?
    @State private var done = false

    var body: some View {
        IconButton(done ? "Copied" : label, done ? "checkmark" : "square.on.square") {
            guard let t = text() else { return }
            NSPasteboard.general.clearContents()
            // Password managers' convention: clipboard histories skip it.
            NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            NSPasteboard.general.setString(t, forType: .string)
            done = true
        }
        .task(id: done) {
            guard done else { return }
            try? await Task.sleep(for: .seconds(1.5))
            done = false
        }
    }
}
