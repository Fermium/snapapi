import AppKit
import CamCore
import FermiumUI

CamApp.configureLog()
MainActor.assumeIsolated {
    if Snapshotter.run(args: CommandLine.arguments, surfaces: Shots.surfaces) { return }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
