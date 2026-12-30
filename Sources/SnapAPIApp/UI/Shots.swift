import AppKit
import SnapCore
import FermiumCore
import FermiumUI
import SwiftUI

/// Offscreen pictures of every screen, with a drawn frame and made up settings: `SnapAPI --snapshots <folder>`.
/// SNAPAPI_SHOTS_PHOTO is a 16:9 picture of the packing bench to use as the camera, for the website. Its settings match that scene.
/// It reads no camera, no Keychain and none of the user's files.
@MainActor
enum Shots {
    static var surfaces: [Snapshotter.Surface] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snapapi-shots-\(ProcessInfo.processInfo.processIdentifier)")
        func pane(_ name: String, _ title: String, _ change: @escaping @MainActor (AppModel) -> Void = { _ in }) -> Snapshotter.Surface {
            .init(name: name, make: {
                let model = sample(folder.appendingPathComponent(name))
                change(model)
                let windows = AppWindows(hooks: .init(isAccessory: { false }, setAccessory: { _ in }, present: { _ in }))
                let settings = SettingsWindow(panes: Panes.all(model, updater: nil), title: SnapApp.name, windows: windows)
                settings.show(pane: title)
                let made = settings.window!
                let w = StillWindow(contentRect: made.frame, styleMask: made.styleMask, backing: .buffered, defer: false)
                let content = made.contentViewController
                made.contentViewController = nil
                w.contentViewController = content
                w.toolbarStyle = .preference
                w.title = SnapApp.name
                return w
            })
        }
        func form(_ name: String, _ draft: DestinationDraft) -> Snapshotter.Surface {
            .init(name: name, make: {
                let host = NSHostingController(rootView: DestinationForm(model: sample(folder.appendingPathComponent(name)), draft: draft))
                let w = StillWindow(contentViewController: host)
                w.title = SnapApp.name
                return w
            })
        }
        func field(_ name: String, _ f: FormField) -> Snapshotter.Surface {
            .init(name: name, make: {
                let w = StillWindow(contentViewController: NSHostingController(rootView: FieldForm(model: sample(folder.appendingPathComponent(name)), field: f)))
                w.title = SnapApp.name
                return w
            })
        }
        func popup(_ name: String) -> Snapshotter.Surface {
            .init(name: name, make: {
                let model = sample(folder.appendingPathComponent(name))
                let picture = (try? Pipeline.render(model.cameraFrame!, edit: model.editor.edit, logo: model.logo)) ?? model.cameraFrame!
                let controller = FormController(FormRequest(capture: UUID(), picture: picture, form: data, values: answers),
                                                scanner: model.scanner) { _ in }
                let content = controller.window.contentView!
                let w = StillWindow(contentRect: controller.window.contentLayoutRect, styleMask: controller.window.styleMask, backing: .buffered, defer: false)
                controller.window.contentView = NSView()
                w.contentView = content
                w.setContentSize(content.fittingSize)
                w.title = SnapApp.name
                held.append(controller)
                return w
            })
        }
        func result(_ name: String, _ phase: ResultPopup.Phase, _ footer: String) -> Snapshotter.Surface {
            .init(name: name, make: {
                let model = sample(folder.appendingPathComponent(name))
                let picture = (try? Pipeline.render(model.cameraFrame!, edit: model.editor.edit, logo: model.logo)) ?? model.cameraFrame!
                let host = NSHostingController(rootView: ResultPopup(image: NSImage(cgImage: picture, size: .zero), title: destinations[0].title, detail: "\(picture.width) × \(picture.height), Shortcut", footer: footer, phase: phase) {})
                // A popover has no title bar to keep clear of.
                host.safeAreaRegions = []
                let w = StillWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                w.titlebarAppearsTransparent = true
                w.titleVisibility = .hidden
                w.contentViewController = host
                return w
            })
        }
        return [
            pane("camera", "Camera"),
            pane("editor-crop", "Editor"),
            pane("editor-masks", "Editor") { $0.editor.tool = .mask; $0.editor.selectedMask = $0.editor.edit.masks.first?.id },
            pane("editor-logo", "Editor") { $0.editor.tool = .logo },
            pane("editor-rotated", "Editor") { $0.turn(to: 1) },
            pane("triggers", "Triggers"),
            pane("destinations", "Destinations"),
            form("template-editing", DestinationDraft(destinations[0], secrets: DestinationSecrets(query: photo == nil ? "lot={form.lot}" : "tracking={form.tracking}", headers: [headerID: "example value"], parameters: [parameterID: "{camera} {resolution}"]))),
            form("folder-destination", DestinationDraft(destinations[2])),
            pane("form", "Form"),
            field("form-field", data.fields[3]),
            popup("popup"),
            result("snapshot-sending", .working, "Sending"), result("snapshot-sent", .done, "Sent"), result("snapshot-failed", .failed, "HTTP 503"),
            pane("history", "History"),
            pane("api", "API"),
            pane("about", "About"),
        ]
    }

    /// Looks active but never takes the focus: a focused text field starts AutoFill, which can open a window of its own.
    private final class StillWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func makeFirstResponder(_ responder: NSResponder?) -> Bool { false }
        @objc func _hasActiveAppearance() -> Bool { true }
        @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
        @objc func _hasKeyAppearance() -> Bool { true }
        @objc func _hasActiveControls() -> Bool { true }
        @objc func hasKeyAppearance() -> Bool { true }
    }

    private static let headerID = UUID(), parameterID = UUID()
    private static var held: [FormController] = []
    private static let photo: CGImage? = ProcessInfo.processInfo.environment["SNAPAPI_SHOTS_PHOTO"]
        .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }.flatMap { Pipeline.decode($0) }
    private static let data = photo == nil ? workshop : packing
    private static let answers = photo == nil ? ["sku": "4006381333931", "lot": "", "checked": "true", "grade": "A"]
        : ["order": "SO-20418", "tracking": "738429106653", "fragile": "true", "contents": "Complete"]
    private static let packing = FormSettings(on: true, fields: [
        FormField(label: "Order", key: "order", required: true),
        FormField(label: "Tracking barcode", key: "tracking", required: true, fromBuBuCode: true),
        FormField(label: "Fragile sticker", key: "fragile", type: .toggle, defaultValue: "true"),
        FormField(label: "Contents", key: "contents", type: .choice, required: true, options: ["Complete", "Short", "Damaged"]),
    ])
    private static let workshop = FormSettings(on: true, fields: [
        FormField(label: "Part number", key: "sku", required: true, fromBuBuCode: true),
        FormField(label: "Lot", key: "lot"),
        FormField(label: "Checked", key: "checked", type: .toggle, defaultValue: "true"),
        FormField(label: "Grade", key: "grade", type: .choice, required: true, options: ["A", "B", "Rework"]),
    ])
    private static let destinations = photo == nil ? workshopDestinations : packingDestinations
    private static let packingDestinations = [
        Destination(name: "Order system", fileName: "{form.order}_{counter}", url: "https://api.example.com/v1/orders/{form.order}/photos", headers: [HeaderName(id: headerID, name: "Authorization")],
                    parameters: [HeaderName(id: parameterID, name: "source")], formKeys: ["order"],
                    encoding: Encoding(format: .avif, quality: 0.6)),
        Destination(name: "Bench display", url: "http://display.local:8080/snapshot", method: .put, body: .raw, onFailure: .drop),
        Destination(kind: .folder, folder: NSHomeDirectory() + "/Pictures/Packing", fileName: "{date}/{form.order}_{time}", formKeys: ["order"], encoding: Encoding(format: .webp)),
    ]
    private static let workshopDestinations = [
        Destination(name: "Workshop log", fileName: "{form.sku}_{counter}", url: "https://api.example.com/v1/parts/{form.sku}", headers: [HeaderName(id: headerID, name: "Authorization")],
                    parameters: [HeaderName(id: parameterID, name: "source")], formKeys: ["sku"],
                    encoding: Encoding(format: .avif, quality: 0.6)),
        Destination(name: "Print monitor", url: "http://printer.local:8080/snapshot", method: .put, body: .raw, onFailure: .drop),
        Destination(kind: .folder, folder: NSHomeDirectory() + "/Pictures/Workshop", fileName: "{date}/{form.sku}_{time}", formKeys: ["sku"], encoding: Encoding(format: .webp)),
    ]

    private static func sample(_ folder: URL) -> AppModel {
        let camera = CameraInfo(id: "sample", name: photo == nil ? "Studio Webcam" : "USB Camera", formats: [CaptureFormat(kind: .video, width: 1920, height: 1080)])
        let model = AppModel(.init(support: folder, store: MemoryStore(), source: { _ in SyntheticFrameSource() }, cameras: { [camera] }, access: { .granted }, live: false))
        model.settings.cameraID = camera.id
        model.settings.format = camera.formats[0]
        model.settings.timerOn = true
        model.settings.cronOn = true
        model.settings.shortcut = Shortcut(keyCode: 1, modifiers: 0x1800)
        model.settings.destinations = destinations
        model.settings.form = data
        model.settings.httpOn = true
        model.settings.mcpOn = true
        let bench = photo ?? Bench.image(width: 1920, height: 1080)
        if let logo = Bench.logo(photo == nil ? "BENCH 4" : "BENCH 2"), let png = try? Pipeline.encode(logo, Encoding(format: .png)) { try? model.setLogo(png) }
        if photo != nil {
            // The mask hides the name and address on the shipping label, and leaves the barcode.
            model.editor.edit = Edit(crop: UnitRect(x: 0.03, y: 0.0, width: 0.92, height: 1), masks: [Mask(rect: UnitRect(x: 0.054, y: 0.368, width: 0.127, height: 0.102))],
                                     logo: LogoPlacement(x: 0.025, y: 0.045, width: 0.16))
        } else {
            let crop = UnitRect(x: 0.07, y: 0.1, width: 0.84, height: 0.82)
            model.editor.edit = Edit(crop: crop, masks: [Mask(rect: UnitRect(x: 0.61, y: 0.17, width: 0.2, height: 0.26))],
                                     logo: LogoPlacement(x: 0.035, y: 0.05, width: 0.17))
        }
        model.sample(frame: bench, records: records(folder, bench, model.editor.edit, model.logo))
        model.api.pretend(.running(port: model.settings.port), token: "sample")
        return model
    }

    private static func records(_ folder: URL, _ frame: CGImage, _ edit: Edit, _ logo: CGImage?) -> [CaptureRecord] {
        let history = folder.appendingPathComponent("history")
        try? FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        let size = edit.crop.pixels(width: frame.width, height: frame.height)
        let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 14, minute: 35))!
        let plans: [(Double, SnapCore.Trigger, Delivery, Delivery)] = [
            (0, .timer, Delivery(.sending), Delivery(.sent, detail: "HTTP 200", attempts: 1)),
            (300, .timer, Delivery(.queued, detail: "HTTP 503", attempts: 2, next: start.addingTimeInterval(12)), Delivery(.sent, detail: "HTTP 200", attempts: 1)),
            (600, .http, Delivery(.sent, detail: "HTTP 201", attempts: 1), Delivery(.failed, detail: "Can't connect", attempts: 1)),
            (900, .timer, Delivery(.sent, detail: "HTTP 201", attempts: 1), Delivery(.sent, detail: "HTTP 200", attempts: 1)),
        ]
        let small = (try? Pipeline.render(frame, edit: edit, logo: logo)).flatMap { Pipeline.thumbnail($0) }.flatMap { try? Pipeline.encode($0, Encoding()) }
        let skipped = CaptureRecord(taken: start.addingTimeInterval(40), trigger: .shortcut, width: 0, height: 0, sends: [], hold: .skipped, skips: 2)
        return [skipped] + plans.map { ago, trigger, a, b in
            let r = CaptureRecord(taken: start.addingTimeInterval(-ago), trigger: trigger, width: Int(size.width), height: Int(size.height),
                                  sends: zip(destinations, [a, b]).map { .init(destination: $0.id, name: $0.title, delivery: $1) })
            try? small?.write(to: history.appendingPathComponent("\(r.id.uuidString).jpg"))
            return r
        }
    }
}

extension AppModel {
    /// Fills in what a camera and time would. For screenshots.
    func sample(frame: CGImage, records: [CaptureRecord]) { load(frame, records) }
}

/// A workbench seen by a webcam, drawn in code.
private enum Bench {
    private static func draw(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(c)
        return c.makeImage()
    }

    private static func box(_ c: CGContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ rgb: (Double, Double, Double)) {
        c.setFillColor(CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
        c.fillPath()
    }

    static func image(width: Int, height: Int) -> CGImage {
        draw(width, height) { c in
            c.scaleBy(x: Double(width) / 1920, y: Double(height) / 1080)
            box(c, 0, 0, 1920, 1080, 0, (0.78, 0.76, 0.72))
            box(c, 0, 0, 1920, 330, 0, (0.55, 0.42, 0.30))
            box(c, 0, 318, 1920, 14, 0, (0.40, 0.30, 0.21))
            // Pegboard with tools.
            box(c, 180, 560, 900, 420, 12, (0.63, 0.61, 0.57))
            for i in 0..<17 { for j in 0..<8 { box(c, 210 + Double(i) * 52, 584 + Double(j) * 50, 8, 8, 4, (0.45, 0.43, 0.40)) } }
            for (i, x) in [280.0, 380, 480].enumerated() {
                box(c, x, 640, 16, 200, 6, (0.80, 0.80, 0.80))
                box(c, x - 14, 820, 44, 110, 14, [(0.75, 0.25, 0.18), (0.18, 0.38, 0.55), (0.24, 0.45, 0.30)][i])
            }
            box(c, 640, 760, 320, 26, 8, (0.35, 0.36, 0.38))
            box(c, 640, 700, 60, 146, 10, (0.35, 0.36, 0.38))
            // The screen worth masking.
            box(c, 1170, 610, 390, 290, 14, (0.12, 0.13, 0.14))
            box(c, 1190, 632, 350, 246, 4, (0.86, 0.90, 0.93))
            for i in 0..<6 { box(c, 1214, 830 - Double(i) * 32, [240, 290, 180, 270, 210, 130][i], 12, 6, (0.45, 0.52, 0.58)) }
            box(c, 1340, 560, 50, 54, 0, (0.2, 0.2, 0.21))
            // Printer.
            box(c, 420, 230, 470, 60, 10, (0.17, 0.18, 0.19))
            box(c, 430, 280, 34, 340, 6, (0.24, 0.25, 0.26))
            box(c, 846, 280, 34, 340, 6, (0.24, 0.25, 0.26))
            box(c, 420, 596, 470, 40, 8, (0.17, 0.18, 0.19))
            box(c, 600, 500, 90, 100, 8, (0.30, 0.31, 0.33))
            box(c, 540, 290, 210, 90, 6, (0.90, 0.45, 0.16))
            box(c, 580, 380, 130, 80, 6, (0.90, 0.45, 0.16))
            // Mug and notebook.
            box(c, 1120, 210, 130, 170, 18, (0.92, 0.91, 0.88))
            box(c, 1340, 190, 330, 40, 6, (0.25, 0.30, 0.38))
            box(c, 1350, 230, 310, 14, 2, (0.95, 0.94, 0.90))
        }!
    }

    static func logo(_ name: String) -> CGImage? {
        draw(600, 200) { c in
            box(c, 0, 0, 600, 200, 40, (0.10, 0.11, 0.12))
            c.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            c.setLineWidth(14)
            c.strokeEllipse(in: CGRect(x: 44, y: 50, width: 100, height: 100))
            box(c, 84, 90, 20, 20, 10, (1, 1, 1))
            let text = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 84, weight: .semibold), .foregroundColor: NSColor.white])
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            text.draw(at: CGPoint(x: 178, y: 48))
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
