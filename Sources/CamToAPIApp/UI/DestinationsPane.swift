import CamCore
import SwiftUI

/// Where snapshots go.
struct DestinationsPane: View {
    @Bindable var model: AppModel
    @State private var draft: DestinationDraft?
    @State private var deleting: Destination?
    @State private var problem: String?

    var body: some View {
        PaneForm {
            Section {
                ForEach(model.settings.destinations) { row($0) }
                if model.settings.destinations.isEmpty { Text("No destinations").foregroundStyle(.secondary) }
            } footer: {
                HStack {
                    if let problem { Note(problem, isProblem: true) }
                    Spacer()
                    IconButton("Add a destination", "plus") { draft = DestinationDraft() }
                }
            }
        }
        .sheet(item: $draft) { DestinationForm(model: model, draft: $0) }
        .confirmationDialog("Delete \(deleting?.title ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { d in
            Button("Delete", role: .destructive) { model.delete(d) }
        } message: { d in
            let waiting = model.queued[d.id] ?? 0
            Text(waiting == 0 ? "Its headers leave the Keychain too" : waiting == 1 ? "1 queued picture goes too" : "\(waiting) queued pictures go too")
        }
    }

    private func row(_ d: Destination) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.title).lineLimit(1)
                Text(detail(d)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(d.url)
            Spacer(minLength: 12)
            if let n = model.queued[d.id], n > 0 { Text("\(n) queued").font(.callout.monospacedDigit()).foregroundStyle(.secondary).padding(.trailing, 4) }
            IconButton("Edit \(d.title)", "slider.horizontal.3") { edit(d) }
            IconButton("Delete \(d.title)", "trash") { deleting = d }
        }
    }

    private func detail(_ d: Destination) -> String {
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
    @Environment(\.dismiss) private var dismiss

    private static let retryTimes: [(String, Double)] = [("10 minutes", 600), ("1 hour", 3600), ("6 hours", 21600), ("1 day", 86400), ("1 week", 604_800)]
    private static let timeouts: [Double] = [5, 10, 30, 60, 120]

    var body: some View {
        VStack(spacing: 0) {
            PaneForm {
                Section {
                    TextField("URL", text: $draft.url, prompt: Text(verbatim: "https://example.com/upload"))
                        .autocorrectionDisabled()
                    TextField("Name", text: $draft.destination.name, prompt: Text("Optional"))
                } footer: {
                    if isExposed { Note("Plain HTTP, others on the network can read the headers") }
                }
                Section {
                    Picker("Method", selection: $draft.destination.method) { ForEach(HTTPMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Picker("Body", selection: $draft.destination.body) {
                        Text("Form file").tag(BodyKind.multipart)
                        Text("Image only").tag(BodyKind.raw)
                    }
                    if draft.destination.body == .multipart { TextField("File field", text: $draft.destination.fieldName) }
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
                Section {
                    ForEach($draft.destination.headers) { $header in
                        HStack(spacing: 8) {
                            TextField("Header", text: $header.name, prompt: Text("Header")).frame(width: 190)
                            SecureField("Value", text: Binding(get: { draft.values[header.id] ?? "" }, set: { draft.values[header.id] = $0 }), prompt: Text("Value"))
                            IconButton("Delete the header", "minus") {
                                draft.values[header.id] = nil
                                draft.destination.headers.removeAll { $0.id == header.id }
                            }
                        }
                        .labelsHidden()
                    }
                    if draft.destination.headers.isEmpty { Text("No headers").foregroundStyle(.secondary) }
                } footer: {
                    HStack {
                        Note("Values are kept in the Keychain")
                        Spacer()
                        IconButton("Add a header", "plus") { draft.destination.headers.append(HeaderName(name: draft.destination.headers.isEmpty ? "Authorization" : "")) }
                    }
                }
                Section {
                    Picker("If sending fails", selection: $draft.destination.onFailure) {
                        Text("Queue").tag(FailurePolicy.queue)
                        Text("Drop").tag(FailurePolicy.drop)
                    }
                    if draft.destination.onFailure == .queue {
                        choice("Keep retrying for", $draft.destination.maxRetryTime, Self.retryTimes)
                    }
                    choice("Timeout", $draft.destination.timeout, Self.timeouts.map { ("\(Int($0)) seconds", $0) })
                }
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

    /// The usual values, plus the current one when settings.json has another.
    private func choice(_ title: String, _ value: Binding<Double>, _ options: [(String, Double)]) -> some View {
        Picker(title, selection: value) {
            ForEach(options, id: \.1) { Text($0.0).tag($0.1) }
            if !options.contains(where: { $0.1 == value.wrappedValue }) { Text("\(Int(value.wrappedValue)) seconds").tag(value.wrappedValue) }
        }
    }

    private var isExposed: Bool {
        guard !draft.destination.headers.isEmpty, let url = URL(string: draft.url), url.scheme?.lowercased() == "http", let host = url.host() else { return false }
        return !["localhost", "127.0.0.1", "::1"].contains(host)
    }

    private func save() {
        saving = true
        Task {
            do {
                try await model.save(draft)
                dismiss()
            } catch let e as DestinationProblem { problem = e.rawValue } catch { problem = "Can't save to the Keychain" }
            saving = false
        }
    }
}
