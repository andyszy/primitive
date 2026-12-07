// swift-tools-version: 6.0
import PackageDescription

// Sessions of other AI apps (ChatGPT, GitHub Copilot), read from their local SQLite stores.
// Swift 5 language mode: SQLite and FSEvents are C APIs.
let package = Package(
    name: "AgentAppSources",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "AgentAppSources", targets: ["AgentAppSources"])
    ],
    dependencies: [
        .package(path: "../LightspeedCore")
    ],
    targets: [
        .target(
            name: "AgentAppSources",
            dependencies: [.product(name: "LightspeedCore", package: "LightspeedCore")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "AgentAppSourcesTests",
            dependencies: ["AgentAppSources", .product(name: "LightspeedCore", package: "LightspeedCore")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
