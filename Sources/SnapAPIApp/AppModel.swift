import AppKit
import SnapCore
import FermiumAPI
import FermiumCore
import FermiumUI
import Observation
import os
import SwiftUI

/// The app's state, on the main actor. Views read it, and a change to `settings` reaches the rest of the app from here.
@MainActor @Observable
final class AppModel {
    var settings: AppSettings { didSet { if settings != oldValue { changed(from: oldValue) } } }
    var editor: EditorSession {
        didSet {
            if editor.edit != settings.edit { settings.edit = editor.edit }
            if editor.edit.turns != oldValue.edit.turns { turnFrame() }
        }
    }
    private(set) var cameras: [CameraInfo] = []
    private(set) var access: Access = .notAsked
    private(set) var records: [CaptureRecord] = []
    private(set) var queued: [UUID: Int] = [:]
    private(set) var queueItems: [QueueItem] = []
    private(set) var isCameraOn = false
    /// The camera's last picture as it came, and turned the way the editor and the snapshots have it.
    private(set) var cameraFrame: CGImage?
    private(set) var frame: CGImage?
    private(set) var logo: CGImage?
    private(set) var problem: String?
    private(set) var isTakingPreview = false
    private(set) var shortcutTaken = false
    private(set) var isFormOpen = false
    /// Called with each new snapshot once it is on its way, and again as its sends change.
    @ObservationIgnored var onSnapshot: (CaptureRecord) -> Void = { _ in }
    @ObservationIgnored private var shownLast: UUID?
    @ObservationIgnored private var known: Set<UUID>?

    @ObservationIgnored let vault: Vault
    @ObservationIgnored let history: History
    @ObservationIgnored let deliverer: Deliverer
    @ObservationIgnored private(set) var engine: Engine!
    @ObservationIgnored let api: APIController
    @ObservationIgnored let scanner: any BarcodeScanning
    @ObservationIgnored private let sender: AnySender
    @ObservationIgnored let loginItem: LoginItem
    @ObservationIgnored private let counter: Counter
    @ObservationIgnored private let file: SettingsFile
    @ObservationIgnored private let setup: OSAllocatedUnfairLock<CaptureSetup>
    @ObservationIgnored private let listCameras: () -> [CameraInfo]
    @ObservationIgnored private let checkAccess: () -> Access
    @ObservationIgnored private var timers: [Task<Void, Never>] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var grantTimer: Task<Void, Never>?

    struct Parts {
        var support: URL
        var store: any SecretStore
        /// Gets a callback for when the camera light goes on or off.
        var source: (@escaping @Sendable (Bool) -> Void) -> any FrameSource
        var cameras: () -> [CameraInfo]
        var access: () -> Access
        var scanner: any BarcodeScanning = BuBuCode()
        /// Shows the form. Replaced in tests, which must not open windows.
        var showForm: @MainActor (FormController) -> Void = { $0.show() }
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
        scanner = parts.scanner
        let sender = AnySender(vault: vault)
        self.sender = sender
        deliverer = Deliverer(folder: parts.support.appendingPathComponent("queue"), sender: sender, policy: parts.policy) {
            await history.update($0, $1, $2)
        }
        listCameras = parts.cameras
        checkAccess = parts.access
        loginItem = LoginItem(live: parts.live)
        api = APIController(support: parts.support, vault: vault)
        let source = parts.source { relay.camera($0) }
        let counter = Counter(file: parts.support.appendingPathComponent("counter"))
        self.counter = counter
        engine = Engine(source: source, deliverer: deliverer, history: history, counter: counter,
                        asker: FormPresenter(scanner: parts.scanner, show: parts.showForm), setup: { setup.withLock { $0 } }, onFrame: { relay.frame($0) })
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
        watchGrant()
        await noteOldValues()
    }

    func stop() async {
        timers.forEach { $0.cancel() }
        saveNow()
        await api.stop()
        await deliverer.stop()
    }

    private func changed(from old: AppSettings) {
        setup.withLock { [settings] in $0.settings = settings }
        if settings.cameraID != old.cameraID { noteCameraName() }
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
        if settings.grantEnds != old.grantEnds { watchGrant() }
        if (settings.httpOn, settings.mcpOn, settings.port) != (old.httpOn, old.mcpOn, old.port) { api.apply(settings, commands: commands) }
    }

    private func saveNow() {
        do { try file.save(settings) } catch { AppLog.error("app", "can't save settings.json") }
    }

    // MARK: Camera

    func refreshCameras() {
        cameras = listCameras()
        access = checkAccess()
        noteCameraName()
    }

    /// The chosen camera, or the first one when the choice is automatic.
    var camera: CameraInfo? {
        guard let id = settings.cameraID else { return cameras.first }
        return cameras.first { $0.id == id }
    }

    private func noteCameraName() {
        let name = camera?.name ?? settings.cameraName ?? ""
        setup.withLock { $0.cameraName = name }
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
    func snapNow(_ trigger: Trigger, input: SnapInput = SnapInput(), wait: Bool = false) async throws -> CaptureRecord? {
        // Which camera is the automatic one can change when one is plugged in.
        noteCameraNameIfAutomatic()
        do {
            let record = try await engine.snap(trigger, input: input, wait: wait)
            problem = nil
            return record
        } catch let error as InputError {
            // The caller's mistake, not the camera's.
            throw error
        } catch {
            problem = (error as? CaptureError)?.message ?? "The capture failed"
            throw error
        }
    }

    private func noteCameraNameIfAutomatic() { if settings.cameraID == nil { refreshCameras() } }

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
        cameraFrame = f
        turnFrame()
    }

    private func turnFrame() {
        frame = cameraFrame.flatMap { Pipeline.turned($0, editor.edit.turns) }
        updateLogoAspect()
    }

    /// The logo keeps its place in the picture, and shrinks if it no longer fits.
    func turn(to turns: Int) {
        guard turns != editor.edit.turns else { return }
        editor.edit.turn(to: turns)
        editor.fitLogo()
    }

    private func show(_ r: [CaptureRecord]) {
        records = r
        isFormOpen = r.contains { $0.hold == .form }
        let ready = r.filter { $0.hold == nil }
        // What was there at launch is old news.
        if known == nil { known = Set(ready.map(\.id)) }
        if let newest = ready.first, known?.insert(newest.id).inserted == true || newest.id == shownLast {
            shownLast = newest.id
            onSnapshot(newest)
        }
        Task { await countQueue() }
    }

    func load(_ f: CGImage, _ r: [CaptureRecord]) {
        show(f)
        records = r
        queued = Dictionary(grouping: r.flatMap(\.sends).filter { $0.delivery.state == .queued }, by: \.destination).mapValues(\.count)
    }

    func countQueue() async {
        let items = await deliverer.waiting
        if items != queueItems { queueItems = items }
        let out = Dictionary(grouping: items, by: \.destination).mapValues(\.count)
        if out != queued { queued = out }
    }

    // MARK: Logo

    private var frameSize: CGSize {
        if let frame { return CGSize(width: frame.width, height: frame.height) }
        let f = settings.format ?? camera?.formats.first
        let size = CGSize(width: f?.width ?? 16, height: f?.height ?? 9)
        return editor.edit.turns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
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

    var logoFile: URL { file.folder.appendingPathComponent("logo.png") }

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
        let (destination, secrets) = try draft.validated(formKeys: settings.form.keys)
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

    func delete(_ destination: Destination) { Task { await deleteNow(destination) } }

    func deleteNow(_ destination: Destination) async {
        settings.destinations.removeAll { $0.id == destination.id }
        try? await vault.save(nil, for: destination.id)
    }

    /// The first builds didn't note which headers have a value. This looks once, in the background.
    private func noteOldValues() async {
        for d in settings.destinations where d.kind == .url && d.valued.isEmpty && !d.hasQuery && !d.headers.isEmpty {
            guard let secrets = try? await vault.secrets(for: d), let i = settings.destinations.firstIndex(where: { $0.id == d.id }) else { continue }
            settings.destinations[i].hasQuery = secrets.query != nil
            settings.destinations[i].valued = Set(secrets.headers.filter { !$0.value.isEmpty }.keys)
        }
    }

    /// Saves a picture for a script. A name that is taken is refused, also when it was free a moment ago.
    func savePicture(to file: URL, _ encoding: Encoding) async throws {
        let image = try await engine.picture()
        try await Task.detached {
            let data = try Pipeline.encode(image, encoding)
            do { try data.write(to: file, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists { throw ScriptError("That file exists already") } catch {
                throw ScriptError("Can't write the file")
            }
        }.value
    }

    // MARK: Form

    func save(_ field: FormField) throws {
        let others = Set(settings.form.fields.filter { $0.id != field.id }.map(\.key))
        let ready = try field.validated(others: others)
        if let i = settings.form.fields.firstIndex(where: { $0.id == ready.id }) {
            settings.form.fields[i] = ready
        } else {
            settings.form.fields.append(ready)
        }
    }

    func delete(_ field: FormField) { settings.form.fields.removeAll { $0.id == field.id } }

    func move(_ field: FormField, by step: Int) {
        guard let i = settings.form.fields.firstIndex(where: { $0.id == field.id }), settings.form.fields.indices.contains(i + step) else { return }
        settings.form.fields.swapAt(i, i + step)
    }

    /// Which destinations use a form field in a template.
    func users(of key: String) -> [Destination] { settings.destinations.filter { $0.formKeys.contains(key) } }

    /// Made up values for the live examples, with the real camera, size and time.
    var exampleFacts: SnapFacts {
        let full = frame.map { ($0.width, $0.height) } ?? (Int(frameSize.width), Int(frameSize.height))
        let size = full.0 > 16 ? editor.edit.crop.pixels(width: full.0, height: full.1).size : CGSize(width: 1920, height: 1080)
        return SnapFacts(id: UUID(uuidString: "3F2A6C1E-8B4D-4E57-9A10-6D2C5B7E8F90")!, taken: Date(), width: Int(size.width), height: Int(size.height),
                         camera: camera?.name ?? settings.cameraName ?? "Camera", trigger: .manual, counter: counter.last + 1, form: settings.form.examples)
    }

    func clearHistory() { Task { await history.clear() } }

    /// Sends a drawn test picture to one destination, once and outside the queue. Returns the server's answer or the file's name.
    func test(_ destination: Destination) async throws(CommandError) -> String {
        guard let card = SyntheticFrameSource.quadrants(width: 640, height: 360),
              let data = try? Pipeline.encode(card, destination.encoding) else { throw CommandError(code: "internal", message: "Can't make the test picture") }
        var facts = exampleFacts
        facts.id = UUID()
        (facts.width, facts.height) = (640, 360)
        switch await sender.send(Parcel(capture: facts.id, taken: facts.taken, format: destination.encoding.format, facts: facts), image: data, to: destination) {
        case .sent(let status): return "HTTP \(status)"
        case .saved(let path): return path
        case .retry(let reason, _), .failed(let reason): throw CommandError(code: "send_failed", message: reason)
        }
    }

    // MARK: Commands

    /// Ends a 45 minute permission on time also in the Settings window, not only when someone asks.
    private func watchGrant() {
        grantTimer?.cancel()
        guard settings.grant == .timed, let ends = settings.grantEnds else { return }
        grantTimer = Task { [weak self] in
            while !Task.isCancelled, ends.timeIntervalSinceNow > 0 { try? await Task.sleep(for: .seconds(min(ends.timeIntervalSinceNow, 30))) }
            if !Task.isCancelled { self?.allowChanges(.off) }
        }
    }

    func allowChanges(_ grant: SettingsGrant) {
        settings.grantEnds = grant == .timed ? Date().addingTimeInterval(SettingsGrant.length) : nil
        settings.grant = grant
        AppLog.info("api", "changing settings over the API and MCP: \(grant.rawValue)")
    }

    var commands: Commands { Commands(model: self) }
}

/// The one door for the CLI, the HTTP API and MCP. It reads and it snaps: it can't change settings or show destination secrets.
struct Commands: Sendable {
    weak var model: AppModel?

    /// For Apple events, which want the record itself. Slow servers don't keep the caller: after `patience` it gets what is known.
    func snapForEvent(_ input: SnapInput, patience: TimeInterval = 20) async -> Result<CaptureRecord, CommandError> {
        guard let model else { return .failure(CommandError(code: "quitting", message: "SnapAPI is quitting")) }
        do {
            guard let record = try await model.snapNow(.event, input: input) else { throw CaptureError.busy }
            let end = Date().addingTimeInterval(patience)
            var latest = record
            while latest.hold == nil, latest.sends.contains(where: { $0.delivery.state == .sending }), Date() < end {
                try await Task.sleep(for: .milliseconds(50))
                latest = await model.history.record(record.id) ?? latest
            }
            return .success(latest)
        } catch { return .failure(Self.explain(error, "take snapshot")) }
    }

    private static func explain(_ error: Error, _ name: String) -> CommandError {
        if let e = error as? CaptureError { return CommandError(code: e.rawValue, message: e.message) }
        if let e = error as? InputError { return CommandError(code: e.code, message: e.message) }
        if let e = error as? CommandError { return e }
        AppLog.error("app", "\(name) failed: \(error)")
        return CommandError(code: "internal", message: "Something went wrong, see the log")
    }

    func run(_ name: CommandName, wait: Bool = true, input: SnapInput = SnapInput(), body: JSONValue = .object([]), from trigger: Trigger) async -> Result<Data, CommandError> {
        guard let model else { return .failure(CommandError(code: "quitting", message: "SnapAPI is quitting")) }
        do {
            switch name {
            case .snap:
                guard let record = try await model.snapNow(trigger, input: input, wait: wait) else { throw CaptureError.busy }
                return .success(try WireJSON.encode(CaptureReport(record)))
            case .status: return .success(try WireJSON.encode(await model.status()))
            case .history: return .success(try WireJSON.encode(CaptureList(captures: await model.history.records.map(CaptureReport.init))))
            case .destinations:
                var out: [DestinationReport] = []
                for d in await model.settings.destinations { out.append(DestinationReport(d, queued: await model.deliverer.queued(for: d.id))) }
                return .success(try WireJSON.encode(DestinationList(destinations: out)))
            case .settings, .updateSettings, .saveDestination, .deleteDestination, .saveFormField, .deleteFormField:
                return .success(Data(try await model.settingsAPI(name, body).serialized().utf8))
            case .token:
                guard trigger == .cli else { return .failure(CommandError(code: "not_found", message: "Not available here")) }
                return .success(try WireJSON.encode(TokenReport(token: try await model.vault.apiToken())))
            }
        } catch { return .failure(Self.explain(error, name.rawValue)) }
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
            version: SnapApp.version, capturing: await engine.isBusy,
            camera: .init(name: camera?.name ?? settings.cameraName, format: settings.format?.title ?? "automatic", access: access),
            triggers: .init(timer_seconds: settings.timerOn ? settings.timerSeconds : nil, cron: settings.cronOn ? settings.cron : nil,
                            next: nextRun, shortcut: settings.shortcut?.displayString),
            form: .init(settings.form, open: await engine.isFormOpen), destinations: settings.destinations.count, queued: await deliverer.queued, last: await history.records.first.map(CaptureReport.init), problem: problem)
    }
}
