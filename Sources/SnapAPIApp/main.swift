import AppKit
import SnapCore
import FermiumUI

MainActor.assumeIsolated {
    if ScriptTests.run(CommandLine.arguments) { return }
    if Snapshotter.run(args: CommandLine.arguments, surfaces: Shots.surfaces) { return }
    // Only now: the pretend modes above must not write to the user's log.
    SnapApp.configureLog()
    let app = SnapApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
