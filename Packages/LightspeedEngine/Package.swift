// swift-tools-version: 6.0
import PackageDescription

// The pure ranking engine: Snapshot + Query in, Results out. Foundation only, no I/O, no clocks.
let package = Package(
    name: "LightspeedEngine",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LightspeedEngine", targets: ["LightspeedEngine"])
    ],
    dependencies: [
        .package(path: "../LightspeedCore")
    ],
    targets: [
        .target(
            name: "LightspeedEngine",
            dependencies: ["LightspeedCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "LightspeedEngineTests",
            dependencies: ["LightspeedEngine", "LightspeedCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
