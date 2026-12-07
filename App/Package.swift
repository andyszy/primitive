// swift-tools-version: 6.0
import PackageDescription

// Lightspeed app shell: menu bar agent, global hotkeys, the launcher panel and its SwiftUI UI.
// The engine and sources are wired in Sources/Lightspeed/Composition.swift.
// LightspeedAppLogic holds the pure, unit-tested pieces (verb -> action, recents de-duplication).
let package = Package(
    name: "Lightspeed",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(path: "../Packages/LightspeedCore"),
        .package(path: "../Packages/LightspeedEngine"),
        .package(path: "../Packages/ClaudeSource"),
        .package(path: "../Packages/SystemSources"),
        .package(path: "../Packages/ChromeSource"),
        .package(path: "../Packages/AgentAppSources"),
        .package(path: "../Packages/ScriptedSources"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        .target(
            name: "LightspeedAppLogic",
            dependencies: [
                .product(name: "LightspeedCore", package: "LightspeedCore"),
                .product(name: "LightspeedEngine", package: "LightspeedEngine"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "Lightspeed",
            dependencies: [
                "LightspeedAppLogic",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
                .product(name: "LightspeedEngine", package: "LightspeedEngine"),
                .product(name: "ClaudeSource", package: "ClaudeSource"),
                .product(name: "SystemSources", package: "SystemSources"),
                .product(name: "ChromeSource", package: "ChromeSource"),
                .product(name: "ChromeWire", package: "ChromeSource"),
                .product(name: "AgentAppSources", package: "AgentAppSources"),
                .product(name: "ScriptedSources", package: "ScriptedSources"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // Debug CLI for the running app (see ControlServer.swift).
        .executableTarget(
            name: "lightspeed-ctl",
            dependencies: [.product(name: "ChromeWire", package: "ChromeSource")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "LightspeedAppLogicTests",
            dependencies: [
                "LightspeedAppLogic",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
                .product(name: "LightspeedEngine", package: "LightspeedEngine"),
            ]
        ),
    ]
)
