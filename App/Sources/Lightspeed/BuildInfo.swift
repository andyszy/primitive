import Foundation

/// Facts about how this copy of the app was built.
enum BuildInfo {
    /// Developer build: build.sh without `--release` writes `PrimitiveDevBuild` = true into
    /// Info.plist. A bare binary outside an .app bundle (`swift run`) also counts, since release
    /// builds are always bundles. Turns on experimental features such as the built-in browser.
    static let isDev: Bool = {
        if let flag = Bundle.main.object(forInfoDictionaryKey: "PrimitiveDevBuild") as? Bool { return flag }
        return Bundle.main.bundleURL.pathExtension != "app"
    }()
}
