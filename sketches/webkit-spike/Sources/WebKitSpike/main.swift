// Throwaway spike: one window, a URL field, a WKWebView. Not part of Lightspeed.
import AppKit
import WebKit

@MainActor
final class BrowserWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
    NSTextFieldDelegate
{
    let window: NSWindow
    let webView: WKWebView
    let urlField = NSTextField()

    init(url: URL) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // persistent cookies and storage
        // Look like Safari so sites don't treat the page as an embedded webview.
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        config.preferences.isElementFullscreenEnabled = true
        webView = WKWebView(frame: .zero, configuration: config)
        webView.isInspectable = true  // right-click > Inspect Element, or Safari > Develop
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        super.init()

        urlField.placeholderString = "URL or search"
        urlField.delegate = self
        urlField.translatesAutoresizingMaskIntoConstraints = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self

        let content = NSView()
        content.addSubview(urlField)
        content.addSubview(webView)
        NSLayoutConstraint.activate([
            urlField.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            urlField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            urlField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            webView.topAnchor.constraint(equalTo: urlField.bottomAnchor, constant: 8),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        window.delegate = self
        window.center()
        window.title = "WebKit Spike"
        load(url)
    }

    func load(_ url: URL) {
        urlField.stringValue = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    // ⌘L-style: Return in the field navigates.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let text = urlField.stringValue.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: text), url.scheme != nil {
            load(url)
        } else if text.contains("."), !text.contains(" "), let url = URL(string: "https://" + text) {
            load(url)
        } else {
            var c = URLComponents(string: "https://www.google.com/search")!
            c.queryItems = [URLQueryItem(name: "q", value: text)]
            load(c.url!)
        }
        window.makeFirstResponder(webView)
        return true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        urlField.stringValue = webView.url?.absoluteString ?? ""
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let title = webView.title?.isEmpty == false ? webView.title! : "WebKit Spike"
        window.title = title
        Task { @MainActor in
            // Sketch of the detector that would surface a "Fill login" row in Lightspeed.
            if await LoginForm.hasPasswordField(in: webView) { self.window.title = title + "  [password field]" }
        }
    }

    /// Fills the FAKE test credential (see OPFill.swift). Never touches a password manager.
    func fillFakeLogin() {
        guard let url = webView.url else { return }
        Task { @MainActor in
            if let c = try? await FakeCredentialProvider().credentials(for: url).first {
                await LoginForm.fill(c, in: webView)
            }
        }
    }

    // target=_blank and window.open: open in the same view (a real build would make a new item).
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    func focusURLField() {
        window.makeFirstResponder(urlField)
        urlField.currentEditor()?.selectAll(nil)
    }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: BrowserWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arg = CommandLine.arguments.dropFirst().first
        let url = arg.flatMap(URL.init(string:)) ?? URL(string: "https://github.com/login")!
        controller = BrowserWindowController(url: url)
        buildMenu()
        controller?.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func focusLocation(_ sender: Any?) { controller?.focusURLField() }
    @objc func reload(_ sender: Any?) { controller?.webView.reload() }
    @objc func goBack(_ sender: Any?) { controller?.webView.goBack() }
    @objc func goForward(_ sender: Any?) { controller?.webView.goForward() }
    @objc func fillFake(_ sender: Any?) { controller?.fillFakeLogin() }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit WebKit Spike", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        // Standard Edit menu so ⌘C/⌘V/⌘A and text fields behave.
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let navItem = NSMenuItem()
        let nav = NSMenu(title: "Go")
        nav.addItem(withTitle: "Open Location", action: #selector(focusLocation(_:)), keyEquivalent: "l")
        nav.addItem(withTitle: "Reload", action: #selector(reload(_:)), keyEquivalent: "r")
        nav.addItem(withTitle: "Back", action: #selector(goBack(_:)), keyEquivalent: "[")
        nav.addItem(withTitle: "Forward", action: #selector(goForward(_:)), keyEquivalent: "]")
        let fake = nav.addItem(withTitle: "Fill Fake Test Login", action: #selector(fillFake(_:)), keyEquivalent: "f")
        fake.keyEquivalentModifierMask = [.command, .option]
        for item in nav.items { item.target = self }
        navItem.submenu = nav
        main.addItem(navItem)
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
