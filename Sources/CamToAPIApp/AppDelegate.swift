import AppKit
import CamCore
import FermiumCore
import FermiumUI
import FermiumUpdates
import Observation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var model: AppModel!
    private var camera: CameraSource?
    private var control: ControlServer?
    private var settings: SettingsWindow!
    private var popup: SnapshotPopup?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let support = CamApp.paths.support
        model = AppModel(.init(
            support: support, store: KeychainStore(service: CamApp.bundleID, label: CamApp.name),
            source: { [self] onActive in
                let source = CameraSource(onActive: onActive)
                camera = source
                return source
            },
            cameras: Cameras.list, access: Permissions.camera))
        let commands = model.commands
        let server = ControlServer(url: ControlSocket.url(support: support)) { request in
            switch await commands.run(request.command, wait: request.wait ?? true,
                                            input: SnapInput(values: request.values, scannedText: request.scannedText), from: .cli) {
            case .success(let data): ControlReply(result: String(decoding: data, as: UTF8.self))
            case .failure(let e): ControlReply(error: e)
            }
        }
        do {
            try server.start()
            control = server
        } catch ControlSocket.Failure.alreadyRunning {
            // Two copies would send everything twice.
            AppLog.warning("app", "another copy is running, quitting")
            exit(0)
        } catch {
            AppLog.error("app", "the command line can't connect: \(error)")
        }
        AppLog.info("app", "\(CamApp.name) \(CamApp.version) started")

        NSApp.mainMenu = Self.mainMenu()

        // Updates need the feed's public key, which the first release adds to Info.plist.
        let updater = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") == nil ? nil : SparkleUpdater(live: true)
        settings = SettingsWindow(panes: Panes.all(model, updater: updater), title: CamApp.name)
        Script.model = model
        Script.showSettings = { [weak self] pane in
            self?.model.refreshCameras()
            self?.settings.show(pane: pane)
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        let popup = SnapshotPopup(anchor: { [weak self] in self?.statusItem.button }, picture: model.history.thumbnailURL)
        self.popup = popup
        model.onSnapshot = { [weak self] record in if let s = self?.model.settings { popup.show(record, s) } }
        showCameraState()
        Task { await model.start() }
    }

    /// Never seen, because the app has no menu bar of its own, but without it Cut, Copy and Paste have no keys in the text fields.
    static func mainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                                     ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        let main = NSMenu()
        for menu in [NSMenu(title: CamApp.name), edit, window] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    /// The outlined camera fills while the real one is on.
    private func showCameraState() {
        let on = withObservationTracking { model.isCameraOn } onChange: { [weak self] in
            Task { @MainActor in self?.showCameraState() }
        }
        let image = NSImage(systemSymbolName: on ? "web.camera.fill" : "web.camera", accessibilityDescription: on ? "Cam to API, camera on" : "Cam to API")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        control?.stop()
        camera?.shutDown()
        Task {
            await model.stop()
            AppLog.info("app", "quit")
            AppLog.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func menuWillOpen(_ menu: NSMenu) { popup?.close() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for entry in MenuModel.entries(model) {
            switch entry {
            case .separator: menu.addItem(.separator())
            case .info(let text):
                let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            case .action(let text, let key, let on, let action):
                let item = ActionItem(title: text, key: key) { [weak self] in self?.perform(action) }
                item.state = on ? .on : .off
                menu.addItem(item)
            }
        }
    }

    private func perform(_ action: MenuModel.Action) {
        switch action {
        case .snap: model.snap(.manual)
        case .timer: model.settings.timerOn.toggle()
        case .schedule: model.settings.cronOn.toggle()
        case .settings:
            model.refreshCameras()
            settings.show()
        case .history: settings.show(pane: "History")
        case .quit: NSApp.terminate(nil)
        }
    }
}

private final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(title: String, key: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() {
        let run = run
        MainActor.assumeIsolated { run() }
    }
}

/// What the menu says, apart from AppKit so tests can read it.
@MainActor
enum MenuModel {
    enum Action { case snap, timer, schedule, history, settings, quit }
    enum Entry { case separator, info(String), action(String, key: String, on: Bool, Action) }

    static func entries(_ model: AppModel) -> [Entry] {
        [.info(summary(model)), .separator,
         .action("Take Snapshot", key: "", on: false, .snap),
         .action("Timer", key: "", on: model.settings.timerOn, .timer),
         .action("Schedule", key: "", on: model.settings.cronOn, .schedule), .separator,
         .action("History…", key: "", on: false, .history),
         .action("Settings…", key: ",", on: false, .settings),
         .action("Quit Cam to API", key: "q", on: false, .quit)]
    }

    static func summary(_ model: AppModel) -> String {
        if let problem = model.problem { return problem }
        if model.settings.destinations.isEmpty { return "No destinations" }
        let waiting = model.queued.values.reduce(0, +)
        if waiting > 0 { return "\(waiting) queued" }
        guard let last = model.records.first else { return "No snapshots yet" }
        return "Last snapshot \(last.taken.formatted(date: .omitted, time: .shortened))"
    }
}
