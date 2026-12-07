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

/// Default for now: writes the composed prompt to `<outbox>/<timestamp>.md` and logs sizes only.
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

/// Launches Claude from the command line. Stub: the launch is not written yet.
struct ClaudeCLIDispatcher: ClaudeDispatcher {
    /// e.g. ["claude", "-p", "{prompt}"]; `{prompt}` and `{session}` are substituted.
    let commandTemplate: [String]

    init(commandTemplate: [String]) { self.commandTemplate = commandTemplate }

    struct NotImplemented: LocalizedError {
        var errorDescription: String? { "The Claude command-line dispatcher isn't implemented yet." }
    }

    func dispatch(_ request: DispatchRequest) async throws -> DispatchReceipt {
        // TODO(dispatch): launch a background Claude session from `commandTemplate` once the
        // launch research lands: substitute {prompt} (and {session} for .followUp), start the
        // process detached, and return its session id or pid as the receipt reference.
        throw NotImplemented()
    }
}

enum Dispatchers {
    static let defaultsKey = "dispatcher"
    static let store = DispatchStore(directory: DispatchPaths.folder)

    /// `defaults write dev.lightspeed.app dispatcher cli` selects the CLI stub; anything else logs.
    static func current() -> any ClaudeDispatcher {
        switch UserDefaults.standard.string(forKey: defaultsKey) {
        case "cli": ClaudeCLIDispatcher(commandTemplate: ["claude", "-p", "{prompt}"])
        default: LoggingDispatcher()
        }
    }

    /// Facts the Item lacks: Chrome's tab/window ids and profile, the owning app.
    @MainActor static func context(for item: Item) -> DispatchContext {
        var c = DispatchContext()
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
