import Foundation
@testable import Macterm
import Testing

struct SurfaceHibernationPolicyTests {
    private func date(_ t: TimeInterval) -> Date {
        Date(timeIntervalSince1970: t)
    }

    // MARK: - SurfaceHibernationPolicy

    @Test
    func visible_panes_are_never_hibernated() {
        var policy = SurfaceHibernationPolicy(idleTimeout: 60, maxLiveSurfaces: 1, minimumBackgroundAge: 0)
        let a = UUID()
        let b = UUID()
        policy.markVisible([a, b], at: date(0))

        let chosen = policy.candidatesToHibernate(
            livePanes: [a, b],
            visiblePanes: [a, b],
            eligiblePanes: [a, b],
            at: date(1000)
        )
        #expect(chosen.isEmpty)
    }

    @Test
    func background_pane_hibernates_after_idle_timeout() {
        var policy = SurfaceHibernationPolicy(idleTimeout: 600, maxLiveSurfaces: 12, minimumBackgroundAge: 30)
        let visible = UUID()
        let bg = UUID()
        policy.markVisible([bg], at: date(100))
        policy.markVisible([visible], at: date(500))

        let before = policy.candidatesToHibernate(
            livePanes: [visible, bg],
            visiblePanes: [visible],
            eligiblePanes: [visible, bg],
            at: date(699)
        )
        #expect(before.isEmpty)

        let after = policy.candidatesToHibernate(
            livePanes: [visible, bg],
            visiblePanes: [visible],
            eligiblePanes: [visible, bg],
            at: date(700)
        )
        #expect(after == [bg])
    }

    @Test
    func lru_evicts_oldest_background_panes_when_over_budget() {
        var policy = SurfaceHibernationPolicy(idleTimeout: 600, maxLiveSurfaces: 2, minimumBackgroundAge: 30)
        let oldest = UUID()
        let middle = UUID()
        let recent = UUID()
        let visible = UUID()

        policy.markVisible([oldest], at: date(100))
        policy.markVisible([middle], at: date(150))
        policy.markVisible([recent], at: date(290))
        policy.markVisible([visible], at: date(300))

        // At t=300: 4 live surfaces, budget is 2 -> want to evict 2.
        // `oldest` (age 200) and `middle` (age 150) qualify; `recent` (age 10) is
        // protected by `minimumBackgroundAge` (30s).
        let chosen = policy.candidatesToHibernate(
            livePanes: [oldest, middle, recent, visible],
            visiblePanes: [visible],
            eligiblePanes: [oldest, middle, recent, visible],
            at: date(300)
        )
        #expect(chosen == [oldest, middle])
    }

    @Test
    func ineligible_panes_are_skipped_but_count_toward_live_budget() {
        var policy = SurfaceHibernationPolicy(idleTimeout: 600, maxLiveSurfaces: 2, minimumBackgroundAge: 30)
        let ineligible = UUID()
        let eligible = UUID()
        let visible = UUID()

        policy.markVisible([ineligible], at: date(0))
        policy.markVisible([eligible], at: date(100))
        policy.markVisible([visible], at: date(300))

        // 3 live surfaces > budget 2, so `eligible` is evicted even though `ineligible` is older.
        let chosen = policy.candidatesToHibernate(
            livePanes: [ineligible, eligible, visible],
            visiblePanes: [visible],
            eligiblePanes: [eligible, visible],
            at: date(300)
        )
        #expect(chosen == [eligible])
    }

    @Test
    func prune_drops_removed_pane_timestamps() {
        var policy = SurfaceHibernationPolicy(idleTimeout: 600, maxLiveSurfaces: 12, minimumBackgroundAge: 30)
        let kept = UUID()
        let dropped = UUID()
        policy.markVisible([kept, dropped], at: date(500))
        policy.prune(keeping: [kept])

        // `kept` still has timestamp 500 (age 100 < 600).
        // `dropped` lost its timestamp and falls back to distantPast if re-evaluated.
        let chosen = policy.candidatesToHibernate(
            livePanes: [kept, dropped],
            visiblePanes: [],
            eligiblePanes: [kept, dropped],
            at: date(600)
        )
        #expect(chosen == [dropped])
    }

    // MARK: - SurfaceRegistry hibernation lifecycle

    @MainActor
    @Test
    func registry_refuses_unbacked_surface_and_preserves_hasBuiltView_across_hibernation() {
        let pane = Pane(
            projectPath: "/tmp",
            projectID: UUID(),
            start: PaneStartCommand(text: "echo once", mode: .typed)
        )
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }

        let surface = SurfaceRegistry.shared.surface(for: pane, in: .incubator)
        _ = surface.ensureNSView()
        #expect(SurfaceRegistry.shared.isHibernated(pane) == false)

        // Under unit-test host, the view has no persistent session channel,
        // so normal hibernation must refuse to tear it down.
        #expect(SurfaceRegistry.shared.hibernate(pane) == false)
        #expect(SurfaceRegistry.shared.isHibernated(pane) == false)

        // Forced hibernation tears down the view and marks the pane hibernated.
        #expect(SurfaceRegistry.shared.hibernate(pane, force: true) == true)
        #expect(SurfaceRegistry.shared.isHibernated(pane) == true)
        #expect(SurfaceRegistry.shared.view(of: pane) == nil)

        // Waking creates a fresh, non-destroyed surface and preserves `hasBuiltView`
        // so `makeView` will not replay `Pane.start`.
        let wokenSurface = SurfaceRegistry.shared.surface(for: pane, in: .incubator)
        #expect(wokenSurface.isDestroyed == false)
        let wokenView = wokenSurface.ensureNSView()
        #expect(wokenView.start == nil)
        #expect(SurfaceRegistry.shared.isHibernated(pane) == false)
    }

    // MARK: - AppState local session event forwarding

    @MainActor
    @Test
    func hibernated_local_pane_receives_attention_from_local_server_event() {
        let store = WorkspaceStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-hibernation-test-\(UUID().uuidString).json"))
        let appState = AppState(workspaceStore: store)
        let projectID = UUID()
        let tab = TerminalTab(projectPath: "/tmp", projectID: projectID)
        guard let pane = tab.splitRoot.allPanes().first else {
            Issue.record("expected initial pane in tab")
            return
        }
        appState.workspaces[projectID] = Workspace(id: projectID, tabs: [tab], activeTabID: tab.id)

        // Pane has no live view (equivalent to hibernated).
        #expect(SurfaceRegistry.shared.view(of: pane) == nil)
        #expect(pane.attention == MactermProtocol.Attention(unseen: false, failed: false, bell: false))

        let flags = MactermProtocol.Attention(unseen: true, failed: false, bell: true)
        appState.handleLocalSessionEvent(.attention(pane.sessionName, flags))
        #expect(pane.attention == flags)
    }
}
