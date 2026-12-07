import AppKit
import LightspeedAppLogic
import LightspeedCore
import WebKit

// MARK: - Lightspeed's built-in browser
//
// Each page is its own bare window: a WKWebView under a compact title bar (the page title and
// the traffic lights), with no tab strip and no toolbar. The panel is the address bar: ⌘L and
// ⌘T in a page summon it (see PageWindow). Lives in the app target rather than a package
// because the windows are tied to the panel, the hotkeys and the source registry.
//
// WKWebView rather than SwiftUI's WebPage/WebView (present in the macOS 27 SDK): the panel and
// the windows are AppKit, and WKWebView gives direct WKDownload, UI-delegate (window.open,
// file inputs) and first-responder control, matching the spike in sketches/webkit-spike.

@MainActor
final class Browser {
    static let shared = Browser()

    /// `browser.engine`: where pages chosen in the panel open. Read on every use. Always Chrome
    /// outside developer builds (BuildInfo.isDev), whatever is stored.
    static var engine: BrowserEngine {
        get {
            BrowserEngine(defaultsValue: UserDefaults.standard.string(forKey: BrowserEngine.defaultsKey),
                          builtInAllowed: BuildInfo.isDev)
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: BrowserEngine.defaultsKey) }
    }

    static let bundleID = "dev.lightspeed.app"
    static let sessionKey = "browser.session"
    static let frameKey = "browser.lastFrame"
    static let defaultSize = NSSize(width: 1180, height: 820)

    let source = BrowserSource()
    private(set) var pages: [PageWindowController] = []
    /// Off for debug runs, so the self-test neither restores nor overwrites the user's pages.
    var persistsSession = false
    private var terminating = false

    /// A page window became key (for the registry's MRU).
    var onFocus: ((ItemID) -> Void)?
    /// ⌘L / ⌘T in a page.
    var onSummon: ((PageSummon, PageWindowController) -> Void)?
    /// Called after every publish (the self-test waits on it).
    var onPublish: (() -> Void)?

    enum PageSummon { case addressBar, newPage }

    // MARK: configuration

    static func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // persistent cookies and storage, shared by every page
        // Sites see a Safari user agent (WebKit's default omits "Version/… Safari/…").
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        config.preferences.isElementFullscreenEnabled = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        return config
    }

    // MARK: pages

    func page(_ id: String) -> PageWindowController? { pages.first { $0.id == id } }

    /// The page window that is key right now, if any.
    var keyPage: PageWindowController? { pages.first { $0.window.isKeyWindow } }

    /// Opens `url` in a new page window and brings it forward.
    @discardableResult
    func open(_ url: URL, activate: Bool = true, frame: NSRect? = nil) -> PageWindowController {
        let page = PageWindowController(browser: self, configuration: Self.makeConfiguration(), frame: frame ?? nextFrame())
        add(page)
        page.load(url)
        if activate { bringForward(page) }
        Log.notice("browser: opened a page (\(pages.count) open)")
        return page
    }

    /// window.open / target=_blank: WebKit needs a web view made from its configuration.
    func openChild(configuration: WKWebViewConfiguration) -> WKWebView {
        let page = PageWindowController(browser: self, configuration: configuration, frame: nextFrame())
        add(page)
        bringForward(page)
        Log.notice("browser: opened a page from a link (\(pages.count) open)")
        return page.webView
    }

    private func add(_ page: PageWindowController) {
        pages.append(page)
        publish()
    }

    /// Fronts a page window and makes it key, so it takes typing.
    func bringForward(_ page: PageWindowController) {
        NSApp.activate(ignoringOtherApps: true)
        page.window.makeKeyAndOrderFront(nil)
    }

    @discardableResult
    func activate(pageID: String) -> Bool {
        guard let page = page(pageID) else { return false }
        if page.window.isMiniaturized { page.window.deminiaturize(nil) }
        bringForward(page)
        return true
    }

    @discardableResult
    func navigate(pageID: String, to url: URL) -> Bool {
        guard let page = page(pageID) else { return false }
        if url == page.currentURL { page.reload() } else { page.load(url) }
        bringForward(page)
        return true
    }

    func pageClosed(_ page: PageWindowController) {
        pages.removeAll { $0 === page }
        Log.notice("browser: closed a page (\(pages.count) open)")
        publish()
    }

    func pageFocused(_ page: PageWindowController) {
        onFocus?(page.itemID)
        publish()
    }

    /// Closes every page (self-test cleanup). Doesn't touch the saved session.
    func closeAll(_ which: [PageWindowController]? = nil) {
        for page in which ?? pages { page.window.close() }
    }

    // MARK: publishing

    func items() -> [Item] { pages.compactMap { $0.item() } }

    func publish() {
        source.publish(items())
        saveSession()
        onPublish?()
    }

    func faviconURL(for item: Item) -> URL? {
        guard item.id.source == .browser else { return nil }
        if let page = page(item.id.key), let icon = page.faviconURL { return icon }
        guard let url = item.url, let scheme = url.scheme, let host = url.host() else { return nil }
        return URL(string: "\(scheme)://\(host)/favicon.ico")
    }

    // MARK: frames

    /// The last frame a page was moved or sized to, cascaded off any page already sitting there.
    private func nextFrame() -> NSRect {
        var frame = UserDefaults.standard.string(forKey: Self.frameKey).map(NSRectFromString) ?? .zero
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if frame.width < 300 || frame.height < 200 || !visible.intersects(frame) {
            frame = NSRect(
                x: visible.midX - Self.defaultSize.width / 2, y: visible.midY - Self.defaultSize.height / 2,
                width: min(Self.defaultSize.width, visible.width), height: min(Self.defaultSize.height, visible.height))
        }
        var tries = 0
        while tries < 12, pages.contains(where: { abs($0.window.frame.minX - frame.minX) < 4 && abs($0.window.frame.maxY - frame.maxY) < 4 }) {
            frame.origin.x += 26
            frame.origin.y -= 26
            if !visible.contains(frame) { frame.origin = NSPoint(x: visible.minX + 20, y: visible.maxY - frame.height - 20) }
            tries += 1
        }
        return frame
    }

    func frameChanged(_ page: PageWindowController) {
        guard persistsSession, !terminating else { return }
        UserDefaults.standard.set(NSStringFromRect(page.window.frame), forKey: Self.frameKey)
        saveSession()
    }

    // MARK: session restore

    func saveSession() {
        guard persistsSession, !terminating else { return }
        let saved = pages.compactMap { p in p.currentURL.map { SavedPage(url: $0.absoluteString, frame: NSStringFromRect(p.window.frame)) } }
        let restorable = SavedPage.restorable(saved)
        if let data = try? JSONEncoder().encode(restorable) { UserDefaults.standard.set(data, forKey: Self.sessionKey) }
    }

    /// At quit: save what is open now, then stop saving (windows closing during quit must not
    /// empty the list).
    func prepareForTermination() {
        saveSession()
        terminating = true
    }

    /// At launch: reopen the pages that were open at quit, without stealing focus.
    func restoreSession() {
        guard persistsSession, let data = UserDefaults.standard.data(forKey: Self.sessionKey),
            let saved = try? JSONDecoder().decode([SavedPage].self, from: data)
        else { return }
        let pages = SavedPage.restorable(saved)
        for p in pages {
            guard let url = URL(string: p.url) else { continue }
            let page = PageWindowController(
                browser: self, configuration: Self.makeConfiguration(), frame: p.frame.map(NSRectFromString) ?? nextFrame())
            add(page)
            page.load(url)
            page.window.orderFront(nil)
        }
        if !pages.isEmpty { Log.notice("browser: restored \(pages.count) page(s)") }
    }
}

// MARK: - Source

/// Lightspeed's open pages as `.tab` items (SourceID "browser"). Registered in both engine
/// modes, so pages left open still show after switching back to Chrome.
final class BrowserSource: Source, @unchecked Sendable {
    let id: SourceID = .browser
    let displayName = "Lightspeed"
    let snapshots: AsyncStream<[Item]>
    private let continuation: AsyncStream<[Item]>.Continuation

    init() {
        (snapshots, continuation) = AsyncStream.makeStream(of: [Item].self, bufferingPolicy: .bufferingNewest(1))
    }

    func start() async { await MainActor.run { Browser.shared.publish() } }
    func stop() async {}

    func publish(_ items: [Item]) { continuation.yield(items) }

    /// ⌘↵ (openStandalone) does the same as ↵ (pages are already standalone windows), so it
    /// isn't advertised: that keeps a misleading "New Window" hint out of the footer.
    func supportedActions(for item: Item) -> [ActionKind] { [.activate, .close] }

    func perform(_ action: ActionKind, on item: Item) async throws {
        switch action {
        case .activate, .openStandalone:
            let ok = await MainActor.run { Browser.shared.activate(pageID: item.id.key) }
            if !ok { throw SourceError.itemNotFound(item.id) }
        case .close:
            let ok = await MainActor.run { () -> Bool in
                guard let page = Browser.shared.page(item.id.key) else { return false }
                page.window.performClose(nil)
                return true
            }
            if !ok { throw SourceError.itemNotFound(item.id) }
        default:
            throw SourceError.unsupported(action)
        }
    }
}

// MARK: - Page window

/// The window: page commands on ⌘-keys, before WebKit sees them. ⌘\ is deliberately not
/// handled here (password managers use it as a global shortcut).
final class PageWindow: NSWindow {
    weak var page: PageWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, let page else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == .command {
            switch key {
            case "l": page.summon(.addressBar); return true
            case "t": page.summon(.newPage); return true
            case "w": performClose(nil); return true
            case "r": page.reload(); return true
            case "[": page.goBack(); return true
            case "]": page.goForward(); return true
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            case "z": return NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
            default: break
            }
        } else if mods == [.command, .shift], key == "z" {
            return NSApp.sendAction(Selector(("redo:")), to: nil, from: self)
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class PageWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let id = UUID().uuidString.lowercased()
    let window: PageWindow
    let webView: WKWebView
    private weak var browser: Browser?
    private(set) var lastFocused = Date()
    private(set) var faviconURL: URL?
    /// The URL last asked for (before WebKit commits it).
    private var requestedURL: URL?
    /// Set while the error page is showing: the URL that failed.
    private(set) var failedURL: URL?
    private var errorNavigation: WKNavigation?
    private var observations: [NSKeyValueObservation] = []

    var itemID: ItemID { ItemID(source: .browser, key: id) }

    /// What the page is showing, as far as the user is concerned (the failed URL on an error page).
    var currentURL: URL? {
        if let failedURL { return failedURL }
        if let u = webView.url, u.absoluteString != "about:blank" { return u }
        return requestedURL ?? webView.url
    }

    var pageTitle: String {
        if failedURL != nil { return "Can\u{2019}t open this page" }
        if let t = webView.title, !t.isEmpty { return t }
        return currentURL?.host() ?? currentURL?.absoluteString ?? "New page"
    }

    init(browser: Browser, configuration: WKWebViewConfiguration, frame: NSRect) {
        self.browser = browser
        webView = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: configuration)
        window = PageWindow(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        super.init()
        window.setFrame(frame, display: false)
        window.page = self
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed  // no tab strip: each page is its own window
        window.titlebarSeparatorStyle = .none
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.minSize = NSSize(width: 360, height: 240)
        window.title = "New page"
        window.delegate = self

        webView.isInspectable = true  // right-click > Inspect Element
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.autoresizingMask = [.width, .height]
        window.contentView = webView

        observations = [
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.changed() }
            },
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.changed() }
            },
        ]
    }

    func item() -> Item? {
        let url = currentURL
        return Item(
            id: itemID, kind: .tab, title: pageTitle, subtitle: url?.host() ?? url?.scheme,
            detail: url?.absoluteString, keywords: ["lightspeed", "page"], badge: "Lightspeed", url: url,
            lastUsed: lastFocused, isOpen: true,
            icon: url.flatMap { ["http", "https"].contains($0.scheme ?? "") ? .favicon(pageURL: $0) : nil } ?? .bundleID(Browser.bundleID),
            bundleID: Browser.bundleID)
    }

    private func changed() {
        window.title = pageTitle
        browser?.publish()
    }

    // MARK: commands

    func load(_ url: URL) {
        requestedURL = url
        failedURL = nil
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
        changed()
    }

    func reload() {
        if let failed = failedURL { load(failed) } else { webView.reload() }
    }

    func goBack() { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }

    func summon(_ what: Browser.PageSummon) { browser?.onSummon?(what, self) }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        lastFocused = Date()
        // Typing goes to the page (its focused field, if any), not the window.
        if window.firstResponder === window { window.makeFirstResponder(webView) }
        browser?.pageFocused(self)
    }

    func windowDidMove(_ notification: Notification) { browser?.frameChanged(self) }
    func windowDidEndLiveResize(_ notification: Notification) { browser?.frameChanged(self) }

    func windowWillClose(_ notification: Notification) {
        observations.removeAll()
        webView.stopLoading()
        browser?.pageClosed(self)
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.shouldPerformDownload { return decisionHandler(.download) }
        // mailto:, claude:, zoommtg: and friends go to the app that handles them.
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(),
            !["http", "https", "file", "about", "data", "blob", "javascript"].contains(scheme)
        {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation !== errorNavigation { failedURL = nil }
        changed()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation === errorNavigation { errorNavigation = nil }
        changed()
        guard failedURL == nil else { return }
        // The page's declared icon, if any; otherwise /favicon.ico (Browser.faviconURL).
        webView.evaluateJavaScript(
            "(() => { const l = document.querySelector(\"link[rel~='icon'], link[rel='apple-touch-icon']\"); return l ? l.href : null })()"
        ) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, let s = result as? String, let u = URL(string: s), ["http", "https", "data"].contains(u.scheme ?? "") else { return }
                if self.faviconURL != u {
                    self.faviconURL = u
                    self.browser?.publish()
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        showError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        showError(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.error("browser: a page's web content process ended; reloading")
        webView.reload()
    }

    /// A plain error page in place of the content. Cancellations and downloads aren't errors.
    private func showError(_ error: any Error) {
        let e = error as NSError
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain", e.code == 102 { return }  // frame load interrupted (a download)
        let failing = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? requestedURL ?? webView.url
        Log.error("browser: page load failed (\(e.domain) \(e.code))")
        failedURL = failing
        let message = Self.escape(e.localizedDescription)
        let address = Self.escape(failing?.absoluteString ?? "")
        let html = """
            <!doctype html><html><head><meta charset="utf-8"><title>Can\u{2019}t open this page</title>
            <meta name="color-scheme" content="light dark">
            <style>body{font:15px -apple-system,system-ui,sans-serif;margin:0;display:grid;place-items:center;min-height:100vh;color:CanvasText;background:Canvas}
            main{max-width:520px;padding:32px}h1{font-size:22px;margin:0 0 10px}p{margin:6px 0;line-height:1.45}
            .u{color:GrayText;word-break:break-all;font-size:13px}.k{color:GrayText;font-size:13px;margin-top:18px}</style></head>
            <body><main><h1>Can\u{2019}t open this page</h1><p>\(message)</p><p class="u">\(address)</p>
            <p class="k">\u{2318}R tries again. \u{2318}L goes somewhere else.</p></main></body></html>
            """
        errorNavigation = webView.loadHTMLString(html, baseURL: nil)
        changed()
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: WKUIDelegate

    /// target=_blank links and window.open: a new page window.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        browser?.openChild(configuration: configuration)
    }

    func webViewDidClose(_ webView: WKWebView) { window.close() }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { completionHandler(response == .OK ? panel.urls : nil) }
        }
    }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        alert.beginSheetModal(for: window) { _ in MainActor.assumeIsolated { completionHandler() } }
    }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { r in MainActor.assumeIsolated { completionHandler(r == .alertFirstButtonReturn) } }
    }

    // MARK: WKDownloadDelegate (no UI: ~/Downloads, one log line)

    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping @MainActor (URL?) -> Void
    ) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let name = (suggestedFilename as NSString).lastPathComponent
        let safe = name.isEmpty || name == "." || name == ".." ? "download" : name
        var dest = dir.appendingPathComponent(safe)
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        Log.notice("browser: download finished, saved to Downloads (\(download.progress.completedUnitCount) bytes)")
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        Log.error("browser: download failed (\((error as NSError).code))")
    }
}
