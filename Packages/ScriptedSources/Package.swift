// swift-tools-version: 6.0
import PackageDescription

// AppleScript-backed sources for apps that can't be watched (Safari, Terminal, iTerm2, Notes,
// Ghostty): the launcher re-reads them when it is shown. Swift 5 language mode: sysctl and
// libproc are C APIs.
let package = Package(
    name: "ScriptedSources",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "ScriptedSources", targets: ["ScriptedSources"])
    ],
    dependencies: [
        .package(path: "../LightspeedCore")
    ],
    targets: [
        .target(
            name: "ScriptedSources",
            dependencies: [.product(name: "LightspeedCore", package: "LightspeedCore")]
        ),
        .testTarget(
            name: "ScriptedSourcesTests",
            dependencies: ["ScriptedSources", .product(name: "LightspeedCore", package: "LightspeedCore")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
