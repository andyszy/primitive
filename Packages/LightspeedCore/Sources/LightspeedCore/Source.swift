import Foundation

/// The things you can do with an item. A source lists the ones it supports per item.
public enum ActionKind: String, Sendable, Codable, CaseIterable {
    /// Switch to it where it lives now (focus the window, select the tab, open the session).
    case activate
    /// Open it in a window of its own, without the app's navigation around it.
    case openStandalone
    /// Show it inside its app's own navigation (Claude's sidebar, Chrome's tab strip).
    case revealInNativeNav
    /// Close it, in whatever way fits its app: close the tab or window, quit the app,
    /// archive the session. Rows with nothing like that don't list it.
    case close
}

public enum SourceError: Error, Sendable, Equatable {
    case unsupported(ActionKind)
    case itemNotFound(ItemID)
    case permissionDenied(String)
    case failed(String)
}

/// A provider of items ("deep search" into one app, or a system list).
///
/// Contract:
/// - `snapshots` yields the source's complete current item list each time it changes.
///   The latest value replaces the previous one; consumers never diff.
/// - `start()` begins watching and yields a first snapshot promptly. `stop()` ends it.
/// - Sources do their own I/O off the main actor and must never block a caller.
/// - A source only receives items it published itself in `perform`.
public protocol Source: Sendable {
    var id: SourceID { get }
    var displayName: String { get }
    var snapshots: AsyncStream<[Item]> { get }
    func start() async
    func stop() async
    func supportedActions(for item: Item) -> [ActionKind]
    func perform(_ action: ActionKind, on item: Item) async throws
}

extension Source {
    public func supportedActions(for item: Item) -> [ActionKind] { [.activate] }
}

/// A source that can't be told when its app changes (AppleScript-only apps such as Safari or
/// Terminal) and re-reads when the launcher is shown instead. The registry calls
/// `refreshOnShow()` from a task it doesn't wait on, after the panel's first frame. Calls made
/// while a read is running must return at once; a read must never launch the app.
public protocol ShowRefreshable: Source {
    func refreshOnShow() async
}
