import Foundation
import Testing

@testable import LightspeedAppLogic

@Suite struct AdoptionTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func tab(_ id: Int, _ g: Int? = -1) -> TabGroupInfo { TabGroupInfo(tabId: id, groupId: g) }

    @Test func newGroupAdoptsOnceWithAnAnchorFromIt() {
        var a = AdoptionTracker()
        a.watch(target: 10, profile: "p", snapshot: [tab(10), tab(11, 5)], now: t0)
        // Nothing new yet: the existing group 5 is ignored.
        #expect(a.observe(["p": [tab(10), tab(11, 5)]], now: t0 + 1).isEmpty)
        let e = a.observe(["p": [tab(10), tab(11, 5), tab(20, 9)]], now: t0 + 4)
        #expect(e == [.init(targetTabId: 10, profileID: "p", ending: .adopted(groupId: 9, anchorTabId: 20), after: 4)])
        #expect(a.watches.isEmpty)
        #expect(a.observe(["p": [tab(10), tab(21, 12)]], now: t0 + 5).isEmpty, "stops after one adoption")
    }

    @Test func otherProfilesAndUngroupedTabsDontCount() {
        var a = AdoptionTracker()
        a.watch(target: 10, profile: "p", snapshot: [tab(10)], now: t0)
        #expect(a.observe(["p": [tab(10), tab(12)], "q": [tab(30, 7)]], now: t0 + 1).isEmpty)
        // Old helpers send no groupId: nothing to adopt, no crash.
        #expect(a.observe(["p": [tab(10, nil), tab(12, nil)]], now: t0 + 2).isEmpty)
        #expect(a.watches.count == 1)
    }

    @Test func aGroupHoldingOnlyTheTargetIsNotAnAnchor() {
        var a = AdoptionTracker()
        a.watch(target: 10, profile: "p", snapshot: [tab(10)], now: t0)
        #expect(a.observe(["p": [tab(10, 3)]], now: t0 + 1).isEmpty)
    }

    @Test func endsQuietlyOnCloseDisconnectOrTimeout() {
        var a = AdoptionTracker()
        a.watch(target: 1, profile: "p", snapshot: [tab(1)], now: t0)
        a.watch(target: 2, profile: "q", snapshot: [tab(2)], now: t0)
        a.watch(target: 3, profile: "p", snapshot: [tab(3)], now: t0, window: 10)
        let e = a.observe(["p": [tab(3)]], now: t0 + 11)
        #expect(Set(e.map(\.targetTabId)) == [1, 2, 3])
        #expect(e.first { $0.targetTabId == 1 }?.ending == .targetClosed)
        #expect(e.first { $0.targetTabId == 2 }?.ending == .profileGone)
        #expect(e.first { $0.targetTabId == 3 }?.ending == .timedOut)
        #expect(a.watches.isEmpty)
    }

    @Test func aNewerDispatchForTheSameTabReplacesTheOlder() {
        var a = AdoptionTracker()
        a.watch(target: 10, profile: "p", snapshot: [tab(10)], now: t0)
        let e = a.watch(target: 10, profile: "p", snapshot: [tab(10), tab(11, 4)], now: t0 + 2)
        #expect(e.map(\.ending) == [.replaced])
        #expect(a.watches.count == 1 && a.watches[0].knownGroups == [4])
    }

    @Test func twoWaitingInOneProfileTheOldestGetsTheFirstGroup() {
        var a = AdoptionTracker()
        a.watch(target: 10, profile: "p", snapshot: [tab(10), tab(11)], now: t0)
        a.watch(target: 11, profile: "p", snapshot: [tab(10), tab(11)], now: t0 + 1)
        let e = a.observe(["p": [tab(10), tab(11), tab(20, 9)]], now: t0 + 3)
        #expect(e == [.init(targetTabId: 10, profileID: "p", ending: .adopted(groupId: 9, anchorTabId: 20), after: 3)])
        // Group 9 is spent; the next new group goes to the second watcher.
        #expect(a.observe(["p": [tab(10, 9), tab(11), tab(20, 9)]], now: t0 + 4).isEmpty)
        let e2 = a.observe(["p": [tab(10, 9), tab(11), tab(20, 9), tab(30, 15)]], now: t0 + 6)
        #expect(e2.map(\.ending) == [.adopted(groupId: 15, anchorTabId: 30)] && e2.first?.targetTabId == 11)
    }

    @Test func secondsLeftCountsDown() {
        var a = AdoptionTracker()
        a.watch(target: 10, profile: "p", snapshot: [], now: t0)
        #expect(a.secondsLeft(now: t0 + 30).map(\.seconds) == [150])
    }
}
