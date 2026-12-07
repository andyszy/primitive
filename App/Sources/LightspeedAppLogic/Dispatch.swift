import Foundation
import LightspeedCore

/// ⇥ on a row attaches an instruction to it; ↵ dispatches a Claude session to carry it out.
/// Everything here is pure (or plain file IO for the store) so it can be unit-tested.

/// What can take an instruction.
public enum Instructable {
    public static func accepts(_ item: Item) -> Bool {
        switch item.kind {
        case .tab, .window, .app: true
        // Sessions: the Claude app can't prefill an existing session yet, so no instruction.
        case .session, .history, .bookmark, .web, .document: false
        }
    }
}

/// Facts about the target gathered by the app at dispatch time (the Item alone lacks them).
public struct DispatchContext: Codable, Sendable, Equatable {
    /// Chrome's own tab id (extension only; nil under the AppleScript fallback).
    public var chromeTabID: Int?
    public var chromeWindowID: Int?
    public var chromeProfileLabel: String?
    public var appName: String?
    public var bundleID: String?
    public var windowTitle: String?

    public init(
        chromeTabID: Int? = nil, chromeWindowID: Int? = nil, chromeProfileLabel: String? = nil,
        appName: String? = nil, bundleID: String? = nil, windowTitle: String? = nil
    ) {
        self.chromeTabID = chromeTabID
        self.chromeWindowID = chromeWindowID
        self.chromeProfileLabel = chromeProfileLabel
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
    }
}

public enum DispatchKind: Codable, Sendable, Equatable {
    /// Start a new background Claude session.
    case newSession
    /// Send the instruction to an existing Claude session.
    case followUp(sessionId: String)
}

public struct DispatchRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var target: Item
    public var instruction: String
    public var context: DispatchContext
    public var kind: DispatchKind
    /// The full text the session receives.
    public var prompt: String

    public init(target: Item, instruction: String, context: DispatchContext, id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.createdAt = createdAt
        self.target = target
        self.instruction = instruction
        self.context = context
        let (kind, prompt) = DispatchPrompt.compose(target: target, instruction: instruction, context: context)
        self.kind = kind
        self.prompt = prompt
    }
}

public struct DispatchReceipt: Codable, Sendable, Equatable {
    public var requestID: UUID
    /// Where it went: an outbox file path, a session id, a process id.
    public var reference: String
    public init(requestID: UUID, reference: String) {
        self.requestID = requestID
        self.reference = reference
    }
}

/// Starts (or forwards to) a Claude session. Implementations live in the app.
public protocol ClaudeDispatcher: Sendable {
    func dispatch(_ request: DispatchRequest) async throws -> DispatchReceipt
}

public enum DispatchPrompt {
    /// The instruction verbatim first, then a "Target" block and plain guidance. No extra
    /// rules: dispatched sessions run with Claude's default behaviour.
    public static func compose(
        target: Item, instruction: String, context: DispatchContext, compact: Bool = false
    ) -> (DispatchKind, String) {
        switch target.kind {
        case .session:
            return (.followUp(sessionId: target.id.key), instruction)
        case .tab where target.id.source == .browser:
            return (.newSession, instruction + "\n\n" + (compact ? compactLightspeedPage(target) : lightspeedPage(target)))
        case .tab where target.id.source == .chrome:
            return (.newSession, instruction + "\n\n" + (compact ? compactChromeTab(target, context) : chromeTab(target, context)))
        case .tab:
            // Safari, Terminal and other apps' tabs: described like a window of that app.
            return (.newSession, instruction + "\n\n" + window(target, context))
        case .window:
            return (.newSession, instruction + "\n\n" + window(target, context))
        case .app:
            return (.newSession, instruction + "\n\n" + app(target, context))
        case .history, .bookmark, .web, .document:
            return (.newSession, instruction)
        }
    }

    static func chromeTab(_ item: Item, _ c: DispatchContext) -> String {
        let tabID = c.chromeTabID.map(String.init) ?? "unknown"
        var lines = [
            "Target",
            "- Chrome tab id: \(tabID)",
            "- Window id: \(c.chromeWindowID.map(String.init) ?? "unknown")",
            "- URL: \(item.url?.absoluteString ?? "unknown")",
            "- Title: \(item.title)",
            "- Chrome profile: \(c.chromeProfileLabel ?? "unknown")",
            "",
        ]
        lines.append("This is a tab the user already has open. Work on that exact tab.")
        lines.append("")
        if let id = c.chromeTabID {
            // An extension tab: Lightspeed moves it into Claude in Chrome's new tab group.
            lines += [
                "1. First, with Claude in Chrome: call tabs_context_mcp with createIfEmpty: true. Lightspeed then moves the user's tab (Chrome tab id \(id)) into this session's tab group within a few seconds. Call tabs_context_mcp again, waiting a second or two between tries, up to three times. If tab id \(id) is listed, work on it directly: it is the user's real tab, with its state intact.",
                "2. If it never appears (it may be in a different Chrome profile from the one Claude in Chrome is connected to), use the Control Chrome tools (mcp__Control_Chrome__*) if available: list the tabs, find this one by tab id \(id) (the same id Chrome's AppleScript reports), else by exact URL, else by title, and act on it in place.",
                "3. If neither works, open the same URL in a new tab in your tab group and work on that copy. In your reply, say that you worked on a copy and that the original tab's unsaved state (scroll position, form input) didn't carry over.",
                "4. Don't close or navigate the user's tab unless the instruction asks for it, and leave it where it is when you're done.",
            ]
        } else {
            lines += [
                "1. If the Control Chrome tools (mcp__Control_Chrome__*) are available, use them: list the tabs, find this one by exact URL, else by title (the tab id is unknown), and act on it in place.",
                "2. Otherwise use Claude in Chrome. It can only use tabs in its own tab group, so open the same URL in a new tab there and work on that copy, in the browser whose profile matches the one above. In your reply, say that you worked on a copy and that the original tab's unsaved state (scroll position, form input) didn't carry over.",
                "3. Don't close or navigate the user's original tab unless the instruction asks for it.",
            ]
        }
        return lines.joined(separator: "\n")
    }

    /// The same target in fewer words, for when the full prompt won't fit in the app link.
    static func compactChromeTab(_ item: Item, _ c: DispatchContext) -> String {
        let tabID = c.chromeTabID.map(String.init) ?? "unknown"
        return [
            "Target: Chrome tab id \(tabID), window \(c.chromeWindowID.map(String.init) ?? "unknown"), profile \(c.chromeProfileLabel ?? "unknown")",
            "URL: \(item.url?.absoluteString ?? "unknown")",
            c.chromeTabID != nil
                ? "It's already open. Claude in Chrome: call tabs_context_mcp with createIfEmpty: true; Lightspeed moves tab \(tabID) into your group in a few seconds, so check again (up to 3 tries) and work on it directly. Else find it with Control Chrome tools (id, else exact URL, else title) and act in place. Else open the URL in a new tab in your group, work on the copy, and say so. Don't close or navigate the user's tab unless asked; leave it where it is."
                : "It's already open. With Control Chrome tools, find it (exact URL, else title) and act in place. Otherwise open the URL in a new Claude in Chrome tab (matching profile), work on the copy, and say so. Don't close or navigate the original unless asked.",
        ].joined(separator: "\n")
    }

    /// A page open in Lightspeed's built-in browser. Claude can't reach it, so it works on a copy
    /// in Claude in Chrome when it needs the page at all.
    static func lightspeedPage(_ item: Item) -> String {
        [
            "Target",
            "- URL: \(item.url?.absoluteString ?? "unknown")",
            "- Title: \(item.title)",
            "- Open in: Lightspeed's built-in browser (not Chrome)",
            "",
            "The user has this page open in Lightspeed's built-in browser, which Claude can't control yet, and it isn't one of their Chrome tabs, so don't look for it there.",
            "1. If you can do the task from the URL and title alone, do that.",
            "2. If you need to read or act on the page, open the same URL in a new tab with Claude in Chrome and work on that copy. It's a copy: the sign-in state may differ from the user's Lightspeed page (they may be signed in there and not in Chrome, or the other way round), and scroll position and form input don't carry over. In your reply, say that you worked on a copy in Chrome.",
        ].joined(separator: "\n")
    }

    static func compactLightspeedPage(_ item: Item) -> String {
        [
            "Target: a page open in Lightspeed's built-in browser (not a Chrome tab; Claude can't control it yet)",
            "URL: \(item.url?.absoluteString ?? "unknown")",
            "If you need the page, open the URL in a new Claude in Chrome tab and work on that copy (sign-in state may differ), and say so.",
        ].joined(separator: "\n")
    }

    static func window(_ item: Item, _ c: DispatchContext) -> String {
        let name = c.appName ?? item.subtitle ?? "unknown"
        return [
            "Target",
            "- App: \(name)",
            "- Bundle id: \(c.bundleID ?? item.bundleID ?? "unknown")",
            "- Window title: \(c.windowTitle ?? item.title)",
            "",
            "Use computer control of this Mac to work in that window of \(name).",
        ].joined(separator: "\n")
    }

    static func app(_ item: Item, _ c: DispatchContext) -> String {
        [
            "Target",
            "- App: \(c.appName ?? item.title)",
            "- Bundle id: \(c.bundleID ?? item.bundleID ?? "unknown")",
        ].joined(separator: "\n")
    }
}

/// The Claude desktop app's link for a new Code session with the composer prefilled:
/// `claude://code/new?q=<prompt>`. It doesn't send; the user presses Return in Claude.
/// No `folder=`: that makes Claude ask "another app wants Claude to work in…".
public enum ClaudeAppLink {
    /// The app's URL sanitiser treats values past 8192 characters as suspect; stay under.
    public static let maxEncodedQuery = 8000

    public static func url(prompt: String) -> URL {
        URL(string: "claude://code/new?q=" + ClaudeModes.encode(prompt))!
    }

    static func encodedLength(_ prompt: String) -> Int { ClaudeModes.encode(prompt).count }

    /// The link for a request. When the full prompt is too long, the Target guidance is
    /// shortened; the user's instruction is never cut.
    public static func url(for request: DispatchRequest) -> (url: URL, prompt: String, compacted: Bool) {
        if encodedLength(request.prompt) <= maxEncodedQuery {
            return (url(prompt: request.prompt), request.prompt, false)
        }
        let (_, compact) = DispatchPrompt.compose(
            target: request.target, instruction: request.instruction, context: request.context, compact: true)
        return (url(prompt: compact), compact, true)
    }
}

/// Chrome tab item keys (see ChromeItemMapper): "<profileId>:<tabId>" from the extension,
/// "as:<windowId>:<index>" from AppleScript.
public enum ChromeTabKey {
    public static func parse(_ key: String) -> (profileID: String?, tabID: Int?, windowID: Int?) {
        let parts = key.split(separator: ":").map(String.init)
        if parts.first == "as", parts.count == 3 { return (nil, nil, Int(parts[1])) }
        if parts.count >= 2, let tab = Int(parts.last!) {
            return (parts.dropLast().joined(separator: ":"), tab, nil)
        }
        return (nil, nil, nil)
    }
}

/// Dispatched requests, newest first: in memory, mirrored to `dispatches.json` in `directory`.
/// Later the panel can show "Dispatched: <instruction>" rows from it.
public final class DispatchStore: @unchecked Sendable {
    public static let limit = 200
    private let lock = NSLock()
    private let file: URL
    private var items: [DispatchRequest]

    public init(directory: URL) {
        file = directory.appendingPathComponent("dispatches.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        items = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([DispatchRequest].self, from: $0) } ?? []
    }

    public var all: [DispatchRequest] { lock.withLock { items } }

    public func record(_ request: DispatchRequest) throws {
        let snapshot: [DispatchRequest] = lock.withLock {
            items.removeAll { $0.id == request.id }
            items.insert(request, at: 0)
            if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
            return items
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(snapshot).write(to: file, options: .atomic)
    }
}

/// Whether the text in Claude's composer is our prompt, before Lightspeed presses Return.
/// Whitespace is collapsed because the composer may render blank lines differently.
public enum ComposerMatch {
    public static let prefixLength = 60

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0 == "\u{00A0}" }).joined(separator: " ")
    }

    public static func matches(composer: String, prompt: String) -> Bool {
        let want = String(collapse(prompt).prefix(prefixLength))
        guard !want.isEmpty else { return false }
        return collapse(composer).hasPrefix(want)
    }
}
