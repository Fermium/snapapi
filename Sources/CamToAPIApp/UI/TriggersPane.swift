import AppKit
import CamCore
import Carbon.HIToolbox
import FermiumCore
import SwiftUI

/// What takes a snapshot, besides the menu, the command line and the API.
struct TriggersPane: View {
    @Bindable var model: AppModel

    var body: some View {
        PaneForm {
            Section {
                Toggle("Timer", isOn: $model.settings.timerOn).tint(Style.accent)
                if model.settings.timerOn { IntervalRow(seconds: $model.settings.timerSeconds) }
            }
            Section {
                Toggle("Schedule", isOn: $model.settings.cronOn).tint(Style.accent)
                if model.settings.cronOn {
                    Row("Cron") {
                        TextField("Cron", text: $model.settings.cron, prompt: Text(verbatim: "0 9 * * 1-5"))
                            .labelsHidden()
                            .font(.body.monospaced())
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                    }
                }
            } footer: {
                if model.settings.cronOn { cronNote }
            }
            Section {
                Row("Shortcut") { ShortcutRecorder(shortcut: $model.settings.shortcut) }
            } footer: {
                if model.shortcutTaken { Note("Another app uses this shortcut", isProblem: true) }
            }
            Section {
                Toggle("Start at login", isOn: Binding(get: { model.loginItem.isOn }, set: { model.loginItem.set($0) })).tint(Style.accent)
            } footer: {
                if model.loginItem.lastError != nil {
                    Note("macOS refused to add the login item", isProblem: true)
                } else if model.loginItem.needsApproval {
                    Note("Allow it in System Settings, Login Items")
                }
            }
        }
        .animation(Style.ease, value: model.settings.timerOn)
        .animation(Style.ease, value: model.settings.cronOn)
    }

    private var cronNote: Note {
        do {
            guard let next = try Cron(model.settings.cron).next(after: Date()) else { return Note("This never runs", isProblem: true) }
            return Note("Next \(next.formatted(.dateTime.weekday().day().month().hour().minute()))")
        } catch {
            switch error {
            case .fieldCount: return Note("Five fields: minute, hour, day, month, weekday", isProblem: true)
            case .badField(let f): return Note("Can't read \(f)", isProblem: true)
            case .neverRuns: return Note("This never runs", isProblem: true)
            }
        }
    }
}

enum IntervalUnit: Double, CaseIterable, Identifiable {
    case seconds = 1, minutes = 60, hours = 3600
    var id: Double { rawValue }
    var title: String {
        switch self {
        case .seconds: "seconds"
        case .minutes: "minutes"
        case .hours: "hours"
        }
    }

    /// The largest unit that shows the interval as a whole number.
    static func best(for seconds: Double) -> IntervalUnit {
        [.hours, .minutes].first { seconds >= $0.rawValue && seconds.truncatingRemainder(dividingBy: $0.rawValue) == 0 } ?? .seconds
    }
}

struct IntervalRow: View {
    @Binding var seconds: Double
    @State private var unit: IntervalUnit

    init(seconds: Binding<Double>) {
        _seconds = seconds
        _unit = State(initialValue: .best(for: seconds.wrappedValue))
    }

    var body: some View {
        Row("Every") {
            HStack(spacing: 8) {
                TextField("Every", value: Binding(get: { seconds / unit.rawValue }, set: { set($0) }), format: .number.precision(.fractionLength(0...1)))
                    .labelsHidden()
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Picker("Unit", selection: Binding(get: { unit }, set: { new in
                    let count = seconds / unit.rawValue
                    unit = new
                    set(count)
                })) {
                    ForEach(IntervalUnit.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private func set(_ count: Double) {
        guard count.isFinite else { return }
        seconds = min(max((count * unit.rawValue).rounded(), AppSettings.timerRange.lowerBound), AppSettings.timerRange.upperBound)
    }
}

extension Shortcut {
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: m)
        guard isAllowed else { return nil }
    }
}

/// Click, then press the keys. Escape cancels, Delete clears.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    @State private var monitor: Any?

    private var recording: Bool { monitor != nil }

    var body: some View {
        HStack(spacing: 4) {
            Button { recording ? stop() : start() } label: {
                HStack(spacing: 4) {
                    if recording {
                        Text("Press the keys").foregroundStyle(Style.accent)
                    } else if let shortcut {
                        ForEach(Array(shortcut.keys(keyName: Shortcut.layoutName).enumerated()), id: \.offset) { Keycap($0.element) }
                    } else {
                        Text("None").foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 72, minHeight: 28, alignment: .trailing)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Record a shortcut")
            .accessibilityValue(shortcut?.displayString ?? "None")
            .help("Record a shortcut")
            if shortcut != nil, !recording { IconButton("Clear the shortcut", "xmark") { shortcut = nil } }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case kVK_Escape: stop()
            case kVK_Delete, kVK_ForwardDelete: shortcut = nil; stop()
            default:
                guard let s = Shortcut(event: event) else { NSSound.beep(); return nil }
                shortcut = s
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct Keycap: View {
    let key: String
    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 6)
            .frame(minWidth: 24, minHeight: 24)
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.1)) }
    }
}
