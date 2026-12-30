import CoreGraphics
import Foundation

public enum FieldType: String, Codable, CaseIterable, Sendable {
    case text, toggle, choice
}

public struct FormField: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var label: String
    /// Its name in templates: {form.key}.
    public var key: String
    public var type: FieldType
    /// A toggle always has a value, so it ignores this.
    public var required: Bool
    /// "true" or "false" for a toggle, one of the options for a choice.
    public var defaultValue: String
    public var options: [String]
    /// Has a scan button, and gets scanned text first.
    public var fromBuBuCode: Bool

    public init(id: UUID = UUID(), label: String = "", key: String = "", type: FieldType = .text, required: Bool = false,
                defaultValue: String = "", options: [String] = [], fromBuBuCode: Bool = false) {
        self.id = id
        self.label = label
        self.key = key
        self.type = type
        self.required = required
        self.defaultValue = defaultValue
        self.options = options
        self.fromBuBuCode = fromBuBuCode
    }

    public static func isKey(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
    }

    /// A key made from the label: "Part number" gives "part_number".
    public static func key(from label: String) -> String {
        let plain = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return String(words.joined(separator: "_").prefix(64))
    }

    public var isRequired: Bool { required && type != .toggle }

    /// What the field starts with.
    public var start: String { type == .toggle ? (defaultValue == "true" ? "true" : "false") : defaultValue }

    /// The value as the field stores it, or nil when it doesn't fit.
    public func accept(_ value: String) -> String? {
        switch type {
        case .text: return Self.oneLine(value)
        case .toggle:
            switch value.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "on", "1": return "true"
            case "false", "no", "off", "0": return "false"
            default: return nil
            }
        case .choice: return options.first { $0 == value } ?? options.first { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
    }

    /// Text fields hold one line. A reader's trailing Return isn't part of the barcode.
    public static func oneLine(_ value: String) -> String {
        value.trimmingCharacters(in: .newlines).components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The field ready to save, or what is wrong with it. `others` are the keys already taken.
    public func validated(others: Set<String>) throws(FormProblem) -> FormField {
        var f = self
        f.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        f.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if f.key.isEmpty { f.key = Self.key(from: f.label) }
        guard !f.label.isEmpty else { throw .label }
        guard Self.isKey(f.key) else { throw .key }
        guard !others.contains(f.key) else { throw .duplicate }
        if type == .choice {
            f.options = options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard f.options.count >= 2 else { throw .options }
            guard Set(f.options.map { $0.lowercased() }).count == f.options.count else { throw .sameOption }
            if !f.options.contains(f.defaultValue) { f.defaultValue = "" }
        } else {
            f.options = []
        }
        if type == .toggle { f.defaultValue = f.start }
        if type != .text { f.fromBuBuCode = false }
        return f
    }
}

public enum FormProblem: String, Error, Sendable {
    case label = "Enter a label"
    case key = "Use letters, digits, - and _ in the key"
    case duplicate = "Another field has this key"
    case options = "Add at least two choices"
    case sameOption = "Two choices are the same"
}

/// Values a caller sends along with a snapshot.
public struct SnapInput: Hashable, Sendable {
    /// nil when the caller said nothing about the form.
    public var values: [String: String]?
    public var scannedText: String?

    public init(values: [String: String]? = nil, scannedText: String? = nil) {
        self.values = values
        self.scannedText = scannedText
    }
}

public enum InputError: Error, Equatable, Sendable {
    case formOff
    case unknownField(String)

    public var code: String {
        switch self {
        case .formOff: "form_off"
        case .unknownField: "unknown_field"
        }
    }

    public var message: String {
        switch self {
        case .formOff: "The form is off, turn it on in Settings, Form"
        case .unknownField(let key): "The form has no field \(key)"
        }
    }
}

public struct FormSettings: Codable, Hashable, Sendable {
    public var on: Bool
    public var fields: [FormField]

    public init(on: Bool = false, fields: [FormField] = []) {
        self.on = on
        self.fields = fields
    }

    public var isActive: Bool { on && !fields.isEmpty }
    public var keys: Set<String> { Set(fields.map(\.key)) }

    public struct Plan: Equatable, Sendable {
        public var asks: Bool
        public var values: [String: String]
        /// Scanned text that found no field to go to.
        public var leftOver: Bool
    }

    /// Puts together defaults, given values and scanned text, and decides whether a person has to be asked.
    /// A caller who gives every required field isn't asked. One who gives nothing is, like any other trigger.
    public func plan(_ input: SnapInput) throws(InputError) -> Plan {
        guard isActive else {
            if input.values?.isEmpty == false { throw .formOff }
            return Plan(asks: false, values: [:], leftOver: input.scannedText != nil)
        }
        var values = Dictionary(fields.map { ($0.key, $0.start) }, uniquingKeysWith: { a, _ in a })
        var given = Set<String>(), allFit = true
        for (key, value) in input.values ?? [:] {
            guard let field = fields.first(where: { $0.key == key }) else { throw .unknownField(key) }
            if let v = field.accept(value) {
                values[key] = v
                if !v.isEmpty { given.insert(key) }
            } else {
                allFit = false
            }
        }
        var leftOver = false
        if let text = input.scannedText.map(FormField.oneLine), !text.isEmpty {
            let empty = fields.filter { $0.type == .text && values[$0.key]!.isEmpty }
            if let target = empty.first(where: \.fromBuBuCode) ?? empty.first {
                values[target.key] = text
                given.insert(target.key)
            } else {
                leftOver = true
            }
        }
        let said = input.values != nil || !given.isEmpty
        let complete = fields.allSatisfy { !$0.isRequired || given.contains($0.key) }
        return Plan(asks: !(said && complete && allFit), values: values, leftOver: leftOver)
    }

    /// The first field that still needs a value.
    public func firstMissing(_ values: [String: String]) -> Int? {
        fields.firstIndex { $0.isRequired && (values[$0.key] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Plausible values for the live examples.
    public var examples: [String: String] {
        Dictionary(fields.map { f in
            (f.key, f.start.isEmpty ? (f.type == .choice ? f.options.first ?? "" : "4006381333931") : f.start)
        }, uniquingKeysWith: { a, _ in a })
    }
}

public struct FormRequest: Sendable {
    public var capture: UUID
    public var picture: CGImage
    public var form: FormSettings
    public var values: [String: String]

    public init(capture: UUID, picture: CGImage, form: FormSettings, values: [String: String]) {
        self.capture = capture
        self.picture = picture
        self.form = form
        self.values = values
    }
}

/// Whoever shows the form. nil means the person cancelled.
public protocol FormAsking: Sendable {
    func ask(_ request: FormRequest) async -> [String: String]?
}
