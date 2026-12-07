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

    /// The unpacked extension folder in the source tree (written into Info.plist by build.sh).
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

// MARK: - "Install helper extension…" window

@MainActor
final class ChromeHelperWindowController {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled, .closable],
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add the helper to Chrome")
                .font(.title2.weight(.semibold))
            Text("Do this once in each Chrome profile you use. Lightspeed then shows your tabs, history and bookmarks, and switches tabs instantly.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                step(1, "In Chrome, open a new tab, type chrome://extensions in the address bar and press Return.")
                step(2, "Turn on Developer mode (the switch at the top right).")
                step(3, "Click Load unpacked.")
                step(4, "Choose the extension folder (Show Extension Folder below opens it in Finder) and click Select.")
                step(5, "A card called Lightspeed Helper appears. Its ID should read oacjclaoelpmehgfcnoiagjalkjkciib.")
            }
            HStack(spacing: 10) {
                Button("Copy chrome://extensions") {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString("chrome://extensions", forType: .string)
                    copied = true
                }
                Button("Show Extension Folder") {
                    if let url = ChromeIntegration.extensionFolder {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                .disabled(ChromeIntegration.extensionFolder == nil)
                if copied { Text("Copied").foregroundStyle(.secondary) }
            }
            Text("To add it to another profile, switch profiles from the picture at the top right of Chrome and start again at step 1.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(22)
        .frame(width: 520, alignment: .topLeading)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n).").monospacedDigit().foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
