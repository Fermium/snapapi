import SnapCore
import SwiftUI

/// A text field for a template: a button that inserts placeholders, and under it what the template gives right now.
struct TemplateField: View {
    enum Use { case path, url, header, text }

    let title: String
    @Binding var text: String
    var prompt = ""
    let use: Use
    let format: ImageFormat
    let facts: SnapFacts
    let form: FormSettings
    @State private var selection: TextSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                TextField(title, text: $text, selection: $selection, prompt: Text(verbatim: prompt))
                    .autocorrectionDisabled()
                PlaceholderMenu(form: form, insert: insert)
            }
            if let note { note }
        }
    }

    private var note: Note? {
        do {
            let template = try Template(text, formKeys: form.keys)
            guard template.hasPlaceholders || use == .path, !text.isEmpty else { return nil }
            let result = switch use {
            case .path: template.path(facts, format).joined(separator: "/")
            case .url: template.url(facts, format)
            case .header: template.header(facts, format)
            case .text: template.plain(facts, format)
            }
            return Note(result)
        } catch { return Note(error.message, isProblem: true) }
    }

    private func insert(_ placeholder: String) {
        guard case .selection(let range)? = selection?.indices, range.lowerBound <= text.endIndex, range.upperBound <= text.endIndex else {
            text += placeholder
            return
        }
        let start = text.distance(from: text.startIndex, to: range.lowerBound)
        text.replaceSubrange(range, with: placeholder)
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: start + placeholder.count))
    }
}

struct PlaceholderMenu: View {
    let form: FormSettings
    let insert: (String) -> Void

    var body: some View {
        Menu {
            ForEach(Template.offered, id: \.self) { name in Button("{\(name)}") { insert("{\(name)}") } }
            if !form.fields.isEmpty {
                Section("Form") {
                    ForEach(form.fields) { f in Button(f.label) { insert("{form.\(f.key)}") } }
                }
            }
        } label: {
            Image(systemName: "curlybraces").font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .accessibilityLabel("Insert a placeholder")
        .help("Insert a placeholder")
    }
}
