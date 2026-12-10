import Foundation
@testable import Macterm
import Testing

struct AgentWebViewHibernationPolicyTests {
    @Test
    func dual_window_hosts_for_same_pane_hibernate_independently() {
        let paneID = UUID()
        let windowA = AgentTranscriptHostKey(host: .window(UUID()), paneID: paneID)
        let windowB = AgentTranscriptHostKey(host: .window(UUID()), paneID: paneID)
        var policy = AgentWebViewHibernationPolicy(idleTimeout: 120, maxLiveWebViews: 4, minimumBackgroundAge: 30)
        let start = Date(timeIntervalSince1970: 1000)

        policy.markVisible([windowA, windowB], at: start)

        // Window A stays visible while Window B moves to background past idleTimeout.
        let later = start.addingTimeInterval(125)
        policy.markVisible([windowA], at: later)
        let candidates = policy.candidatesToHibernate(
            liveKeys: [windowA, windowB],
            visibleKeys: [windowA],
            at: later
        )
        #expect(candidates == [windowB])
    }

    @Test
    func lru_eviction_respects_ceiling_and_minimum_background_age() {
        let keys = (0 ..< 5).map { _ in AgentTranscriptHostKey(host: .window(UUID()), paneID: UUID()) }
        var policy = AgentWebViewHibernationPolicy(idleTimeout: 600, maxLiveWebViews: 2, minimumBackgroundAge: 30)
        let start = Date(timeIntervalSince1970: 1000)

        // Mark visibility at staggered times: keys[0] oldest, keys[4] active.
        policy.markVisible([keys[0]], at: start)
        policy.markVisible([keys[1]], at: start.addingTimeInterval(10))
        policy.markVisible([keys[2]], at: start.addingTimeInterval(20))
        policy.markVisible([keys[3]], at: start.addingTimeInterval(45))
        policy.markVisible([keys[4]], at: start.addingTimeInterval(55))

        // At t = 55: keys[0] age 55, keys[1] age 45, keys[2] age 35, keys[3] age 10 (< 30).
        // Live = 5, max = 2 -> need to evict 3 oldest eligible keys.
        let candidates = policy.candidatesToHibernate(
            liveKeys: Set(keys),
            visibleKeys: [keys[4]],
            at: start.addingTimeInterval(55)
        )
        #expect(candidates == [keys[0], keys[1], keys[2]])
    }

    @Test
    func prune_drops_removed_hosts_and_never_evicts_visible_hosts() {
        let kept = AgentTranscriptHostKey(host: .window(UUID()), paneID: UUID())
        let removed = AgentTranscriptHostKey(host: .window(UUID()), paneID: UUID())
        var policy = AgentWebViewHibernationPolicy(idleTimeout: 10, maxLiveWebViews: 1, minimumBackgroundAge: 5)
        let start = Date(timeIntervalSince1970: 1000)

        policy.markVisible([kept, removed], at: start)
        policy.prune(keeping: [kept])

        // Even after idle timeout, visible host is never hibernated.
        let visibleResult = policy.candidatesToHibernate(
            liveKeys: [kept],
            visibleKeys: [kept],
            at: start.addingTimeInterval(100)
        )
        #expect(visibleResult.isEmpty)

        // Pruned host has no recorded timestamp (treated as distantPast if somehow still live).
        let prunedResult = policy.candidatesToHibernate(
            liveKeys: [kept, removed],
            visibleKeys: [kept],
            at: start.addingTimeInterval(1)
        )
        #expect(prunedResult == [removed])
    }
}
