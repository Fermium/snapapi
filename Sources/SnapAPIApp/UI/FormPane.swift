import SnapCore
import SwiftUI

/// The optional form that asks for data when a snapshot is taken.
struct FormPane: View {
    @Bindable var model: AppModel
    @State private var editing: FormField?
    @State private var deleting: FormField?

    var body: some View {
        PaneForm(isLong: model.settings.form.fields.count > 8) {
            Section {
                Toggle("Ask for data", isOn: $model.settings.form.on).tint(Style.accent)
            } footer: { Note("A form opens with each snapshot, which is sent when you save it") }
            Section {
                ForEach(model.settings.form.fields) { row($0) }
                if model.settings.form.fields.isEmpty { Text("No fields").foregroundStyle(.secondary) }
            } footer: {
                HStack {
                    if model.settings.form.on, model.settings.form.fields.isEmpty { Note("The form opens once it has a field") }
                    Spacer()
                    IconButton("Add a field", "plus") { editing = FormField() }
                }
            }
        }
        .sheet(item: $editing) { FieldForm(model: model, field: $0) }
        .confirmationDialog("Delete \(deleting?.label ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { f in
            Button("Delete", role: .destructive) { model.delete(f) }
        } message: { f in
            let users = model.users(of: f.key).map(\.title)
            if !users.isEmpty { Text("Used by \(users.joined(separator: ", ")), which will get an empty value") }
        }
    }

    private func row(_ f: FormField) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(f.label).lineLimit(1)
                Text(detail(f)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            IconButton("Move \(f.label) up", "chevron.up") { model.move(f, by: -1) }.disabled(f.id == model.settings.form.fields.first?.id)
            IconButton("Move \(f.label) down", "chevron.down") { model.move(f, by: 1) }.disabled(f.id == model.settings.form.fields.last?.id)
            IconButton("Edit \(f.label)", "slider.horizontal.3") { editing = f }
            IconButton("Delete \(f.label)", "trash") { deleting = f }
        }
    }

    private func detail(_ f: FormField) -> String {
        var parts = ["{form.\(f.key)}", f.type.title]
        if f.isRequired { parts.append("Required") }
        if f.fromBuBuCode { parts.append("BuBuCode") }
        return parts.joined(separator: ", ")
    }
}

extension FieldType {
    var title: String {
        switch self {
        case .text: "Text"
        case .toggle: "Toggle"
        case .choice: "Choice"
        }
    }
}

struct FieldForm: View {
    let model: AppModel
    @State var field: FormField
    @State private var problem: String?
    /// The key follows the label until someone types their own.
    @State private var ownKey: Bool
    /// Rows need an identity of their own: two can be empty at once.
    @State private var options: [Option]
    @Environment(\.dismiss) private var dismiss

    private struct Option: Identifiable {
        let id = UUID()
        var text: String
    }

    init(model: AppModel, field: FormField) {
        self.model = model
        _field = State(initialValue: field)
        _ownKey = State(initialValue: !field.key.isEmpty)
        _options = State(initialValue: (field.options.isEmpty ? ["", ""] : field.options).map { Option(text: $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneForm(isLong: field.type == .choice && options.count > 6) {
                Section {
                    TextField("Label", text: Binding(get: { field.label }, set: {
                        field.label = $0
                        if !ownKey { field.key = FormField.key(from: $0) }
                    }), prompt: Text("Part number"))
                    TextField("Key", text: Binding(get: { field.key }, set: { field.key = $0; ownKey = !$0.isEmpty }), prompt: Text(verbatim: "part_number"))
                        .autocorrectionDisabled()
                } footer: { Note("Templates use it as {form.\(field.key.isEmpty ? "key" : field.key)}") }
                Section {
                    Picker("Type", selection: $field.type) { ForEach(FieldType.allCases, id: \.self) { Text($0.title).tag($0) } }
                    if field.type != .toggle { Toggle("Required", isOn: $field.required).tint(Style.accent) }
                    switch field.type {
                    case .text:
                        TextField("Starts with", text: $field.defaultValue, prompt: Text("Nothing"))
                        Toggle("Fill from BuBuCode", isOn: $field.fromBuBuCode).tint(Style.accent)
                    case .toggle:
                        Toggle("Starts on", isOn: Binding(get: { field.defaultValue == "true" }, set: { field.defaultValue = $0 ? "true" : "false" })).tint(Style.accent)
                    case .choice:
                        Picker("Starts with", selection: Binding(get: { choices.contains(field.defaultValue) ? field.defaultValue : "" }, set: { field.defaultValue = $0 })) {
                            Text("Nothing").tag("")
                            ForEach(choices, id: \.self) { Text($0).tag($0) }
                        }
                    }
                } footer: {
                    if field.type == .text {
                        HStack(spacing: 4) {
                            Note("Enables using BuBuCode to scan barcodes")
                            Link("Link", destination: URL(string: "https://fermium.ltd.uk/apps/bubucode/")!)
                                .font(.callout).foregroundStyle(Style.accent)
                        }
                    }
                }
                if field.type == .choice {
                    Section("Choices") {
                        ForEach($options) { $option in
                            HStack(spacing: 4) {
                                TextField("Choice", text: $option.text, prompt: Text("Choice")).labelsHidden()
                                IconButton("Delete the choice", "minus") { options.removeAll { $0.id == option.id } }
                            }
                        }
                        HStack {
                            Spacer()
                            IconButton("Add a choice", "plus") { options.append(Option(text: "")) }
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                if let problem { Note(problem, isProblem: true) }
                Spacer()
                IconButton("Cancel", "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
                IconButton("Save", "checkmark", isOn: true) { save() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    private var choices: [String] {
        var seen = Set<String>()
        return options.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func save() {
        var f = field
        f.options = options.map(\.text)
        do {
            try model.save(f)
            dismiss()
        } catch { problem = (error as? FormProblem)?.rawValue ?? "Can't save the field" }
    }
}
