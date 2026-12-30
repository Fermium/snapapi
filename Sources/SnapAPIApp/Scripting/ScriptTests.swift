import AppKit
import SnapCore
import FermiumUI
import OSAKit

/// `SnapAPI --run-scripts <folder>`: runs every script in the folder against a pretend app and prints what each returned.
/// The scripts talk to this same process, so the events are real but macOS has nobody's permission to ask for.
/// There is no camera, no Keychain, no window and none of the user's files: a drawn frame, memory and a folder of its own.
@MainActor
enum ScriptTests {
    private struct Camera: FrameSource {
        func frame(_ request: FrameRequest) async throws -> CGImage {
            // Long enough to notice if a command blocked the app.
            try await Task.sleep(for: .milliseconds(120))
            return try await SyntheticFrameSource(width: 640, height: 360).frame(request)
        }
    }

    private struct Scanner: BarcodeScanning { func scan() async throws -> String { "4006381333931" } }

    static func run(_ arguments: [String]) -> Bool {
        guard let i = arguments.firstIndex(of: "--run-scripts"), i + 1 < arguments.count else { return false }
        let folder = URL(fileURLWithPath: arguments[i + 1])
        let app = SnapApplication.shared
        app.setActivationPolicy(.prohibited)
        let formats = [CaptureFormat(kind: .video, width: 1920, height: 1080), CaptureFormat(kind: .video, width: 1280, height: 720), CaptureFormat(kind: .photo, width: 2592, height: 1944)]
        let cameras = [CameraInfo(id: "desk", name: "Desk", formats: formats), CameraInfo(id: "door", name: "Door", formats: [formats[1]])]
        let model = AppModel(.init(support: folder.appendingPathComponent("support"), store: MemoryStore(), source: { _ in Camera() }, cameras: { cameras },
                                   access: { .granted }, scanner: Scanner(), showForm: { _ in }, policy: RetryPolicy(base: 60, cap: 60), live: false))
        Script.model = model
        Script.showSettings = { say("settings", $0 ?? "") }
        // The main thread must stay free while scripts wait.
        var last = Date(), longest: TimeInterval = 0
        let beat = Timer(timeInterval: 0.01, repeats: true) { _ in
            MainActor.assumeIsolated {
                longest = max(longest, Date().timeIntervalSince(last))
                last = Date()
            }
        }
        RunLoop.main.add(beat, forMode: .common)
        Task {
            await model.start()
            let scripts = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["applescript", "js"].contains($0.pathExtension) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            last = Date()
            longest = 0
            for script in scripts {
                let (name, source, isJS) = (script.lastPathComponent, (try? String(contentsOf: script, encoding: .utf8)) ?? "", script.pathExtension == "js")
                say(name, await withCheckedContinuation { done in
                    Thread.detachNewThread { done.resume(returning: execute(source, isJS)) }
                })
            }
            say("longest", String(Int(longest * 1000)))
            exit(0)
        }
        app.run()
        return true
    }

    private static func say(_ name: String, _ text: String) {
        print("\(name)\t\(text.replacingOccurrences(of: "\n", with: " "))")
        fflush(stdout)
    }

    private nonisolated static func execute(_ source: String, _ isJS: Bool) -> String {
        guard let language = OSALanguage(forName: isJS ? "JavaScript" : "AppleScript") else { return "no language" }
        let script = OSAScript(source: source, language: language)
        var error: NSDictionary?
        var shown: NSAttributedString?
        guard script.executeAndReturnDisplayValue(&shown, error: &error) != nil else {
            let number = error?[OSAScriptErrorNumberKey] as? Int ?? 0
            return "error \(number): \(error?[OSAScriptErrorMessageKey] as? String ?? "")"
        }
        return shown?.string ?? ""
    }
}
