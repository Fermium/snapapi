import AppKit
import SnapCore
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

/// Crop and turn, masks and logo, one at a time, on the last frame.
struct EditorPane: View {
    @Bindable var model: AppModel
    @State private var choosing = false
    @State private var logoProblem: String?

    static let canvasHeight: CGFloat = 360

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Style.table
                if let frame = model.frame {
                    EditorCanvas(model: model, frame: frame)
                } else {
                    empty
                }
            }
            .frame(width: Style.paneWidth, height: Self.canvasHeight)
            tools
        }
        .frame(width: Style.paneWidth)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.png]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try model.setLogo(Data(contentsOf: url))
                logoProblem = nil
            } catch { logoProblem = "That file isn't a PNG" }
        }
    }

    /// Nothing to edit until there is a frame. The one button takes it.
    private var empty: some View {
        VStack(spacing: 12) {
            Button { model.takePreview() } label: {
                Image(systemName: "camera")
                    .font(.system(size: 22))
                    .foregroundStyle(Color(white: 0.92))
                    .frame(width: 64, height: 64)
                    .background(Color(white: 0.24), in: .circle)
            }
            .buttonStyle(.plain)
            .disabled(model.isTakingPreview)
            .accessibilityLabel("Take a picture to edit")
            .help("Take a picture to edit")
            Text(model.isTakingPreview ? "Starting the camera" : model.problem ?? "Take a picture to edit")
                .font(.callout)
                .foregroundStyle(Color(white: 0.72))
        }
    }

    private var tools: some View {
        HStack(spacing: 4) {
            tool(.crop, "Crop", "crop")
            tool(.mask, "Masks", "rectangle.fill")
            tool(.logo, "Logo", "seal")
            Spacer(minLength: 12)
            Text(status)
                .font(.callout.monospacedDigit())
                .foregroundStyle(logoProblem != nil && model.editor.tool == .logo ? AnyShapeStyle(Style.failure) : AnyShapeStyle(.secondary))
                .lineLimit(1)
            Spacer(minLength: 12)
            actions
            Divider().frame(height: 16).padding(.horizontal, 4)
            IconButton("Take a new picture", "camera") { model.takePreview() }.disabled(model.isTakingPreview)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    private func tool(_ t: EditorTool, _ label: String, _ symbol: String) -> some View {
        IconButton(label, symbol, isOn: model.editor.tool == t) { model.editor.tool = t }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.editor.tool {
        case .crop:
            IconButton("Turn the picture right", "rotate.right") { model.turn(to: model.editor.edit.turns + 1) }.disabled(model.frame == nil)
            IconButton("Show the whole picture", "arrow.up.left.and.arrow.down.right") {
                model.editor.edit.crop = .full
                model.editor.fitLogo()
            }
            .disabled(model.editor.edit.crop == .full)
        case .mask:
            IconButton("Add a mask", "plus") { model.editor.addMask() }.disabled(model.frame == nil)
            IconButton("Delete the mask", "trash") { model.editor.deleteMask() }.disabled(model.editor.selectedMask == nil)
        case .logo:
            IconButton(model.logo == nil ? "Add a PNG logo" : "Replace the logo", "plus") { choosing = true }
            IconButton("Remove the logo", "trash") { model.removeLogo() }.disabled(model.logo == nil)
        }
    }

    private var status: String {
        let edit = model.editor.edit
        switch model.editor.tool {
        case .crop:
            guard let frame = model.frame else { return "" }
            let size = edit.crop.pixels(width: frame.width, height: frame.height)
            return "\(Int(size.width)) × \(Int(size.height))"
        case .mask: return edit.masks.isEmpty ? "Drag to cover an area" : edit.masks.count == 1 ? "1 mask" : "\(edit.masks.count) masks"
        case .logo: return logoProblem ?? (model.logo == nil ? "No logo" : "")
        }
    }
}

/// The frame with everything drawn on it, and the drags.
struct EditorCanvas: View {
    @Bindable var model: AppModel
    let frame: CGImage

    private static let margin: CGFloat = 16

    /// Where the picture is drawn: as large as fits, in the middle.
    static func pictureFrame(_ picture: CGSize, in space: CGSize) -> CGRect {
        let scale = min((space.width - 2 * margin) / picture.width, (space.height - 2 * margin) / picture.height)
        let size = CGSize(width: picture.width * scale, height: picture.height * scale)
        return CGRect(x: (space.width - size.width) / 2, y: (space.height - size.height) / 2, width: size.width, height: size.height)
    }

    var body: some View {
        GeometryReader { space in
            let place = Self.pictureFrame(CGSize(width: frame.width, height: frame.height), in: space.size), size = place.size
            picture(size)
                .frame(width: size.width, height: size.height)
                // A little larger than the picture, so handles on its edge can be grabbed from both sides.
                .overlay { EditorInput(size: size, onMouse: mouse, onKey: key).padding(-EditorInput.reach) }
                .position(x: space.size.width / 2, y: space.size.height / 2)
        }
        .accessibilityElement()
        .accessibilityLabel("Picture")
        .accessibilityHint("Arrow keys move the selection")
    }

    private func mouse(_ event: EditorInput.Mouse) {
        switch event {
        case .down(let p, let reach): model.editor.begin(x: p.x, y: p.y, reachX: reach.width, reachY: reach.height)
        case .drag(let p): model.editor.move(x: p.x, y: p.y)
        case .up: model.editor.end()
        }
    }

    private func key(_ key: EditorInput.Key) -> Bool {
        switch key {
        case .move(let x, let y): model.editor.nudge(x: Double(x) / Double(frame.width), y: Double(y) / Double(frame.height))
        case .delete:
            guard model.editor.tool == .mask, model.editor.selectedMask != nil else { return false }
            model.editor.deleteMask()
        }
        return true
    }

    private func picture(_ size: CGSize) -> some View {
        let editor = model.editor
        func rect(_ r: UnitRect) -> CGRect {
            CGRect(x: r.x * size.width, y: r.y * size.height, width: r.width * size.width, height: r.height * size.height)
        }
        let crop = rect(editor.edit.crop)
        return ZStack(alignment: .topLeading) {
            Image(decorative: frame, scale: 1).resizable().interpolation(.high)
            Canvas { context, _ in
                for mask in editor.edit.masks { context.fill(Path(rect(mask.rect)), with: .color(.black)) }
                if let logo = model.logo, let r = editor.logoRect {
                    var inside = context
                    inside.clip(to: Path(crop))
                    inside.draw(Image(decorative: logo, scale: 1), in: rect(r))
                }
                var outside = Path(CGRect(origin: .zero, size: size))
                outside.addRect(crop)
                context.fill(outside, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))

                switch editor.tool {
                case .crop:
                    var thirds = Path()
                    for i in 1...2 {
                        let x = crop.minX + crop.width * CGFloat(i) / 3, y = crop.minY + crop.height * CGFloat(i) / 3
                        thirds.move(to: CGPoint(x: x, y: crop.minY)); thirds.addLine(to: CGPoint(x: x, y: crop.maxY))
                        thirds.move(to: CGPoint(x: crop.minX, y: y)); thirds.addLine(to: CGPoint(x: crop.maxX, y: y))
                    }
                    if editor.isDragging { context.stroke(thirds, with: .color(.white.opacity(0.35)), lineWidth: 0.5) }
                    context.stroke(Path(crop), with: .color(Style.onPicture), lineWidth: 1)
                    brackets(context, crop)
                case .mask:
                    for mask in editor.edit.masks {
                        let r = rect(mask.rect), on = mask.id == editor.selectedMask
                        context.stroke(Path(r), with: .color(on ? Style.onPicture : .white.opacity(0.45)), lineWidth: 1)
                        if on { corners(context, r) }
                    }
                case .logo:
                    if let r = editor.logoRect.map(rect), model.logo != nil {
                        context.stroke(Path(r), with: .color(Style.onPicture), lineWidth: 1)
                        corners(context, r)
                    }
                }
            }
        }
    }

    /// Viewfinder brackets, just inside the crop so they show at the picture's edge.
    private func brackets(_ context: GraphicsContext, _ r: CGRect) {
        let arm = min(16, r.width / 3, r.height / 3), i = r.insetBy(dx: 1.5, dy: 1.5)
        var p = Path()
        for (x, y, dx, dy) in [(i.minX, i.minY, 1.0, 1.0), (i.maxX, i.minY, -1, 1), (i.minX, i.maxY, 1, -1), (i.maxX, i.maxY, -1, -1)] {
            p.move(to: CGPoint(x: x + arm * dx, y: y))
            p.addLine(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x, y: y + arm * dy))
        }
        context.stroke(p, with: .color(Style.onPicture), style: StrokeStyle(lineWidth: 3, lineCap: .square, lineJoin: .miter))
    }

    private func corners(_ context: GraphicsContext, _ r: CGRect) {
        for p in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)] {
            let dot = Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            context.fill(dot, with: .color(Style.onPicture))
            context.stroke(dot, with: .color(.black.opacity(0.5)), lineWidth: 0.5)
        }
    }
}

/// The editor's mouse and keys, straight from AppKit. SwiftUI's drag gesture on a view that can take the focus
/// works on macOS 27 but does nothing on macOS 26.
struct EditorInput: NSViewRepresentable {
    /// Positions and reach are fractions of the picture, from its top left.
    enum Mouse { case down(CGPoint, reach: CGSize), drag(CGPoint), up }
    /// Pixels of the camera's picture.
    enum Key { case move(x: Int, y: Int), delete }

    static let reach: CGFloat = 10

    let size: CGSize
    let onMouse: (Mouse) -> Void
    /// Returns whether the key was used.
    let onKey: (Key) -> Bool

    func makeNSView(context: Context) -> InputView { InputView() }
    func updateNSView(_ view: InputView, context: Context) { view.input = self }

    final class InputView: NSView {
        var input: EditorInput?
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        // The first click on a window behind another already draws.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        private func point(_ event: NSEvent) -> CGPoint {
            let p = convert(event.locationInWindow, from: nil), size = input?.size ?? bounds.size
            return CGPoint(x: (p.x - EditorInput.reach) / size.width, y: (p.y - EditorInput.reach) / size.height)
        }

        override func mouseDown(with event: NSEvent) {
            guard let input else { return }
            window?.makeFirstResponder(self)
            input.onMouse(.down(point(event), reach: CGSize(width: EditorInput.reach / input.size.width, height: EditorInput.reach / input.size.height)))
        }

        override func mouseDragged(with event: NSEvent) { input?.onMouse(.drag(point(event))) }
        override func mouseUp(with event: NSEvent) { input?.onMouse(.up) }

        override func keyDown(with event: NSEvent) {
            let step = event.modifierFlags.contains(.shift) ? 10 : 1
            let key: Key? = switch Int(event.keyCode) {
            case kVK_LeftArrow: .move(x: -step, y: 0)
            case kVK_RightArrow: .move(x: step, y: 0)
            case kVK_UpArrow: .move(x: 0, y: -step)
            case kVK_DownArrow: .move(x: 0, y: step)
            case kVK_Delete, kVK_ForwardDelete: .delete
            default: nil
            }
            if let key, input?.onKey(key) == true { return }
            super.keyDown(with: event)
        }
    }
}
