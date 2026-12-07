// swift-tools-version: 6.0
import PackageDescription

// Shared value types and the Source protocol. No AppKit, no I/O.
// Every other Lightspeed package depends on this one; keep it small and stable.
let package = Package(
    name: "LightspeedCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LightspeedCore", targets: ["LightspeedCore"])
    ],
    targets: [
        .target(name: "LightspeedCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "LightspeedCoreTests", dependencies: ["LightspeedCore"]),
    ]
)
