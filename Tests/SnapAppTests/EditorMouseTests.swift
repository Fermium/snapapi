import AppKit
import SnapCore
import SwiftUI
import Testing
@testable import SnapAPIApp

/// Real mouse events on the real editor, in a clear window parked far outside every display.
@MainActor
@Suite(.serialized) struct EditorMouseTests {
    private static let space = CGSize(width: 640, height: 360)

    /// Shows a view in a parked window and drags across it, between points counted from its top left.
    private func drag<V: View>(on view: V, from a: CGPoint, to b: CGPoint, then: [(key: UInt16, shift: Bool)] = []) async throws {
        let size = Self.space
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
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
        try await Task.sleep(for: .milliseconds(100))
        #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        for (kind, p) in [(NSEvent.EventType.leftMouseDown, a), (.leftMouseDragged, middle), (.leftMouseDragged, b), (.leftMouseUp, b)] {
            window.sendEvent(NSEvent.mouseEvent(with: kind, location: NSPoint(x: p.x, y: size.height - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            try await Task.sleep(for: .milliseconds(30))
        }
        for (key, shift) in then {
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)!)
        }
    }

    /// Square, wide and tall: the empty space around the picture is different in each.
    @Test(arguments: [(1000, 1000), (1920, 1080), (900, 1600), (3000, 600)]) func aMaskAppearsUnderThePointer(_ width: Int, _ height: Int) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cam-mouse-\(UUID().uuidString)")
        let model = AppModel(.init(support: folder, store: MemoryStore(), source: { _ in SyntheticFrameSource() }, cameras: { [] }, access: { .granted }, live: false))
        model.load(SyntheticFrameSource.quadrants(width: width, height: height)!, [])
        model.editor.tool = .mask
        let picture = EditorCanvas.pictureFrame(CGSize(width: width, height: height), in: Self.space)
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: picture.minX + x * picture.width, y: picture.minY + y * picture.height) }
        try await drag(on: EditorCanvas(model: model, frame: model.frame!), from: at(0.1, 0.2), to: at(0.4, 0.6))
        let r = try #require(model.editor.edit.masks.first).rect
        for (got, wanted) in [(r.x, 0.1), (r.y, 0.2), (r.maxX, 0.4), (r.maxY, 0.6)] { #expect(abs(got - wanted) < 0.02, "\(r)") }
    }

    /// A click gives the picture the keyboard: arrows nudge by pixels, Delete deletes.
    @Test func keysWorkAfterAClick() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cam-mouse-\(UUID().uuidString)")
        let model = AppModel(.init(support: folder, store: MemoryStore(), source: { _ in SyntheticFrameSource() }, cameras: { [] }, access: { .granted }, live: false))
        model.load(SyntheticFrameSource.quadrants(width: 1000, height: 1000)!, [])
        model.editor.tool = .mask
        let picture = EditorCanvas.pictureFrame(CGSize(width: 1000, height: 1000), in: Self.space)
        let a = CGPoint(x: picture.minX + 50, y: picture.minY + 50), b = CGPoint(x: picture.minX + 100, y: picture.minY + 100)
        let view = EditorCanvas(model: model, frame: model.frame!)
        try await drag(on: view, from: a, to: b)
        let before = try #require(model.editor.edit.masks.first).rect
        // Right, down with Shift. The click lands inside the mask, so it moves by nothing and keeps the selection.
        let inside = CGPoint(x: picture.minX + 75, y: picture.minY + 75)
        try await drag(on: view, from: inside, to: inside, then: [(124, false), (125, true)])
        let after = try #require(model.editor.edit.masks.first).rect
        #expect(abs(after.x - before.x - 0.001) < 1e-9)
        #expect(abs(after.y - before.y - 0.01) < 1e-9)
        try await drag(on: view, from: inside, to: inside, then: [(51, false)])
        #expect(model.editor.edit.masks.isEmpty)
    }
}
