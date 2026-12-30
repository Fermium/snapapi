import FermiumCore
import Foundation

public struct CaptureFormat: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case video, photo }
    public var kind: Kind
    public var width: Int
    public var height: Int

    public init(kind: Kind, width: Int, height: Int) {
        self.kind = kind
        self.width = width
        self.height = height
    }

    public var id: String { "\(kind.rawValue)-\(width)x\(height)" }
    public var title: String { "\(width) × \(height)" }
}

public struct CameraInfo: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var formats: [CaptureFormat]

    public init(id: String, name: String, formats: [CaptureFormat]) {
        self.id = id
        self.name = name
        self.formats = formats
    }
}

/// Whether callers of the API and MCP may change settings. The same three choices as in the other apps.
public enum SettingsGrant: String, Codable, CaseIterable, Sendable {
    case off, timed, always

    public static let length: TimeInterval = 45 * 60
}

public struct AppSettings: Codable, Hashable, Sendable {
    /// nil is the system's default camera. The name is kept to show when it's unplugged.
    public var cameraID: String?
    public var cameraName: String?
    /// nil is the largest video format.
    public var format: CaptureFormat?
    public var edit: Edit
    public var timerOn: Bool
    public var timerSeconds: Double
    public var cronOn: Bool
    public var cron: String
    public var shortcut: Shortcut?
    public var destinations: [Destination]
    public var form: FormSettings
    public var httpOn: Bool
    public var mcpOn: Bool
    public var port: Int
    public var showsSnapshots: Bool
    public var grant: SettingsGrant
    public var grantEnds: Date?
    /// Which version of the app wrote the file. Files before 3 don't say.
    public var version: Int

    static let currentVersion = 3
    /// 47311 is Peel Good Inc., 47320 Wallboard and 47340 Holler.
    public static let defaultPort = 47350
    /// What 0.1.0 and 0.2.0 used, which is Holler's.
    static let oldPort = 47340
    public static let ports = 1024...65535
    public static let timerRange: ClosedRange<Double> = 1...604_800

    public init() {
        edit = Edit()
        timerOn = false
        timerSeconds = 300
        cronOn = false
        cron = "0 9 * * 1-5"
        destinations = []
        form = FormSettings()
        httpOn = false
        mcpOn = false
        port = Self.defaultPort
        showsSnapshots = true
        grant = .off
        version = Self.currentVersion
    }

    public func mayChangeSettings(at now: Date = Date()) -> Bool {
        switch grant {
        case .off: false
        case .timed: grantEnds.map { $0 > now } ?? false
        case .always: true
        }
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cameraID = try c.decodeIfPresent(String.self, forKey: .cameraID)
        cameraName = try c.decodeIfPresent(String.self, forKey: .cameraName)
        format = try c.decodeIfPresent(CaptureFormat.self, forKey: .format)
        edit = try c.decodeIfPresent(Edit.self, forKey: .edit) ?? edit
        timerOn = try c.decodeIfPresent(Bool.self, forKey: .timerOn) ?? timerOn
        let seconds = try c.decodeIfPresent(Double.self, forKey: .timerSeconds) ?? timerSeconds
        timerSeconds = min(max(seconds, Self.timerRange.lowerBound), Self.timerRange.upperBound)
        cronOn = try c.decodeIfPresent(Bool.self, forKey: .cronOn) ?? cronOn
        cron = try c.decodeIfPresent(String.self, forKey: .cron) ?? cron
        shortcut = try c.decodeIfPresent(Shortcut.self, forKey: .shortcut)
        destinations = try c.decodeIfPresent([Destination].self, forKey: .destinations) ?? destinations
        form = try c.decodeIfPresent(FormSettings.self, forKey: .form) ?? form
        httpOn = try c.decodeIfPresent(Bool.self, forKey: .httpOn) ?? httpOn
        mcpOn = try c.decodeIfPresent(Bool.self, forKey: .mcpOn) ?? mcpOn
        let p = try c.decodeIfPresent(Int.self, forKey: .port) ?? port
        port = Self.ports.contains(p) ? p : Self.defaultPort
        // Once, so someone who wants that port later can have it.
        if try c.decodeIfPresent(Int.self, forKey: .version) == nil, port == Self.oldPort { port = Self.defaultPort }
        showsSnapshots = try c.decodeIfPresent(Bool.self, forKey: .showsSnapshots) ?? showsSnapshots
        grant = try c.decodeIfPresent(SettingsGrant.self, forKey: .grant) ?? grant
        grantEnds = try c.decodeIfPresent(Date.self, forKey: .grantEnds)
    }
}

/// settings.json and logo.png in the support folder.
public struct SettingsFile: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    var file: URL { folder.appendingPathComponent("settings.json") }
    var logoFile: URL { folder.appendingPathComponent("logo.png") }

    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: file) else { return AppSettings() }
        do {
            return try JSONDecoder().decode(AppSettings.self, from: data)
        } catch {
            // Kept, so the destinations can be recovered by hand.
            let aside = folder.appendingPathComponent("settings.unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: file, to: aside)
            AppLog.error("app", "settings.json can't be read, moved to settings.unreadable.json")
            return AppSettings()
        }
    }

    public func save(_ settings: AppSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try PrivateFiles.folder(folder)
        try PrivateFiles.write(encoder.encode(settings), to: file)
    }

    public func logo() -> Data? { try? Data(contentsOf: logoFile) }

    public func saveLogo(_ data: Data?) throws {
        guard let data else {
            try? FileManager.default.removeItem(at: logoFile)
            return
        }
        try PrivateFiles.folder(folder)
        try PrivateFiles.write(data, to: logoFile)
    }
}
