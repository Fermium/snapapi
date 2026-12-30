import AppKit
import CamCore
import SwiftUI
import Testing
@testable import CamToAPIApp

/// Real mouse events on the real editor, in a clear window parked far outside every display.
@MainActor
@Suite(.serialized) struct EditorMouseTests {
    private static let space = CGSize(width: 640, height: 360)

    /// Shows a view in a parked window and drags across it, between points counted from its top left.
    private func drag<V: View>(on view: V, from a: CGPoint, to b: CGPoint) async throws {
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
    }

    /// What a plain view with a drag gesture gets here, as translations. A whole drag ends at 100, 100.
    private func plainDrag() async throws -> [CGSize] {
        final class Box { var moves: [CGSize] = [] }
        let box = Box()
        let view = Color.black.gesture(DragGesture(minimumDistance: 0).onChanged { box.moves.append($0.translation) })
        try await drag(on: view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 200))
        return box.moves
    }

    /// Square, wide and tall: the empty space around the picture is different in each.
    @Test(arguments: [(1000, 1000), (1920, 1080), (900, 1600), (3000, 600)]) func aMaskAppearsUnderThePointer(_ width: Int, _ height: Int) async throws {
        let plain = try await plainDrag()
        guard plain.last == CGSize(width: 100, height: 100) else {
            print("skipped: this machine doesn't give a parked window a whole drag, only \(plain)")
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cam-mouse-\(UUID().uuidString)")
        let model = AppModel(.init(support: folder, store: MemoryStore(), source: { _ in SyntheticFrameSource() }, cameras: { [] }, access: { .granted }, live: false))
        model.load(SyntheticFrameSource.quadrants(width: width, height: height)!, [])
        model.editor.tool = .mask
        let picture = EditorCanvas.pictureFrame(CGSize(width: width, height: height), in: Self.space)
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: picture.minX + x * picture.width, y: picture.minY + y * picture.height) }
        try await drag(on: EditorCanvas(model: model, frame: model.frame!), from: at(0.1, 0.2), to: at(0.4, 0.6))
        let r = try #require(model.editor.edit.masks.first, "a plain view got \(plain), the editor made no mask, dragging \(model.editor.isDragging)").rect
        for (got, wanted) in [(r.x, 0.1), (r.y, 0.2), (r.maxX, 0.4), (r.maxY, 0.6)] { #expect(abs(got - wanted) < 0.02, "\(r)") }
    }
}
