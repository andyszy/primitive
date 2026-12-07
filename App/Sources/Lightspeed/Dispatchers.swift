import AppKit
import ChromeSource
import Foundation
import LightspeedAppLogic
import LightspeedCore

/// Where dispatched requests and their record live.
enum DispatchPaths {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lightspeed/dispatch-outbox", isDirectory: true)
    }
}

/// Writes the composed prompt to `<outbox>/<timestamp>.md` and logs sizes only.
/// Starts nothing.
struct LoggingDispatcher: ClaudeDispatcher {
    let outbox: URL

    init(outbox: URL = DispatchPaths.folder) { self.outbox = outbox }

    func dispatch(_ request: DispatchRequest) async throws -> DispatchReceipt {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let file = outbox.appendingPathComponent("\(f.string(from: request.createdAt)).md")
        let kind: String =
            switch request.kind {
            case .newSession: "new session"
            case .followUp(let id): "follow-up to session \(id)"
            }
        let body = "<!-- \(kind); target \(request.target.kind.rawValue) \(request.target.id) -->\n\n" + request.prompt + "\n"
        try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: file, options: .atomic)
        Log.notice("dispatch queued: \(request.target.kind.rawValue), instruction \(request.instruction.count) chars, prompt \(request.prompt.count) chars")
        return DispatchReceipt(requestID: request.id, reference: file.path)
    }
}

/// Opens a new Code session in the Claude desktop app with the prompt filled in
/// (`claude://code/new?q=…`), keeps the outbox file as the record, and, when
/// `dispatch.autoSend` is on, presses Return once in Claude to send it.
struct ClaudeAppDispatcher: ClaudeDispatcher {
    typealias Opener = @Sendable (URL) async throws -> Void
    let record: LoggingDispatcher
    let open: Opener
    /// nil: leave the text in Claude's composer for the user to send.
    let sender: (any ClaudeAutoSending)?
    /// Moves an extension tab into Claude in Chrome's new tab group; nil: don't.
    let adoption: (any AdoptionStarting)?

    init(outbox: URL = DispatchPaths.folder, open: @escaping Opener = ClaudeAppDispatcher.openInClaude,
         sender: (any ClaudeAutoSending)? = nil, adoption: (any AdoptionStarting)? = nil) {
        record = LoggingDispatcher(outbox: outbox)
        self.open = open
        self.sender = sender
        self.adoption = adoption
    }

    struct ClaudeNotInstalled: LocalizedError {
        var errorDescription: String? { "Couldn't open Claude. Is the Claude app installed?" }
    }

    @Sendable static func openInClaude(_ url: URL) async throws {
        let ws = NSWorkspace.shared
        guard ws.urlForApplication(toOpen: url) != nil else { throw ClaudeNotInstalled() }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await ws.open(url, configuration: config)
    }

    func dispatch(_ request: DispatchRequest) async throws -> DispatchReceipt {
        guard request.kind == .newSession else {
            throw DispatchError("The Claude app can't add text to an existing session yet.")
        }
        let receipt = try await record.dispatch(request)
        let (url, prompt, compacted) = ClaudeAppLink.url(for: request)
        if compacted { Log.notice("dispatch: prompt too long for the link, shortened the target guidance") }
        let returnTo = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        // Note the tab's profile's groups before Claude can make its own.
        let key = ChromeTabKey.parse(request.target.id.key)
        var watched: Int?
        // Chrome tabs only: Lightspeed's own pages have no adoption watcher.
        if request.target.kind == .tab, request.target.id.source == .chrome, let adoption, let pid = key.profileID, let tab = key.tabID {
            await adoption.watch(profileID: pid, tabId: tab)
            watched = tab
        }
        do {
            try await open(url)
        } catch {
            if let watched, let adoption { await adoption.cancel(tabId: watched) }
            throw error
        }
        if let sender {
            Task { await sender.send(prompt: prompt, returnTo: returnTo) }
        }
        return DispatchReceipt(requestID: request.id, reference: receipt.reference)
    }
}

struct DispatchError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Dispatchers {
    static let defaultsKey = "dispatcher"
    static let store = DispatchStore(directory: DispatchPaths.folder)

    static let autoSendKey = "dispatch.autoSend"

    /// Return pressed once in Claude after the text arrives. On unless turned off in the menu.
    static var autoSend: Bool {
        get { UserDefaults.standard.object(forKey: autoSendKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoSendKey) }
    }

    /// `defaults write dev.lightspeed.app dispatcher log` only writes the outbox file;
    /// anything else (the default, `app`) opens a new session in the Claude app.
    static func current() -> any ClaudeDispatcher {
        switch UserDefaults.standard.string(forKey: defaultsKey) {
        case "log": LoggingDispatcher()
        default: ClaudeAppDispatcher(sender: autoSend ? ClaudeAutoSender() : nil, adoption: AdoptionWatcher.shared)
        }
    }

    /// Facts the Item lacks: Chrome's tab/window ids and profile, the owning app.
    @MainActor static func context(for item: Item) -> DispatchContext {
        var c = DispatchContext()
        if item.id.source == .browser {
            // A Lightspeed page: the URL and title are all the prompt uses.
            c.bundleID = item.bundleID
            return c
        }
        switch item.kind {
        case .tab:
            let key = ChromeTabKey.parse(item.id.key)
            c.chromeTabID = key.tabID
            c.chromeWindowID = key.windowID ?? ChromeIntegration.source?.windowID(for: item)
            if let pid = key.profileID {
                c.chromeProfileLabel = ChromeIntegration.source?.connectedProfiles.first { $0.id == pid }?.label
            }
            c.bundleID = item.bundleID
        case .window:
            let pid = item.id.key.split(separator: ":").first.flatMap { pid_t($0) }
            let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
            c.appName = app?.localizedName ?? item.subtitle
            c.bundleID = app?.bundleIdentifier ?? item.bundleID
            c.windowTitle = item.title
        case .app:
            c.appName = item.title
            c.bundleID = item.bundleID
        default:
            break
        }
        return c
    }
}
