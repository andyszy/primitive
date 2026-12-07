// swift-tools-version: 6.0
import PackageDescription

// System-level sources: installed/running apps and open windows.
// Swift 5 language mode: the AX, FSEvents and workspace APIs are C callbacks and
// non-Sendable CF types. Public types are still Sendable-correct.
let package = Package(
    name: "SystemSources",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SystemSources", targets: ["SystemSources"]),
        .executable(name: "system-sources-dump", targets: ["system-sources-dump"]),
    ],
    dependencies: [
        .package(path: "../LightspeedCore")
    ],
    targets: [
        .target(
            name: "SystemSources",
            dependencies: [.product(name: "LightspeedCore", package: "LightspeedCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "system-sources-dump",
            dependencies: [
                "SystemSources",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SystemSourcesTests",
            dependencies: [
                "SystemSources",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
