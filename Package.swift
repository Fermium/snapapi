// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "cam-to-api",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/Fermium/fermium-kit", .upToNextMinor(from: "0.4.5")),
        .package(url: "https://github.com/Fermium/fermium-api", .upToNextMinor(from: "0.1.3")),
        // WebP encoding: ImageIO reads WebP but can't write it.
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode", exact: "1.6.0"),
    ],
    targets: [
        // Everything that doesn't need a window or a camera: image pipeline, cron, queue, history, control socket.
        .target(name: "CamCore", dependencies: [
            .product(name: "FermiumCore", package: "fermium-kit"),
            .product(name: "libwebp", package: "libwebp-Xcode"),
        ]),
        // The command line. It becomes Contents/Helpers/camtoapi in the app.
        .executableTarget(name: "camtoapi", dependencies: ["CamCore"]),
        // Not "CamToAPI": that name and "camtoapi" are the same file on a case-insensitive disk.
        .executableTarget(name: "CamToAPIApp", dependencies: [
            "CamCore",
            .product(name: "FermiumCore", package: "fermium-kit"),
            .product(name: "FermiumUI", package: "fermium-kit"),
            .product(name: "FermiumUpdates", package: "fermium-kit"),
            .product(name: "FermiumAPI", package: "fermium-api"),
        ]),
        .testTarget(name: "CamCoreTests", dependencies: ["CamCore"]),
        .testTarget(name: "CamAppTests", dependencies: ["CamToAPIApp", "CamCore", .product(name: "FermiumAPI", package: "fermium-api")]),
        .testTarget(name: "CopyTests", dependencies: [.product(name: "FermiumTesting", package: "fermium-kit")]),
    ],
    swiftLanguageModes: [.v6]
)
