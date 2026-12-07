import AppKit
import ChromeSource
import CryptoKit
import LightspeedAppLogic
import LightspeedCore
import LightspeedEngine
import SwiftUI

/// App-side glue for the Chrome source: the native-messaging registration, URL routing, the
/// ⌘L pass-through and favicons.
@MainActor
enum ChromeIntegration {
    static var source: ChromeSource? { Composition.chromeSource }
    static let bundleID = ChromeItemMapper.bundleID

    // MARK: native messaging registration

    /// The host binary inside the running bundle (the app lives in ~/Applications).
    static var hostPath: String { NativeHostInstaller.hostPath(inAppBundle: Bundle.main.bundleURL) }
    static var manifestURL: URL { NativeHostInstaller.manifestURL(in: NativeHostInstaller.manifestDirectory()) }

    /// Writes `dev.lightspeed.chrome.json` into the NativeMessagingHosts folder of Google Chrome
    /// and of every other Chromium browser that has been run here (Arc, Dia, Brave, Edge,
    /// Vivaldi), and only when it is missing or points somewhere else. Those files are the only
    /// things Lightspeed writes in a browser's folder.
    static func installRegistrationIfNeeded() {
        let path = hostPath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            Log.error("chrome: host binary missing from the bundle; registration skipped")
            return
        }
        let browsers = [ChromiumBrowsers.chrome] + ChromiumBrowsers.installed().filter { $0 != ChromiumBrowsers.chrome }
        for browser in browsers {
            let dir = browser.manifestDirectory()
            if NativeHostInstaller.isInstalled(hostPath: path, directory: dir) {
                Log.notice("chrome: helper registration present and current (\(browser.name))")
                continue
            }
            do {
                try NativeHostInstaller.install(hostPath: path, directory: dir)
                Log.notice("chrome: helper registration written (\(browser.name))")
            } catch {
                Log.error("chrome: helper registration failed (\(browser.name)): \(error.localizedDescription)")
            }
        }
    }

    /// "Remove Chrome helper registration": deletes that one file from every browser's folder.
    static func removeRegistration() {
        for browser in ChromiumBrowsers.all {
            do {
                try NativeHostInstaller.uninstall(directory: browser.manifestDirectory())
            } catch {
                Log.error("chrome: removing helper registration failed (\(browser.name)): \(error.localizedDescription)")
            }
        }
        Log.notice("chrome: helper registration removed")
    }

    static var registrationInstalled: Bool { FileManager.default.fileExists(atPath: manifestURL.path) }

    /// The helper's Chrome Web Store listing. Uses the same ID as the host's allowed origins.
    static let storeListingURL = URL(
        string: "https://chromewebstore.google.com/detail/lightspeed-helper/\(NativeHostInstaller.storeExtensionID)")!

    /// Opens the store listing in Chrome (the default browser if Chrome isn't installed).
    static func openStoreListing() {
        let url = storeListingURL
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                Log.error("chrome: opening the store listing failed (\(error.localizedDescription)); using the default browser")
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
        }
        Log.notice("chrome: opened the helper's store listing")
    }

    /// The unpacked extension folder in the source tree, written into Info.plist by build.sh
    /// for developer builds only. Release builds leave it out and use the store listing.
    static var extensionFolder: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "LightspeedChromeExtensionPath") as? String).map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
    }

    // MARK: show

    /// Reads tabs with AppleScript while no extension is connected. Never awaited by the show.
    static func refreshOnShow() {
        guard let source else { return }
        Task.detached(priority: .userInitiated) { await source.refreshNow() }
    }

    // MARK: URL routing

    /// Where an http(s) URL from the panel goes: Chrome, a Lightspeed page, or the system
    /// (see BrowserRouting.route for the rules; `browser.engine` picks Chrome or Lightspeed).
    static func route(_ url: URL, verb: Verb, key: ActKey, mode: SummonMode, origin: PageOrigin) -> URLRoute {
        BrowserRouting.route(
            url, verb: verb, key: key, mode: mode, engine: Browser.engine, origin: origin,
            chromeAvailable: source != nil, chromeConnected: source?.isConnected ?? false)
    }

    /// Whether an http(s) URL from the panel should go to Chrome (engine `chrome`, from elsewhere).
    static func routesToChrome(_ url: URL, mode: SummonMode) -> Bool {
        route(url, verb: .open, key: .primary, mode: mode, origin: .elsewhere).opensInChrome
    }

    /// Opens `url` for a row: in the current tab or page (⌘L mode, Go/Reload), in a new Chrome
    /// tab or Lightspeed page, or with NSWorkspace. Chrome failures fall back to NSWorkspace.
    static func open(_ url: URL, verb: Verb, key: ActKey, mode: SummonMode, origin: PageOrigin = .elsewhere) {
        let route = route(url, verb: verb, key: key, mode: mode, origin: origin)
        switch route {
        case .system:
            NSWorkspace.shared.open(url)
        case .lightspeedNewPage:
            Browser.shared.open(url)
            Log.notice("browser: routed to a new page (\(verb))")
        case .lightspeedNavigate(let pageID):
            if Browser.shared.navigate(pageID: pageID, to: url) {
                Log.notice("browser: navigated the current page (\(verb))")
            } else {
                Browser.shared.open(url)
            }
        case .chromeCurrentTab, .chromeNewTab:
            guard let source else {
                NSWorkspace.shared.open(url)
                return
            }
            let inCurrentTab = route == .chromeCurrentTab
            Task {
                do {
                    if inCurrentTab {
                        try await source.navigateCurrentTab(to: url)
                    } else {
                        try await source.openTab(url)
                    }
                    Log.notice("chrome: \(inCurrentTab ? "navigated current tab" : "opened tab") (\(verb))")
                } catch {
                    Log.error("chrome: routing failed (\(error)); opening with NSWorkspace")
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}

// MARK: - Favicons

/// Favicons for Chrome rows: the tab's own favicon URL (http(s) or data:), fetched off-main,
/// cached in memory and on disk by host. Rows never wait on it: they show the Chrome icon until
/// the image is in.
final class FaviconLoader: @unchecked Sendable {
    static let shared = FaviconLoader()
    private let memory = NSCache<NSString, NSImage>()
    private let lock = NSLock()
    private var inFlight: Set<String> = []
    private var resolved: Set<String> = []
    /// Sites whose icon has been loaded this run (a count, for diagnostics).
    var resolvedCount: Int { lock.withLock { resolved.count } }
    private let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("dev.lightspeed.app/favicons", isDirectory: true)
    }()
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()

    /// Cache key: the page's host (one icon per site).
    static func key(for item: Item) -> String? {
        guard let host = item.url?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host
    }

    func cached(_ item: Item) -> NSImage? {
        guard let k = Self.key(for: item) else { return nil }
        return memory.object(forKey: k as NSString)
    }

    /// Returns the image if it can be had; never throws, never blocks the caller's actor.
    func load(_ item: Item, faviconURL: URL?) async -> NSImage? {
        guard let k = Self.key(for: item) else { return nil }
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let file = directory.appendingPathComponent(Self.fileName(k))
        let claimed: Bool = lock.withLock { inFlight.insert(k).inserted }
        guard claimed else { return nil }
        defer { lock.withLock { _ = inFlight.remove(k) } }

        let data: Data? = await Task.detached(priority: .utility) { [session] () -> Data? in
            if let d = try? Data(contentsOf: file) { return d }
            guard let src = faviconURL else { return nil }
            var bytes: Data?
            switch src.scheme?.lowercased() {
            case "data": bytes = try? Data(contentsOf: src)
            case "http", "https": bytes = try? await session.data(from: src).0
            default: bytes = nil  // chrome:// and friends: not fetchable
            }
            if let bytes, NSImage(data: bytes) != nil {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? bytes.write(to: file, options: .atomic)
                return bytes
            }
            return nil
        }.value
        guard let data, let image = NSImage(data: data) else { return nil }
        lock.withLock { _ = resolved.insert(k) }
        image.size = NSSize(width: 24, height: 24)
        memory.setObject(image, forKey: k as NSString)
        return image
    }

    private static func fileName(_ host: String) -> String {
        SHA256.hash(data: Data(host.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - "Add Chrome helper…" window

@MainActor
final class ChromeHelperWindowController {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            w.title = "Lightspeed Helper for Chrome"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ChromeHelperView())
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct ChromeHelperView: View {
    @State private var copied = false
    @State private var connectedProfiles = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add the helper to Chrome")
                .font(.title2.weight(.semibold))
            Text("With the helper, Lightspeed shows your Chrome tabs, history and bookmarks, and switches tabs instantly. Add it once in each Chrome profile you use.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Click Open in Chrome Web Store below.")
                step(2, "Click Add to Chrome, then Add extension.")
                step(3, "For another profile, switch to it in Chrome and do the same.")
            }
            HStack(spacing: 10) {
                Button("Open in Chrome Web Store") { ChromeIntegration.openStoreListing() }
                    .keyboardShortcut(.defaultAction)
                if connectedProfiles > 0 {
                    Label("Connected (\(connectedProfiles) profile\(connectedProfiles == 1 ? "" : "s"))", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            if let folder = ChromeIntegration.extensionFolder {
                Divider()
                developerSteps(folder)
            }
        }
        .padding(22)
        .frame(width: 520, alignment: .topLeading)
        .task {
            // Show the moment Chrome connects, so nobody has to guess whether it worked.
            while !Task.isCancelled {
                connectedProfiles = ChromeIntegration.source.map { $0.isConnected ? $0.connectedProfiles.count : 0 } ?? 0
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Developer builds only (build.sh writes the folder into Info.plist): load the unpacked copy.
    private func developerSteps(_ folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Developer build: load the unpacked copy instead").font(.headline)
            step(1, "In Chrome, go to chrome://extensions and turn on Developer mode.")
            step(2, "Click Load unpacked and choose the extension folder.")
            step(3, "The card should read ID \(NativeHostInstaller.extensionID).")
            HStack(spacing: 10) {
                Button("Copy chrome://extensions") {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString("chrome://extensions", forType: .string)
                    copied = true
                }
                Button("Show Extension Folder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                if copied { Text("Copied").foregroundStyle(.secondary) }
            }
        }
        .font(.callout)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n).").monospacedDigit().foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
