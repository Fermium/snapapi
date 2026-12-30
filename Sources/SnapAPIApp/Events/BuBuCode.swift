import AppKit
import SnapCore
import FermiumCore

protocol BarcodeScanning: Sendable {
    /// The text of one barcode.
    func scan() async throws -> String
}

enum ScanError: Error, Equatable {
    case notInstalled, notAllowed, tooOld, cancelled, timedOut, busy, didNotStart
    /// In BuBuCode's own words.
    case refused(String)

    var message: String {
        switch self {
        case .notInstalled: "BuBuCode isn't installed"
        case .notAllowed: "Allow BuBuCode in System Settings, Privacy & Security, Automation"
        case .tooOld: "Update BuBuCode to scan from here"
        case .cancelled: "Scan cancelled"
        case .timedOut: "No barcode found in time"
        case .busy: "BuBuCode is already scanning"
        case .didNotStart: "BuBuCode didn't start"
        case .refused(let text): text
        }
    }

    init(number: Int, text: String?) {
        self = switch number {
        case -128: .cancelled
        case -1712: .timedOut
        case -1743, -1744: .notAllowed
        case -1708: .tooOld
        case -600, -609: .didNotStart
        case 1001: .busy
        default: .refused(text.map(Copy.lines).flatMap { $0.isEmpty ? nil : String($0.prefix(200)) } ?? "BuBuCode couldn't scan")
        }
    }
}

/// Asks BuBuCode for a barcode with an Apple event. Every wait is off the main thread.
struct BuBuCode: BarcodeScanning {
    static let bundleID = "com.fermium.bubucode"
    static let timeout: TimeInterval = 60

    /// Sends an event and waits for its reply. Replaced in tests.
    var send: @Sendable (NSAppleEventDescriptor, TimeInterval) throws -> NSAppleEventDescriptor = { event, timeout in
        try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
    }
    /// Starts the app when it isn't running. Replaced in tests.
    var launch: @Sendable () async throws -> Void = { try await Self.start() }

    static func event() -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(EventCode.buBuClass), eventID: AEEventID(EventCode.scan),
                                           targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID),
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(double: timeout), forKeyword: EventCode.timeout)
        return event
    }

    func scan() async throws -> String {
        try await launch()
        let send = send
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let reply: NSAppleEventDescriptor
                    // A little longer than the scan itself, so BuBuCode's own answer comes first.
                    do { reply = try send(Self.event(), Self.timeout + 10) } catch { throw ScanError(number: (error as NSError).code, text: nil) }
                    return try Self.read(reply)
                })
            }
        }
    }

    static func read(_ reply: NSAppleEventDescriptor) throws -> String {
        if let number = reply.paramDescriptor(forKeyword: EventCode.errorNumber)?.int32Value, number != 0 {
            throw ScanError(number: Int(number), text: reply.paramDescriptor(forKeyword: EventCode.errorText)?.stringValue)
        }
        guard let text = reply.paramDescriptor(forKeyword: EventCode.direct)?.forKeyword(EventCode.text)?.stringValue, !text.isEmpty else {
            throw ScanError.refused("BuBuCode sent no text")
        }
        return text
    }

    @MainActor static var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }

    @MainActor private static func start() async throws {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { throw ScanError.notInstalled }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration) } catch {
            AppLog.warning("app", "BuBuCode didn't start: \((error as NSError).code)")
            throw ScanError.didNotStart
        }
    }
}
