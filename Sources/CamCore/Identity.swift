import FermiumCore
import Foundation

public enum CamApp {
    public static let bundleID = "com.fermium.camtoapi"
    public static let name = "Cam to API"
    public static let developmentVersion = "0.2.0"

    /// The CLI sits in Contents/Helpers of the app, so the app's own Info.plist has the version for both.
    public static var bundle: Bundle {
        if Bundle.main.bundleIdentifier == bundleID { return .main }
        let helper = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        let app = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if let found = Bundle(url: app), found.bundleIdentifier == bundleID { return found }
        return .main
    }

    public static var version: String {
        guard bundle.bundleIdentifier == bundleID else { return developmentVersion }
        return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? developmentVersion
    }

    public static var identity: AppIdentity {
        AppIdentity(bundleID: bundleID, name: name, folderName: name, version: version,
                    build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")
    }

    /// CAMTOAPI_SUPPORT_DIR moves everything elsewhere, for tests.
    public static var paths: AppPaths { AppPaths(identity: identity, envPrefix: "CAMTOAPI") }

    public static func configureLog() {
        AppLog.configure(identity: identity, categories: ["app", "camera", "send", "queue", "api", "mcp"], paths: paths)
    }
}
