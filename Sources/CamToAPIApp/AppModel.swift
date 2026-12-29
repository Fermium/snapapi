import AppKit
import CamCore
import FermiumCore
import FermiumUI
import Observation
import os
import SwiftUI

/// The app's state, on the main actor. Views read it, and a change to `settings` reaches the rest of the app from here.
@MainActor @Observable
final class AppModel {
    var settings: AppSettings { didSet { if settings != oldValue { changed(from: oldValue) } } }
    var editor: EditorSession { didSet { if editor.edit != settings.edit { settings.edit = editor.edit } } }
    private(set) var cameras: [CameraInfo] = []
    private(set) var access: Access = .notAsked
    private(set) var records: [CaptureRecord] = []
    private(set) var queued: [UUID: Int] = [:]
    private(set) var isCameraOn = false
    private(set) var frame: CGImage?
    private(set) var logo: CGImage?
    private(set) var problem: String?
    private(set) var isTakingPreview = false
    private(set) var shortcutTaken = false

    @ObservationIgnored let vault: Vault
    @ObservationIgnored let history: History
    @ObservationIgnored let deliverer: Deliverer
    @ObservationIgnored private(set) var engine: Engine!
    @ObservationIgnored let api: APIController
    @ObservationIgnored let loginItem: LoginItem
    @ObservationIgnored private let file: SettingsFile
    @ObservationIgnored private let setup: OSAllocatedUnfairLock<CaptureSetup>
    @ObservationIgnored private let listCameras: () -> [CameraInfo]
    @ObservationIgnored private let checkAccess: () -> Access
    @ObservationIgnored private var timers: [Task<Void, Never>] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var started = false

    struct Parts {
        var support: URL
        var store: any SecretStore
        /// Gets a callback for when the camera light goes on or off.
        var source: (@escaping @Sendable (Bool) -> Void) -> any FrameSource
        var cameras: () -> [CameraInfo]
        var access: () -> Access
        var policy = RetryPolicy()
        var live = true
    }

    init(_ parts: Parts) {
        let file = SettingsFile(folder: parts.support)
        let settings = file.load()
        let logo = file.logo().flatMap { try? Pipeline.logo(from: $0) }
        let vault = Vault(store: parts.store)
        let setup = OSAllocatedUnfairLock(initialState: CaptureSetup(settings: settings, logo: logo))
        let relay = Relay()
        let history = History(folder: parts.support.appendingPathComponent("history")) { relay.records($0) }
        self.file = file
        self.settings = settings
        self.logo = logo
        self.vault = vault
        self.setup = setup
        self.history = history
        editor = EditorSession(edit: settings.edit)
        deliverer = Deliverer(folder: parts.support.appendingPathComponent("queue"), sender: HTTPSender(vault: vault), policy: parts.policy) {
            await history.update($0, $1, $2)
        }
        listCameras = parts.cameras
        checkAccess = parts.access
        loginItem = LoginItem(live: parts.live)
        api = APIController(support: parts.support, vault: vault)
        let source = parts.source { relay.camera($0) }
        engine = Engine(source: source, deliverer: deliverer, history: history, setup: { setup.withLock { $0 } }, onFrame: { relay.frame($0) })
        relay.model.withLock { [weak self] in $0 = WeakModel(self) }
        refreshCameras()
        updateLogoAspect()
    }

    /// Carries events from other threads to the main actor, in order.
    private struct WeakModel: Sendable {
        weak var model: AppModel?
        init(_ m: AppModel?) { model = m }
    }

    private final class Relay: Sendable {
        let model = OSAllocatedUnfairLock<WeakModel>(initialState: WeakModel(nil))
        private func send(_ change: @escaping @MainActor (AppModel) -> Void) {
            DispatchQueue.main.async { [model] in
                MainActor.assumeIsolated { if let m = model.withLock({ $0.model }) { change(m) } }
            }
        }
        func records(_ r: [CaptureRecord]) { send { $0.show(r) } }
        func camera(_ on: Bool) { send { $0.isCameraOn = on } }
        func frame(_ f: CGImage) { send { $0.show(f) } }
    }

    // MARK: Life

    func start() async {
        guard !started else { return }
        started = true
        await history.load()
        await deliverer.start(settings.destinations)
        applyTimers()
        applyShortcut()
        api.apply(settings, commands: commands)
    }

    func stop() async {
        timers.forEach { $0.cancel() }
        saveNow()
        await api.stop()
        await deliverer.stop()
    }

    private func changed(from old: AppSettings) {
        setup.withLock { [settings] in $0.settings = settings }
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { saveNow() }
        }
        guard started else { return }
        if settings.destinations != old.destinations {
            let list = settings.destinations
            Task { await deliverer.update(list); await countQueue() }
        }
        if (settings.timerOn, settings.timerSeconds, settings.cronOn, settings.cron) != (old.timerOn, old.timerSeconds, old.cronOn, old.cron) { applyTimers() }
        if settings.shortcut != old.shortcut { applyShortcut() }
        if (settings.httpOn, settings.mcpOn, settings.port) != (old.httpOn, old.mcpOn, old.port) { api.apply(settings, commands: commands) }
    }

    private func saveNow() {
        do { try file.save(settings) } catch { AppLog.error("app", "can't save settings.json") }
    }

    // MARK: Camera

    func refreshCameras() {
        cameras = listCameras()
        access = checkAccess()
    }

    /// The chosen camera, or the first one when the choice is automatic.
    var camera: CameraInfo? {
        guard let id = settings.cameraID else { return cameras.first }
        return cameras.first { $0.id == id }
    }

    func choose(camera id: String?) {
        settings.cameraID = id
        settings.cameraName = cameras.first { $0.id == id }?.name
        if let f = settings.format, let camera, !camera.formats.contains(f) { settings.format = nil }
    }

    func allowCamera() {
        if access == .denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
            return
        }
        Task {
            _ = await CameraSource.allowed()
            refreshCameras()
        }
    }

    func snap(_ trigger: Trigger) { Task { _ = try? await snapNow(trigger) } }

    /// Every trigger comes through here, so the menu shows a failure even when nobody was watching.
    func snapNow(_ trigger: Trigger, wait: Bool = false) async throws -> CaptureRecord? {
        do {
            let record = try await engine.snap(trigger, wait: wait)
            problem = nil
            return record
        } catch {
            problem = (error as? CaptureError)?.message ?? "The capture failed"
            throw error
        }
    }

    func takePreview() {
        guard !isTakingPreview else { return }
        isTakingPreview = true
        Task {
            do {
                _ = try await engine.preview()
                problem = nil
            } catch { problem = (error as? CaptureError)?.message ?? "The capture failed" }
            isTakingPreview = false
        }
    }

    private func show(_ f: CGImage) {
        frame = f
        updateLogoAspect()
    }

    private func show(_ r: [CaptureRecord]) {
        records = r
        Task { await countQueue() }
    }

    func load(_ f: CGImage, _ r: [CaptureRecord]) {
        show(f)
        records = r
        queued = Dictionary(grouping: r.flatMap(\.sends).filter { $0.delivery.state == .queued }, by: \.destination).mapValues(\.count)
    }

    private func countQueue() async {
        var out: [UUID: Int] = [:]
        for d in settings.destinations { out[d.id] = await deliverer.queued(for: d.id) }
        if out != queued { queued = out }
    }

    // MARK: Logo

    private var frameSize: CGSize {
        if let frame { return CGSize(width: frame.width, height: frame.height) }
        let f = settings.format ?? camera?.formats.first
        return CGSize(width: f?.width ?? 16, height: f?.height ?? 9)
    }

    private func geometry(_ image: CGImage) -> LogoGeometry {
        LogoGeometry(frame: frameSize, logo: CGSize(width: image.width, height: image.height))
    }

    private func updateLogoAspect() {
        let aspect = logo.map { geometry($0).aspect }
        if editor.logoAspect != aspect { editor.logoAspect = aspect }
    }

    func setLogo(_ data: Data) throws {
        let image = try Pipeline.logo(from: data)
        try file.saveLogo(data)
        logo = image
        setup.withLock { $0.logo = image }
        updateLogoAspect()
        editor.edit.logo = geometry(image).initial(crop: editor.edit.crop)
    }

    func removeLogo() {
        editor.edit.logo = nil
        logo = nil
        setup.withLock { $0.logo = nil }
        try? file.saveLogo(nil)
        updateLogoAspect()
    }

    // MARK: Triggers

    private func applyTimers() {
        timers.forEach { $0.cancel() }
        timers = []
        if settings.timerOn {
            timers.append(Schedule.run(next: Schedule.timer(every: settings.timerSeconds)) { [weak self] in _ = try? await self?.snapNow(.timer) })
        }
        if settings.cronOn, let cron = try? Cron(settings.cron) {
            timers.append(Schedule.run(next: { cron.next(after: $0) }) { [weak self] in _ = try? await self?.snapNow(.cron) })
        }
    }

    private func applyShortcut() {
        hotKey?.unregister()
        hotKey = settings.shortcut.flatMap { HotKey($0) { [weak self] in self?.snap(.shortcut) } }
        shortcutTaken = settings.shortcut != nil && hotKey == nil
    }

    // MARK: Destinations

    func save(_ draft: DestinationDraft) async throws {
        let (destination, secrets) = try draft.validated()
        try await vault.save(secrets, for: destination.id)
        if let i = settings.destinations.firstIndex(where: { $0.id == destination.id }) {
            settings.destinations[i] = destination
        } else {
            settings.destinations.append(destination)
        }
        // The new address first: a retry must not use the old one.
        await deliverer.update(settings.destinations)
        await deliverer.retryNow(destination.id)
    }

    func delete(_ destination: Destination) {
        settings.destinations.removeAll { $0.id == destination.id }
        Task { try? await vault.save(nil, for: destination.id) }
    }

    func clearHistory() { Task { await history.clear() } }

    // MARK: Commands

    var commands: Commands { Commands(model: self) }
}

/// The one door for the CLI, the HTTP API and MCP. It reads and it snaps: it can't change settings or show destination secrets.
struct Commands: Sendable {
    weak var model: AppModel?

    func run(_ name: CommandName, wait: Bool = true, from trigger: Trigger) async -> Result<Data, CommandError> {
        guard let model else { return .failure(CommandError(code: "quitting", message: "Cam to API is quitting")) }
        do {
            switch name {
            case .snap:
                guard let record = try await model.snapNow(trigger, wait: wait) else { throw CaptureError.busy }
                return .success(try WireJSON.encode(CaptureReport(record)))
            case .status: return .success(try WireJSON.encode(await model.status()))
            case .history: return .success(try WireJSON.encode(CaptureList(captures: await model.history.records.map(CaptureReport.init))))
            case .destinations:
                var out: [DestinationReport] = []
                for d in await model.settings.destinations { out.append(DestinationReport(d, queued: await model.deliverer.queued(for: d.id))) }
                return .success(try WireJSON.encode(DestinationList(destinations: out)))
            case .token:
                guard trigger == .cli else { return .failure(CommandError(code: "not_found", message: "Not available here")) }
                return .success(try WireJSON.encode(TokenReport(token: try await model.vault.apiToken())))
            }
        } catch let e as CaptureError {
            return .failure(CommandError(code: e.rawValue, message: e.message))
        } catch {
            AppLog.error("app", "\(name.rawValue) failed: \(error)")
            return .failure(CommandError(code: "internal", message: "Something went wrong, see the log"))
        }
    }
}

extension AppModel {
    var nextRun: Date? {
        settings.cronOn ? (try? Cron(settings.cron))?.next(after: Date()) : nil
    }

    func status() async -> StatusReport {
        refreshCameras()
        let access = switch access { case .granted: "allowed"; case .denied: "denied"; case .notAsked: "not asked" }
        return StatusReport(
            version: CamApp.version, capturing: await engine.isBusy,
            camera: .init(name: camera?.name ?? settings.cameraName, format: settings.format?.title ?? "automatic", access: access),
            triggers: .init(timer_seconds: settings.timerOn ? settings.timerSeconds : nil, cron: settings.cronOn ? settings.cron : nil,
                            next: nextRun, shortcut: settings.shortcut?.displayString),
            destinations: settings.destinations.count, queued: await deliverer.queued, last: await history.records.first.map(CaptureReport.init), problem: problem)
    }
}
