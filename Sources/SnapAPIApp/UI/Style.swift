import AppKit
import SnapCore
import SwiftUI

enum Style {
    /// Amber, like a tally lamp. It marks the selection, what you can drag, and nothing else.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.95, green: 0.66, blue: 0.24, alpha: 1)
            : NSColor(srgbRed: 0.65, green: 0.38, blue: 0.0, alpha: 1)
    })
    /// On top of pictures the lamp is always bright.
    static let onPicture = Color(.sRGB, red: 0.98, green: 0.70, blue: 0.27)
    /// Behind the picture: the same graphite in light and dark, so the picture reads the same.
    static let table = Color(.sRGB, white: 0.13)
    static let failure = Color(nsColor: .systemRed)

    static let paneWidth: CGFloat = 640
    static let ease = Animation.easeOut(duration: 0.15)
}

/// A button that is only its symbol. The label is for VoiceOver and the tooltip.
struct IconButton: View {
    let label: String
    let symbol: String
    var isOn = false
    var role: ButtonRole?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    init(_ label: String, _ symbol: String, isOn: Bool = false, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.label = label
        self.symbol = symbol
        self.isOn = isOn
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(isOn ? AnyShapeStyle(Style.accent) : AnyShapeStyle(enabled ? .secondary : .tertiary))
                .frame(width: 28, height: 28)
                .background(.primary.opacity(isOn ? 0.1 : hovering && enabled ? 0.06 : 0), in: .rect(cornerRadius: 8))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(label)
        .onHover { hovering = $0 }
        .animation(Style.ease, value: hovering)
    }
}

/// The grouped form every pane but the editor uses.
/// As tall as its content, unless it is long: then it scrolls, so the buttons under it stay on a small screen.
struct PaneForm<Content: View>: View {
    var isLong = false
    @ViewBuilder var content: Content

    static var longHeight: CGFloat { 600 }

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .frame(width: Style.paneWidth)
            .frame(height: isLong ? Self.longHeight : nil)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A label and its controls, centred on each other. LabeledContent aligns them on the first line of text instead.
struct Row<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            Spacer(minLength: 12)
            content
        }
    }
}

/// A quiet line under a control: help, or a problem.
struct Note: View {
    let text: String
    var isProblem = false

    init(_ text: String, isProblem: Bool = false) {
        self.text = text
        self.isProblem = isProblem
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(isProblem ? AnyShapeStyle(Style.failure) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
    }
}
