// swift-tools-version: 6.0
import PackageDescription

// Claude sessions source: Code-tab and Cowork sessions from the Claude desktop app,
// overlaid with live CLI processes. Reads only small prefixes of the session files.
let package = Package(
    name: "ClaudeSource",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "ClaudeSource", targets: ["ClaudeSource"]),
        .executable(name: "claude-source-dump", targets: ["claude-source-dump"]),
    ],
    dependencies: [
        .package(path: "../LightspeedCore")
    ],
    targets: [
        .target(
            name: "ClaudeSource",
            dependencies: [.product(name: "LightspeedCore", package: "LightspeedCore")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "claude-source-dump",
            dependencies: [
                "ClaudeSource",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ClaudeSourceTests",
            dependencies: [
                "ClaudeSource",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
