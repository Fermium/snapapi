import AppKit
import SnapCore
import Carbon.HIToolbox

/// The popup that asks for data. AppKit and not SwiftUI, for one reason: a barcode reader types faster than a person and doesn't
/// wait. Here Return moves the focus before the next key is looked at, so the next character is already in the next field.
@MainActor
final class FormController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    let window: NSPanel
    private let form: FormSettings
    private let scanner: (any BarcodeScanning)?
    private let done: ([String: String]?) -> Void
    private(set) var rows: [FormRow] = []
    private let cancelButton: KeyButton
    private let saveButton: KeyButton
    private var finished = false
    /// When Return last moved on, and whether anything was typed since. Some readers end with Return and Line Feed.
    private var movedAt: TimeInterval = -1
    private var typedSinceMove = false
    private lazy var editor: ReaderEditor = {
        let e = ReaderEditor()
        e.isFieldEditor = true
        return e
    }()

    static let width: CGFloat = 400

    init(_ request: FormRequest, scanner: (any BarcodeScanning)?, done: @escaping ([String: String]?) -> Void) {
        form = request.form
        self.scanner = scanner
        self.done = done
        cancelButton = KeyButton("Cancel and discard the picture", "xmark", takesSpace: true)
        saveButton = KeyButton("Save and send", "checkmark", takesSpace: false)
        window = FormPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300), styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                           backing: .buffered, defer: true)
        super.init()
        window.title = SnapApp.name
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        window.animationBehavior = .none
        build(request)
    }

    var values: [String: String] { Dictionary(rows.map { ($0.field.key, $0.value) }, uniquingKeysWith: { a, _ in a }) }

    // MARK: Layout

    private func build(_ request: FormRequest) {
        let picture = NSImageView(image: NSImage(cgImage: request.picture, size: .zero))
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
        picture.layer?.cornerRadius = 8
        picture.layer?.masksToBounds = true
        picture.setAccessibilityLabel("Snapshot")
        // An image view asks for its picture's full size.
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            picture.setContentHuggingPriority(.init(1), for: axis)
            picture.setContentCompressionResistancePriority(.init(1), for: axis)
        }

        let fields = NSStackView()
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 16
        // Room for focus rings, inside what scrolls: a scroll view cancels a margin around it.
        fields.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        for (i, field) in form.fields.enumerated() {
            let row = FormRow(field, value: request.values[field.key] ?? field.start, canScan: scanner != nil)
            row.text?.delegate = self
            row.onScan = { [weak self] in self?.scan(i) }
            row.onKey = { [weak self] key in self?.pressed(key, in: i) ?? false }
            rows.append(row)
            fields.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: fields.widthAnchor, constant: -16).isActive = true
        }

        cancelButton.press = { [weak self] in self?.cancel() }
        saveButton.press = { [weak self] in self?.save() }
        cancelButton.onKey = { [weak self] key in self?.pressedButton(key, isSave: false) ?? false }
        saveButton.onKey = { [weak self] key in self?.pressedButton(key, isSave: true) ?? false }
        saveButton.contentTintColor = NSColor(Style.accent)
        let buttons = NSStackView(views: [cancelButton, saveButton])
        buttons.spacing = 4

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let clip = TopClipView()
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.documentView = fields

        let content = NSView()
        for v in [picture, scroll, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        fields.translatesAutoresizingMaskIntoConstraints = false
        // As tall as the fields, until a long form has to scroll.
        let natural = scroll.heightAnchor.constraint(equalTo: fields.heightAnchor)
        natural.priority = .defaultHigh
        let margin: CGFloat = 20
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: Self.width),
            picture.topAnchor.constraint(equalTo: content.topAnchor, constant: 40),
            picture.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            picture.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
            picture.heightAnchor.constraint(equalToConstant: 160),
            scroll.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin - 8),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin + 8),
            scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 420),
            natural,
            fields.topAnchor.constraint(equalTo: clip.topAnchor),
            fields.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            fields.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin + 4),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        window.contentView = content
        window.setContentSize(content.fittingSize)
        focus(rows.firstIndex { $0.text != nil } ?? 0)
    }

    /// Centred on the display with the pointer. The panel takes the keyboard but doesn't bring the app forward,
    /// so the app that was in front has it back when the form closes.
    func show() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2 + area.height * 0.06))
        }
        window.orderFrontRegardless()
        window.makeKey()
    }

    // MARK: Moving around

    private func focus(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        window.makeFirstResponder(rows[i].target)
        rows[i].scrollToVisible(rows[i].bounds)
        typedSinceMove = false
    }

    enum Key { case next, back, enter, escape, scan }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Returns whether the key was used.
    private func pressed(_ key: Key, in i: Int) -> Bool {
        switch key {
        case .escape: cancel()
        case .scan:
            guard rows[i].canScan else { return false }
            scan(i)
        case .back:
            if i == 0 { window.makeFirstResponder(saveButton) } else { focus(i - 1) }
        case .next, .enter:
            // The second half of a reader's CR LF. Nobody presses Return twice in a twentieth of a second.
            if key == .enter, !typedSinceMove, now - movedAt < 0.05 { return true }
            movedAt = now
            if i + 1 < rows.count { focus(i + 1) } else if key == .enter { save() } else { window.makeFirstResponder(saveButton) }
        }
        return true
    }

    private func pressedButton(_ key: Key, isSave: Bool) -> Bool {
        switch key {
        case .escape: cancel()
        case .enter:
            if now - movedAt < 0.05 { return true }
            if isSave { save() } else { cancel() }
        case .next: if isSave { window.makeFirstResponder(cancelButton) } else { focus(0) }
        case .back: if isSave { focus(rows.count - 1) } else { window.makeFirstResponder(saveButton) }
        case .scan: return false
        }
        return true
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { client is NSTextField ? editor : nil }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let i = rows.firstIndex(where: { $0.text === control }) else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): return pressed(.enter, in: i)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertTabIgnoringFieldEditor(_:)): return pressed(.next, in: i)
        case #selector(NSResponder.insertBacktab(_:)): return pressed(.back, in: i)
        case #selector(NSResponder.cancelOperation(_:)): return pressed(.escape, in: i)
        default: return false
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        typedSinceMove = true
        rows.first { $0.text === notification.object as? NSTextField }?.note(nil)
    }

    // MARK: Ending

    func save() {
        if let missing = form.firstMissing(values) {
            focus(missing)
            rows[missing].note("Fill this in", isProblem: true)
            return
        }
        finish(values)
    }

    func cancel() { finish(nil) }

    private func finish(_ answer: [String: String]?) {
        guard !finished else { return }
        finished = true
        window.orderOut(nil)
        done(answer)
    }

    // MARK: BuBuCode

    private(set) var scanning: Task<Void, Never>?

    func scan(_ i: Int) {
        guard let scanner, scanning == nil, rows[i].canScan else { return }
        rows[i].note("Scanning with BuBuCode")
        rows[i].isScanning = true
        scanning = Task { [weak self] in
            let result: Result<String, Error>
            do { result = .success(try await scanner.scan()) } catch { result = .failure(error) }
            self?.scanned(result, into: i)
        }
    }

    private func scanned(_ result: Result<String, Error>, into i: Int) {
        scanning = nil
        guard !finished else { return }
        rows[i].isScanning = false
        let wasShown = window.isVisible
        switch result {
        case .success(let text):
            rows[i].set(FormField.oneLine(text))
            rows[i].note(nil)
            // Like a reader that ends with Tab: the last field never sends by itself.
            _ = pressed(.next, in: i)
        case .failure(let error):
            focus(i)
            let known = error as? ScanError
            rows[i].note(known?.message ?? "BuBuCode couldn't scan", isProblem: known != .cancelled)
        }
        // BuBuCode's own window had the keyboard.
        if wasShown { window.makeKey() }
    }
}

final class FormPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command, event.charactersIgnoringModifiers == "b" {
            var view = (firstResponder as? NSTextView)?.delegate as? NSView ?? firstResponder as? NSView
            while let v = view {
                if let row = v as? FormRow { return row.onKey(.scan) }
                view = v.superview
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Keeps a short form at the top of the scroll view.
private final class TopClipView: NSClipView {
    override var isFlipped: Bool { true }
}

/// The text fields' editor. It changes nothing in what a reader types.
final class ReaderEditor: NSTextView {
    override var isAutomaticQuoteSubstitutionEnabled: Bool { get { false } set {} }
    override var isAutomaticDashSubstitutionEnabled: Bool { get { false } set {} }
    override var isAutomaticTextReplacementEnabled: Bool { get { false } set {} }
    override var isAutomaticSpellingCorrectionEnabled: Bool { get { false } set {} }
    override var isAutomaticTextCompletionEnabled: Bool { get { false } set {} }
    override var isContinuousSpellCheckingEnabled: Bool { get { false } set {} }

    /// Some readers send Line Feed as a character instead of Return.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let s = string as? String, s == "\n" || s == "\r" || s == "\r\n" { return doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        super.insertText(string, replacementRange: replacementRange)
    }
}

/// One field: its label, its control and a line for notes.
final class FormRow: NSStackView {
    let field: FormField
    private(set) var text: NSTextField?
    private var toggle: KeySwitch?
    private var choice: ChoiceView?
    private var scanButton: NSButton?
    private let noteLabel = NSTextField(labelWithString: "")
    var onScan: () -> Void = {}
    var onKey: (FormController.Key) -> Bool = { _ in false }

    init(_ field: FormField, value: String, canScan: Bool) {
        self.field = field
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        let title = NSTextField(labelWithString: field.label)
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        let head = NSStackView(views: [title])
        head.spacing = 8
        if field.isRequired {
            let need = NSTextField(labelWithString: "Required")
            need.font = .systemFont(ofSize: 11)
            need.textColor = .secondaryLabelColor
            head.addArrangedSubview(need)
        }

        switch field.type {
        case .text:
            let t = NSTextField(string: value)
            t.font = .systemFont(ofSize: 15)
            t.controlSize = .large
            t.usesSingleLineMode = true
            t.lineBreakMode = .byTruncatingTail
            t.cell?.isScrollable = true
            t.setAccessibilityLabel(field.label)
            let line = NSStackView(views: [t])
            line.spacing = 4
            if field.fromBuBuCode, canScan {
                let b = KeyButton("Scan with BuBuCode, ⌘B", "barcode.viewfinder", takesSpace: true)
                b.refusesFirstResponder = true
                b.press = { [weak self] in self?.onScan() }
                line.addArrangedSubview(b)
                scanButton = b
            }
            add(head)
            add(line)
            text = t
        case .toggle:
            let s = KeySwitch()
            s.state = value == "true" ? .on : .off
            s.setAccessibilityLabel(field.label)
            s.onKey = { [weak self] in self?.onKey($0) ?? false }
            let gap = NSView()
            gap.setContentHuggingPriority(.init(1), for: .horizontal)
            add(NSStackView(views: [head, gap, s]))
            toggle = s
        case .choice:
            let c = ChoiceView(field.options, value)
            c.setAccessibilityLabel(field.label)
            c.onKey = { [weak self] in self?.onKey($0) ?? false }
            c.onChange = { [weak self] in self?.note(nil) }
            add(head)
            add(c)
            choice = c
        }
        noteLabel.font = .systemFont(ofSize: 11)
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 3
        noteLabel.preferredMaxLayoutWidth = FormController.width - 48
        noteLabel.isHidden = true
        add(noteLabel)
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not used") }

    private func add(_ v: NSView) {
        addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    var target: NSView { text ?? toggle ?? choice! }
    var canScan: Bool { scanButton != nil }
    var isScanning = false { didSet { scanButton?.isEnabled = !isScanning } }

    var value: String {
        if let text { return FormField.oneLine(text.currentEditor()?.string ?? text.stringValue) }
        if let toggle { return toggle.state == .on ? "true" : "false" }
        return choice?.value ?? ""
    }

    func set(_ value: String) {
        text?.currentEditor()?.string = value
        text?.stringValue = value
    }

    func note(_ message: String?, isProblem: Bool = false) {
        let changed = noteLabel.isHidden != (message == nil)
        noteLabel.stringValue = message ?? ""
        noteLabel.textColor = isProblem ? .systemRed : .secondaryLabelColor
        noteLabel.isHidden = message == nil
        if let message { NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: message]) }
        guard changed, let window, let content = window.contentView else { return }
        // Grows downwards, so what the person is looking at stays put.
        let height = window.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).height
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        window.setFrame(frame, display: window.isVisible)
    }

    var noteText: String? { noteLabel.isHidden ? nil : noteLabel.stringValue }
}

extension FormController.Key {
    init?(_ event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: self = .enter
        case kVK_Tab: self = event.modifierFlags.contains(.shift) ? .back : .next
        case kVK_Escape: self = .escape
        default:
            guard event.charactersIgnoringModifiers == "\n" || event.characters == "\n" else { return nil }
            self = .enter
        }
    }
}

final class KeySwitch: NSSwitch {
    var onKey: (FormController.Key) -> Bool = { _ in false }
    // Also when macOS is set to move the focus between text fields only.
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if let key = FormController.Key(event), onKey(key) { return }
        if Int(event.keyCode) == kVK_Space { return performClick(nil) }
        NSSound.beep()
    }
}

/// Radio buttons that take the focus as one control. Arrows choose.
final class ChoiceView: NSStackView {
    private let buttons: [NSButton]
    var onKey: (FormController.Key) -> Bool = { _ in false }
    var onChange: () -> Void = {}

    init(_ options: [String], _ value: String) {
        buttons = options.map { NSButton(radioButtonWithTitle: $0, target: nil, action: nil) }
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        for b in buttons {
            b.target = self
            b.action = #selector(chosen(_:))
            b.refusesFirstResponder = true
            b.lineBreakMode = .byTruncatingTail
            b.state = b.title == value ? .on : .off
            addArrangedSubview(b)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not used") }

    var value: String { buttons.first { $0.state == .on }?.title ?? "" }

    @objc private func chosen(_ sender: NSButton) {
        select(sender)
        window?.makeFirstResponder(self)
    }

    private func select(_ button: NSButton) {
        for b in buttons { b.state = b === button ? .on : .off }
        NSAccessibility.post(element: button, notification: .valueChanged)
        onChange()
    }

    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func becomeFirstResponder() -> Bool { focusRingType = .exterior; noteFocusRingMaskChanged(); needsDisplay = true; return true }

    override func keyDown(with event: NSEvent) {
        if let key = FormController.Key(event), onKey(key) { return }
        let at = buttons.firstIndex { $0.state == .on }
        switch Int(event.keyCode) {
        case kVK_DownArrow, kVK_RightArrow: select(buttons[at.map { ($0 + 1) % buttons.count } ?? 0])
        case kVK_UpArrow, kVK_LeftArrow: select(buttons[at.map { ($0 + buttons.count - 1) % buttons.count } ?? buttons.count - 1])
        case kVK_Space: if at == nil { select(buttons[0]) }
        default: NSSound.beep()
        }
    }
}

/// An icon button that works from the keyboard. Save ignores Space: a barcode with a space in it must not send the form.
final class KeyButton: NSButton {
    var press: () -> Void = {}
    var onKey: (FormController.Key) -> Bool = { _ in false }
    private let takesSpace: Bool

    init(_ label: String, _ symbol: String, takesSpace: Bool) {
        self.takesSpace = takesSpace
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .secondaryLabelColor
        toolTip = label
        setAccessibilityLabel(label)
        target = self
        action = #selector(pressed)
        widthAnchor.constraint(equalToConstant: 32).isActive = true
        heightAnchor.constraint(equalToConstant: 32).isActive = true
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not used") }
    @objc private func pressed() { press() }
    override var acceptsFirstResponder: Bool { !refusesFirstResponder }
    override func keyDown(with event: NSEvent) {
        if let key = FormController.Key(event), onKey(key) { return }
        if takesSpace, Int(event.keyCode) == kVK_Space { return press() }
    }
}

/// Shows the form for the engine and waits for the person.
@MainActor
final class FormPresenter: FormAsking {
    private let scanner: any BarcodeScanning
    private let show: (FormController) -> Void
    private(set) var open: FormController?

    init(scanner: any BarcodeScanning, show: @escaping (FormController) -> Void = { $0.show() }) {
        self.scanner = scanner
        self.show = show
    }

    func ask(_ request: FormRequest) async -> [String: String]? {
        let answer = await withCheckedContinuation { continuation in
            let controller = FormController(request, scanner: scanner) { continuation.resume(returning: $0) }
            open = controller
            show(controller)
        }
        open = nil
        return answer
    }
}
