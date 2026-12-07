// swift-tools-version: 6.0
import PackageDescription

// Lightspeed app shell: menu bar agent, global hotkeys, the launcher panel and its SwiftUI UI.
// Depends only on LightspeedCore. The real engine and sources plug in through Composition.swift.
let package = Package(
    name: "Lightspeed",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(path: "../Packages/LightspeedCore")
    ],
    targets: [
        .executableTarget(
            name: "Lightspeed",
            dependencies: [.product(name: "LightspeedCore", package: "LightspeedCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
