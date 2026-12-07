import Foundation

/// One tab in a Chrome profile's latest snapshot, as far as tab groups go.
public struct TabGroupInfo: Sendable, Equatable {
    public var tabId: Int
    /// -1 for none; nil from helpers before 0.2.0.
    public var groupId: Int?
    public init(tabId: Int, groupId: Int?) {
        self.tabId = tabId
        self.groupId = groupId
    }
}

/// Decides when to move a dispatched Chrome tab into the tab group that Claude in Chrome
/// creates for the new session. Pure: the app feeds it snapshots and the clock.
///
/// At dispatch it records the groups already in the tab's profile. The first group that
/// appears after that is taken to be the session's, and the tab joins it once. Which session
/// made a group can't be seen from Chrome, so with two dispatches waiting in one profile the
/// oldest gets the first new group: a guess.
public struct AdoptionTracker: Sendable {
    public struct Watch: Sendable, Equatable {
        public var targetTabId: Int
        public var profileID: String
        public var knownGroups: Set<Int>
        public var startedAt: Date
        public var deadline: Date
    }

    public enum Ending: Sendable, Equatable {
        case adopted(groupId: Int, anchorTabId: Int)
        case targetClosed
        case profileGone
        case timedOut
        case replaced
    }

    public struct Event: Sendable, Equatable {
        public var targetTabId: Int
        public var profileID: String
        public var ending: Ending
        public var after: TimeInterval
    }

    public static let window: TimeInterval = 180

    public private(set) var watches: [Watch] = []

    public init() {}

    /// Starts watching for `target`. A watch already waiting for that tab is replaced.
    @discardableResult
    public mutating func watch(
        target: Int, profile: String, snapshot: [TabGroupInfo], now: Date, window: TimeInterval = AdoptionTracker.window
    ) -> [Event] {
        var events: [Event] = []
        if let i = watches.firstIndex(where: { $0.targetTabId == target }) {
            let old = watches.remove(at: i)
            events.append(Event(targetTabId: target, profileID: old.profileID, ending: .replaced, after: now.timeIntervalSince(old.startedAt)))
        }
        watches.append(Watch(
            targetTabId: target, profileID: profile, knownGroups: Self.groups(snapshot), startedAt: now,
            deadline: now.addingTimeInterval(window)))
        return events
    }

    /// Drops the watch for `target` (the dispatch failed).
    public mutating func cancel(target: Int) { watches.removeAll { $0.targetTabId == target } }

    /// Feeds every connected profile's latest tabs (a missing profile has disconnected).
    /// Returns what ended; an `.adopted` event is the cue to send `groupTabWith`.
    public mutating func observe(_ profiles: [String: [TabGroupInfo]], now: Date) -> [Event] {
        var events: [Event] = []
        var kept: [Watch] = []
        // Oldest first, so the first new group goes to the oldest pending dispatch.
        for var w in watches.sorted(by: { $0.startedAt < $1.startedAt }) {
            func end(_ e: Ending) { events.append(Event(targetTabId: w.targetTabId, profileID: w.profileID, ending: e, after: now.timeIntervalSince(w.startedAt))) }
            guard let tabs = profiles[w.profileID] else { end(.profileGone); continue }
            guard tabs.contains(where: { $0.tabId == w.targetTabId }) else { end(.targetClosed); continue }
            let claimed = Set(events.compactMap { e -> Int? in
                if case .adopted(let g, _) = e.ending, e.profileID == w.profileID { return g }
                return nil
            })
            let fresh = Self.groups(tabs).subtracting(w.knownGroups).subtracting(claimed).sorted()
            if let g = fresh.first(where: { g in tabs.contains { $0.groupId == g && $0.tabId != w.targetTabId } }),
                let anchor = tabs.first(where: { $0.groupId == g && $0.tabId != w.targetTabId })
            {
                end(.adopted(groupId: g, anchorTabId: anchor.tabId))
                continue
            }
            if now >= w.deadline { end(.timedOut); continue }
            // Groups claimed by an older watch in this pass stay off-limits later too.
            w.knownGroups.formUnion(claimed)
            kept.append(w)
        }
        watches = kept
        return events
    }

    public func secondsLeft(now: Date) -> [(targetTabId: Int, seconds: Int)] {
        watches.map { ($0.targetTabId, max(0, Int($0.deadline.timeIntervalSince(now).rounded(.up)))) }
    }

    static func groups(_ tabs: [TabGroupInfo]) -> Set<Int> {
        Set(tabs.compactMap { $0.groupId }.filter { $0 >= 0 })
    }
}
