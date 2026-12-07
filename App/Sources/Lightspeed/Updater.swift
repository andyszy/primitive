import AppKit
import Sparkle

/// Sparkle auto-updates for release builds. The feed URL and public key come from Info.plist
/// (`SUFeedURL`, `SUPublicEDKey`, set by build.sh). Developer builds without a feed URL skip
/// Sparkle entirely, so a local build never nags about updates.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?

    /// True when this build has a feed to check.
    var isEnabled: Bool { controller != nil }

    func start() {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String != nil,
            Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String != nil
        else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    @objc func checkForUpdates(_ sender: Any?) {
        controller?.checkForUpdates(sender)
    }
}
