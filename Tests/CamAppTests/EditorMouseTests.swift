import AppKit
import CamCore
import SwiftUI
import Testing
@testable import CamToAPIApp

/// Real mouse events on the real editor, in a clear window parked far outside every display.
@MainActor
@Suite(.serialized) struct EditorMouseTests {
    /// Drags between two points given as fractions of the picture, and returns the mask that made.
    private func drag(_ width: Int, _ height: Int, from a: CGPoint, to b: CGPoint) async throws -> UnitRect {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cam-mouse-\(UUID().uuidString)")
        let model = AppModel(.init(support: folder, store: MemoryStore(), source: { _ in SyntheticFrameSource() }, cameras: { [] }, access: { .granted }, live: false))
        model.load(SyntheticFrameSource.quadrants(width: width, height: height)!, [])
        model.editor.tool = .mask
        let size = CGSize(width: 640, height: 360)
        let host = NSHostingView(rootView: EditorCanvas(model: model, frame: model.frame!).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // SwiftUI ignores the mouse in a window that isn't ordered in.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -20_000, y: -10_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let picture = EditorCanvas.pictureFrame(CGSize(width: width, height: height), in: size)
        func send(_ kind: NSEvent.EventType, _ p: CGPoint) async throws {
            let at = NSPoint(x: picture.minX + p.x * picture.width, y: size.height - (picture.minY + p.y * picture.height))
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            try await Task.sleep(for: .milliseconds(30))
        }
        try await send(.leftMouseDown, a)
        try await send(.leftMouseDragged, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
        try await send(.leftMouseDragged, b)
        try await send(.leftMouseUp, b)
        #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        return try #require(model.editor.edit.masks.first).rect
    }

    /// Square, wide and tall: the empty space around the picture is different in each.
    @Test(arguments: [(1000, 1000), (1920, 1080), (900, 1600), (3000, 600)]) func aMaskAppearsUnderThePointer(_ width: Int, _ height: Int) async throws {
        let r = try await drag(width, height, from: CGPoint(x: 0.1, y: 0.2), to: CGPoint(x: 0.4, y: 0.6))
        for (got, wanted) in [(r.x, 0.1), (r.y, 0.2), (r.maxX, 0.4), (r.maxY, 0.6)] { #expect(abs(got - wanted) < 0.02, "\(r)") }
    }
}
