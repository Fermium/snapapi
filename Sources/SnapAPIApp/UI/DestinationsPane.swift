import SnapCore
import SwiftUI
import UniformTypeIdentifiers

/// Where snapshots go.
struct DestinationsPane: View {
    @Bindable var model: AppModel
    @State private var draft: DestinationDraft?
    @State private var deleting: Destination?
    @State private var problem: String?

    var body: some View {
        PaneForm(isLong: model.settings.destinations.count > 9) {
            Section {
                ForEach(model.settings.destinations) { row($0) }
                if model.settings.destinations.isEmpty { Text("No destinations").foregroundStyle(.secondary) }
            } footer: {
                HStack {
                    if let problem { Note(problem, isProblem: true) }
                    Spacer()
                    Menu {
                        Button("URL") { draft = DestinationDraft() }
                        Button("Folder") { draft = DestinationDraft(Destination(kind: .folder, fileName: Destination.folderFileName)) }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("Add a destination")
                    .help("Add a destination")
                }
            }
        }
        .sheet(item: $draft) { DestinationForm(model: model, draft: $0) }
        .confirmationDialog("Delete \(deleting?.title ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { d in
            Button("Delete", role: .destructive) { model.delete(d) }
        } message: { d in
            let waiting = model.queued[d.id] ?? 0
            Text(waiting == 0 ? (d.kind == .folder ? "The files in the folder stay" : "Its headers leave the Keychain too") : waiting == 1 ? "1 queued picture goes too" : "\(waiting) queued pictures go too")
        }
    }

    private func row(_ d: Destination) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.title).lineLimit(1)
                if let key = d.missingKey(model.settings.form.keys) {
                    Note("Unknown placeholder {form.\(key)}", isProblem: true)
                } else {
                    Text(detail(d)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .help(d.kind == .folder ? d.folder : d.url)
            Spacer(minLength: 12)
            if let n = model.queued[d.id], n > 0 { Text("\(n) queued").font(.callout.monospacedDigit()).foregroundStyle(.secondary).padding(.trailing, 4) }
            IconButton("Edit \(d.title)", "slider.horizontal.3") { edit(d) }
            IconButton("Delete \(d.title)", "trash") { deleting = d }
        }
    }

    private func detail(_ d: Destination) -> String {
        if d.kind == .folder { return "\((d.folder as NSString).abbreviatingWithTildeInPath), \(d.encoding.format.title)" }
        let address = d.url.replacing(/^https?:\/\//, with: "")
        return "\(d.method.rawValue) \(address), \(d.encoding.format.title)"
    }

    private func edit(_ d: Destination) {
        Task {
            do {
                draft = DestinationDraft(d, secrets: try await model.vault.secrets(for: d))
                problem = nil
            } catch { problem = "Can't read the Keychain" }
        }
    }
}

extension DestinationDraft: Identifiable {
    public var id: UUID { destination.id }
}

struct DestinationForm: View {
    let model: AppModel
    @State var draft: DestinationDraft
    @State private var problem: String?
    @State private var saving = false
    @State private var choosing = false
    /// The rows whose value is shown.
    @State private var shown: Set<UUID> = []
    @Environment(\.dismiss) private var dismiss

    private static let retryTimes: [(String, Double)] = [("10 minutes", 600), ("1 hour", 3600), ("6 hours", 21600), ("1 day", 86400), ("1 week", 604_800)]
    private static let timeouts: [Double] = [5, 10, 30, 60, 120]

    var body: some View {
        VStack(spacing: 0) {
            PaneForm(isLong: !isFolder) {
                if isFolder { folderPlace } else { urlPlace }
                if !isFolder { request }
                image
                if !isFolder {
                    rows("Header", $draft.destination.headers, first: "Authorization", secret: true)
                    rows("Parameter", $draft.destination.parameters, first: "", secret: false)
                }
                failure
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { draft.destination.folder = url.path }
            }
            HStack(spacing: 4) {
                if let problem { Note(problem, isProblem: true) }
                Spacer()
                IconButton("Cancel", "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
                IconButton("Save", "checkmark", isOn: true) { save() }.keyboardShortcut(.defaultAction).disabled(saving)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    private var isFolder: Bool { draft.destination.kind == .folder }

    private func template(_ title: String, _ text: Binding<String>, _ use: TemplateField.Use, prompt: String = "") -> TemplateField {
        TemplateField(title: title, text: text, prompt: prompt, use: use, format: draft.destination.encoding.format, facts: model.exampleFacts, form: model.settings.form)
    }

    private var name: some View { TextField("Name", text: $draft.destination.name, prompt: Text("Optional")) }

    private var folderPlace: some View {
        Section {
            Row("Folder") {
                Text(draft.destination.folder.isEmpty ? "None" : (draft.destination.folder as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(draft.destination.folder)
                IconButton("Choose a folder", "folder") { choosing = true }
            }
            template("File name", $draft.destination.fileName, .path)
            name
        } footer: { Note("A / in the file name makes a subfolder") }
    }

    private var urlPlace: some View {
        Section {
            template("URL", $draft.url, .url, prompt: "https://example.com/upload")
            name
        } footer: {
            if isExposed { Note("Plain HTTP, others on the network can read the headers") }
        }
    }

    private var request: some View {
        Section {
            Picker("Method", selection: $draft.destination.method) { ForEach(HTTPMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Picker("Body", selection: $draft.destination.body) {
                Text("Form file").tag(BodyKind.multipart)
                Text("Image only").tag(BodyKind.raw)
            }
            if draft.destination.body == .multipart {
                TextField("File field", text: $draft.destination.fieldName)
                template("File name", $draft.destination.fileName, .path, prompt: "Automatic")
            }
        }
    }

    private var image: some View {
        Section {
            Picker("Format", selection: $draft.destination.encoding.format) { ForEach(ImageFormat.allCases) { Text($0.title).tag($0) } }
            if draft.destination.encoding.format.isLossy {
                LabeledContent("Quality") {
                    HStack(spacing: 8) {
                        Slider(value: $draft.destination.encoding.quality, in: 0.1...1).tint(Style.accent).frame(width: 180).accessibilityLabel("Quality")
                        Text(draft.destination.encoding.quality, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func rows(_ title: String, _ list: Binding<[HeaderName]>, first: String, secret: Bool) -> some View {
        Section {
            ForEach(list) { $item in
                HStack(alignment: .top, spacing: 8) {
                    TextField(title, text: $item.name, prompt: Text(title)).frame(width: 170).padding(.top, 6)
                    let value = Binding(get: { draft.values[item.id] ?? "" }, set: { draft.values[item.id] = $0 })
                    if secret, !shown.contains(item.id) {
                        SecureField("Value", text: value, prompt: Text("Value")).padding(.top, 6)
                    } else {
                        template("Value", value, secret ? .header : .text, prompt: "Value")
                    }
                    if secret {
                        let isShown = shown.contains(item.id)
                        IconButton(isShown ? "Hide the value" : "Show the value", isShown ? "eye.slash" : "eye") {
                            if isShown { shown.remove(item.id) } else { shown.insert(item.id) }
                        }
                    }
                    IconButton("Delete the \(title.lowercased())", "minus") {
                        let id = item.id
                        draft.values[id] = nil
                        list.wrappedValue.removeAll { $0.id == id }
                    }
                }
                .labelsHidden()
            }
            if list.wrappedValue.isEmpty { Text(secret ? "No headers" : "No parameters").foregroundStyle(.secondary) }
        } footer: {
            HStack {
                Note(secret ? "Values are kept in the Keychain" : draft.destination.body == .raw ? "Added to the URL's query" : "Sent as form fields with the file")
                Spacer()
                IconButton("Add a \(title.lowercased())", "plus") { list.wrappedValue.append(HeaderName(name: list.wrappedValue.isEmpty ? first : "")) }
            }
        }
    }

    private var failure: some View {
        Section {
            Picker(isFolder ? "If saving fails" : "If sending fails", selection: $draft.destination.onFailure) {
                Text("Queue").tag(FailurePolicy.queue)
                Text("Drop").tag(FailurePolicy.drop)
            }
            if draft.destination.onFailure == .queue { choice("Keep retrying for", $draft.destination.maxRetryTime, Self.retryTimes) }
            if !isFolder { choice("Timeout", $draft.destination.timeout, Self.timeouts.map { ("\(Int($0)) seconds", $0) }) }
        }
    }

    /// The usual values, plus the current one when settings.json has another.
    private func choice(_ title: String, _ value: Binding<Double>, _ options: [(String, Double)]) -> some View {
        Picker(title, selection: value) {
            ForEach(options, id: \.1) { Text($0.0).tag($0.1) }
            if !options.contains(where: { $0.1 == value.wrappedValue }) { Text("\(Int(value.wrappedValue)) seconds").tag(value.wrappedValue) }
        }
    }

    private var isExposed: Bool {
        guard !draft.destination.headers.isEmpty, case let parts = URLComponents(string: String(draft.url.prefix { $0 != "{" })), parts?.scheme?.lowercased() == "http", let host = parts?.host else { return false }
        return !["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    private func save() {
        saving = true
        Task {
            do {
                try await model.save(draft)
                dismiss()
            } catch let e as DestinationProblem { problem = e.message } catch { problem = "Can't save to the Keychain" }
            saving = false
        }
    }
}
