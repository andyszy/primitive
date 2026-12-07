import ChromeSource
import Foundation
import LightspeedAppLogic

/// Starts adoption watches at dispatch time (see `AdoptionTracker`).
protocol AdoptionStarting: Sendable {
    /// Records the groups in the tab's profile now, before Claude makes its own.
    @MainActor func watch(profileID: String, tabId: Int) async
    /// The dispatch didn't go out: stop watching for this tab.
    @MainActor func cancel(tabId: Int)
}

/// Moves a dispatched Chrome tab into the tab group Claude in Chrome creates for the new
/// session, so Claude can work on the user's real tab. Polls the extension's snapshots while
/// anything is waiting; sends one `groupTabWith` per watch. Logs ids and timings only.
@MainActor
final class AdoptionWatcher: AdoptionStarting {
    typealias Membership = @Sendable () async -> [String: [TabGroupInfo]]
    /// Moves `tabId` into `anchorTabId`'s group in `profileID`; returns the group id.
    typealias Group = @Sendable (_ profileID: String, _ tabId: Int, _ anchorTabId: Int) async throws -> Int?

    static let shared = AdoptionWatcher(
        membership: {
            guard let chrome = Composition.chromeSource else { return [:] }
            return await chrome.tabGroups().mapValues { $0.map { TabGroupInfo(tabId: $0.tabId, groupId: $0.groupId) } }
        },
        group: { pid, tab, anchor in
            guard let chrome = Composition.chromeSource else { throw DispatchError("Chrome source not running") }
            let r = try await chrome.send(.groupTabWith(tabId: tab, anchorTabId: anchor), toProfile: pid)
            guard r.ok else { throw DispatchError(r.error ?? "unknown error") }
            return r.groupId
        })

    private var tracker = AdoptionTracker()
    private let membership: Membership
    private let group: Group
    private let window: TimeInterval
    private let pollInterval: Duration
    private var polling: Task<Void, Never>?
    private(set) var outcomes: [String] = []
    /// Called with each outcome line (the self-test waits on it).
    var onOutcome: ((String) -> Void)?

    init(membership: @escaping Membership, group: @escaping Group,
         window: TimeInterval = AdoptionTracker.window, pollInterval: Duration = .milliseconds(500)) {
        self.membership = membership
        self.group = group
        self.window = window
        self.pollInterval = pollInterval
    }

    var pendingCount: Int { tracker.watches.count }

    func watch(profileID: String, tabId: Int) async {
        let snapshot = await membership()[profileID] ?? []
        for e in tracker.watch(target: tabId, profile: profileID, snapshot: snapshot, now: Date(), window: window) {
            record(e, extra: nil)
        }
        Log.notice("adoption: watching tab \(tabId) (groups already in its profile: \(Set(snapshot.compactMap(\.groupId).filter { $0 >= 0 }).count))")
        startPolling()
    }

    func cancel(tabId: Int) {
        tracker.cancel(target: tabId)
        Log.notice("adoption: tab \(tabId): dispatch failed, stopped")
    }

    private func startPolling() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while let self, !Task.isCancelled, self.pendingCount > 0 {
                try? await Task.sleep(for: self.pollInterval)
                await self.tick()
            }
            self?.polling = nil
        }
    }

    private func tick() async {
        let profiles = await membership()
        for e in tracker.observe(profiles, now: Date()) {
            guard case .adopted(let g, let anchor) = e.ending else {
                record(e, extra: nil)
                continue
            }
            do {
                let joined = try await group(e.profileID, e.targetTabId, anchor)
                record(e, extra: "joined group \(joined.map(String.init) ?? "\(g)")")
            } catch {
                record(e, extra: "groupTabWith failed: \(error.localizedDescription)")
            }
        }
    }

    private func record(_ e: AdoptionTracker.Event, extra: String?) {
        let what: String =
            switch e.ending {
            case .adopted(let g, let anchor): "new group \(g) (anchor tab \(anchor)), \(extra ?? "")"
            case .targetClosed: "tab closed, stopped"
            case .profileGone: "profile disconnected, stopped"
            case .timedOut: "no new group in \(Int(window)) s, stopped"
            case .replaced: "replaced by a newer dispatch"
            }
        let line = "tab \(e.targetTabId): \(what) after \(String(format: "%.1f", e.after)) s"
        Log.notice("adoption: " + line)
        outcomes.append(line)
        if outcomes.count > 5 { outcomes.removeFirst(outcomes.count - 5) }
        onOutcome?(line)
    }

    /// For `lightspeed-ctl dispatch status`.
    func statusText() -> String {
        let left = tracker.secondsLeft(now: Date())
        var lines = ["pending adoption watchers=\(left.count)"]
        lines += left.map { "  tab \($0.targetTabId): \($0.seconds) s left" }
        lines.append("last outcomes=\(outcomes.count)")
        lines += outcomes.map { "  " + $0 }
        return lines.joined(separator: "\n")
    }
}
