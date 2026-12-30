import Foundation

public enum EditorTool: String, CaseIterable, Sendable, Identifiable {
    case crop, mask, logo
    public var id: String { rawValue }
}

/// The editor's behaviour without its view: what a press grabs, and what a drag does to it.
/// Points are fractions of the whole frame, after turning it.
public struct EditorSession: Sendable, Equatable {
    public var tool: EditorTool = .crop
    public var edit: Edit
    public var selectedMask: UUID?
    /// Height over width of the logo in fractions of the frame, from `LogoGeometry`.
    public var logoAspect: Double?

    private enum Target: Equatable { case crop, mask(UUID), newMask(UUID), logo }
    private struct Drag: Equatable {
        var target: Target
        var handle: DragHandle
        var start: UnitRect
        var x: Double
        var y: Double
    }
    private var drag: Drag?
    static let smallestMask = 0.01

    public init(edit: Edit, logoAspect: Double? = nil) {
        self.edit = edit
        self.logoAspect = logoAspect
    }

    public var isDragging: Bool { drag != nil }

    /// The logo on the frame.
    public var logoRect: UnitRect? {
        guard let logoAspect, let p = edit.logo else { return nil }
        let w = p.width * edit.crop.width
        return UnitRect(x: edit.crop.x + p.x * edit.crop.width, y: edit.crop.y + p.y * edit.crop.height, width: w, height: w * logoAspect)
    }

    private mutating func setLogo(_ r: UnitRect) {
        let c = edit.crop
        guard c.width > 0, c.height > 0 else { return }
        edit.logo = LogoPlacement(x: (r.x - c.x) / c.width, y: (r.y - c.y) / c.height, width: r.width / c.width)
    }

    private static func handle(_ r: UnitRect, _ x: Double, _ y: Double, _ tx: Double, _ ty: Double, edges: Bool) -> DragHandle? {
        for h in DragHandle.corners where abs(x - (h.dx < 0 ? r.x : r.maxX)) <= tx && abs(y - (h.dy < 0 ? r.y : r.maxY)) <= ty { return h }
        guard edges else { return nil }
        let insideX = x >= r.x && x <= r.maxX, insideY = y >= r.y && y <= r.maxY
        if insideX, abs(y - r.y) <= ty { return DragHandle(dx: 0, dy: -1) }
        if insideX, abs(y - r.maxY) <= ty { return DragHandle(dx: 0, dy: 1) }
        if insideY, abs(x - r.x) <= tx { return DragHandle(dx: -1, dy: 0) }
        if insideY, abs(x - r.maxX) <= tx { return DragHandle(dx: 1, dy: 0) }
        return nil
    }

    public mutating func begin(x: Double, y: Double, reachX: Double, reachY: Double) {
        func grab(_ target: Target, _ rect: UnitRect, edges: Bool) -> Drag? {
            let handle = Self.handle(rect, x, y, reachX, reachY, edges: edges) ?? (rect.contains(x: x, y: y) ? .move : nil)
            return handle.map { Drag(target: target, handle: $0, start: rect, x: x, y: y) }
        }
        switch tool {
        case .crop:
            drag = grab(.crop, edit.crop, edges: true)
        case .logo:
            drag = logoRect.flatMap { grab(.logo, $0, edges: false) }
        case .mask:
            if let id = selectedMask, let m = edit.masks.first(where: { $0.id == id }), let d = grab(.mask(id), m.rect, edges: true) {
                drag = d
            } else if let m = edit.masks.last(where: { $0.rect.contains(x: x, y: y) }) {
                selectedMask = m.id
                drag = Drag(target: .mask(m.id), handle: .move, start: m.rect, x: x, y: y)
            } else {
                selectedMask = nil
                drag = Drag(target: .newMask(UUID()), handle: .move, start: UnitRect(x: x, y: y, width: 0, height: 0), x: x, y: y)
            }
        }
    }

    public mutating func move(x: Double, y: Double) {
        guard let d = drag else { return }
        let tx = x - d.x, ty = y - d.y
        switch d.target {
        case .crop: edit.crop = d.start.dragged(d.handle, x: tx, y: ty, minimum: 0.05)
        case .logo: setLogo(d.start.dragged(d.handle, x: tx, y: ty, in: edit.crop, minimum: 0.02, aspect: logoAspect))
        case .mask(let id): setMask(id, d.start.dragged(d.handle, x: tx, y: ty))
        case .newMask(let id):
            let rect = UnitRect.between(d.x, d.y, x, y)
            if edit.masks.contains(where: { $0.id == id }) { setMask(id, rect) } else { edit.masks.append(Mask(id: id, rect: rect)) }
            selectedMask = id
        }
    }

    public mutating func end() {
        defer { drag = nil }
        guard let d = drag else { return }
        if case .newMask(let id) = d.target, let m = edit.masks.first(where: { $0.id == id }),
           m.rect.width < Self.smallestMask || m.rect.height < Self.smallestMask {
            edit.masks.removeAll { $0.id == id }
            selectedMask = nil
        }
        if d.target == .crop { fitLogo() }
    }

    private mutating func setMask(_ id: UUID, _ rect: UnitRect) {
        if let i = edit.masks.firstIndex(where: { $0.id == id }) { edit.masks[i].rect = rect }
    }

    /// Keeps the logo inside the picture after the crop or the camera format changed.
    public mutating func fitLogo() {
        guard var r = logoRect, let logoAspect, logoAspect > 0 else { return }
        let c = edit.crop
        r.width = min(r.width, c.width, c.height / logoAspect)
        r.height = r.width * logoAspect
        setLogo(r.dragged(.move, x: 0, y: 0, in: c))
    }

    /// Moves what the tool works on, for the arrow keys.
    public mutating func nudge(x: Double, y: Double) {
        switch tool {
        case .crop: edit.crop = edit.crop.dragged(.move, x: x, y: y)
        case .logo: if let r = logoRect { setLogo(r.dragged(.move, x: x, y: y, in: edit.crop)) }
        case .mask:
            if let id = selectedMask, let m = edit.masks.first(where: { $0.id == id }) { setMask(id, m.rect.dragged(.move, x: x, y: y)) }
        }
    }

    public mutating func addMask() {
        let c = edit.crop
        let m = Mask(rect: UnitRect(x: c.x + c.width * 0.375, y: c.y + c.height * 0.375, width: c.width * 0.25, height: c.height * 0.25))
        edit.masks.append(m)
        selectedMask = m.id
    }

    public mutating func deleteMask() {
        edit.masks.removeAll { $0.id == selectedMask }
        selectedMask = nil
    }
}
