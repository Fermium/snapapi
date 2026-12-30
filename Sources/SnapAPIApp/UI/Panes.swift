import SnapCore
import FermiumCore
import FermiumUI
import FermiumUpdates
import SwiftUI

@MainActor
enum Panes {
    static let titles = ["Camera", "Editor", "Triggers", "Form", "Destinations", "History", "API", "About"]

    static func all(_ model: AppModel, updater: (any UpdateControls)?) -> [SettingsPane] {
        [
            SettingsPane(title: "Camera", symbol: "web.camera") { CameraPane(model: model) },
            SettingsPane(title: "Editor", symbol: "crop") { EditorPane(model: model) },
            SettingsPane(title: "Triggers", symbol: "timer") { TriggersPane(model: model) },
            SettingsPane(title: "Form", symbol: "list.bullet.rectangle") { FormPane(model: model) },
            SettingsPane(title: "Destinations", symbol: "paperplane") { DestinationsPane(model: model) },
            SettingsPane(title: "History", symbol: "clock") { HistoryPane(model: model) },
            SettingsPane(title: "API", symbol: "point.3.connected.trianglepath.dotted") { APIPane(model: model) },
            SettingsPane(title: "About", symbol: "info.circle") { AboutPane(updater: updater) },
        ]
    }
}

struct AboutPane: View {
    let updater: (any UpdateControls)?

    var body: some View {
        AboutView(identity: SnapApp.identity, icon: Image(nsImage: AppIcon.image(size: 192)), updates: updater,
                  licence: .bundled(thirdParty: [
                      .init(name: "libwebp", version: "1.6.0", licence: "BSD 3 Clause", url: URL(string: "https://chromium.googlesource.com/webm/libwebp"),
                            text: Bundle.main.url(forResource: "libwebp-LICENSE", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }),
                      .init(name: "Sparkle", licence: "MIT", url: URL(string: "https://sparkle-project.org")),
                      .init(name: "Hummingbird", licence: "Apache 2.0", url: URL(string: "https://github.com/hummingbird-project/hummingbird")),
                      .init(name: "SwiftNIO", licence: "Apache 2.0", url: URL(string: "https://github.com/apple/swift-nio")),
                      .init(name: "MCP Swift SDK", licence: "Apache 2.0", url: URL(string: "https://github.com/modelcontextprotocol/swift-sdk")),
                  ]))
            .frame(width: Style.paneWidth)
    }
}
