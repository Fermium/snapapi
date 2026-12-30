import FermiumTesting
import Foundation
import Testing

@Suite struct CopyTests {
    @Test func userFacingStringsFollowTheCopyRules() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var files: [URL] = []
        while let url = walker.nextObject() as? URL {
            if url.pathExtension == "swift" { files.append(url) }
        }
        // The first six are copycheck's own, which CI runs.
        let markers = ["View", "Pane", "Window", "Menu", "Settings", "About", "/UI/", "AppDelegate", "Engine.swift", "Destination.swift", "CommandLineTool"]
        let ui = files.filter { file in markers.contains { file.path.contains($0) } }
        let violations = CopyRules.check(sources: files, uiFiles: ui)
        #expect(violations.isEmpty, "\(violations.map(\.description).joined(separator: "\n"))")
    }
}
