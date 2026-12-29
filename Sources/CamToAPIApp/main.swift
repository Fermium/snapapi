import AppKit
import CamCore
import FermiumUI

MainActor.assumeIsolated {
    if ScriptTests.run(CommandLine.arguments) { return }
    if Snapshotter.run(args: CommandLine.arguments, surfaces: Shots.surfaces) { return }
    // Only now: the pretend modes above must not write to the user's log.
    CamApp.configureLog()
    let app = CamApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
