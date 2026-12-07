// swift-tools-version: 6.0
import PackageDescription

// Chrome source: open tabs, history and bookmarks pushed by the Primitive Helper extension
// through a native messaging host, with an AppleScript fallback for tabs when no extension
// is connected. ChromeWire holds the framing, the Unix socket and the host relay; it has no
// dependencies so the host binary stays tiny.
let package = Package(
    name: "ChromeSource",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "ChromeSource", targets: ["ChromeSource"]),
        .library(name: "ChromeWire", targets: ["ChromeWire"]),
        .executable(name: "primitive-chrome-host", targets: ["primitive-chrome-host"]),
        .executable(name: "chrome-source-dump", targets: ["chrome-source-dump"]),
    ],
    dependencies: [
        .package(path: "../LightspeedCore")
    ],
    targets: [
        .target(
            name: "ChromeWire",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ChromeSource",
            dependencies: [
                "ChromeWire",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "primitive-chrome-host",
            dependencies: ["ChromeWire"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "chrome-source-dump",
            dependencies: [
                "ChromeSource",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ChromeSourceTests",
            dependencies: [
                "ChromeSource",
                "ChromeWire",
                .product(name: "LightspeedCore", package: "LightspeedCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
