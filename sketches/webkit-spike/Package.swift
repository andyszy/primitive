// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WebKitSpike",
    platforms: [.macOS("27.0")],
    targets: [
        .executableTarget(name: "WebKitSpike", path: "Sources/WebKitSpike")
    ]
)
