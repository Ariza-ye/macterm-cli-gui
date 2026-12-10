import Foundation

/// Pure policy for view-level surface hibernation. Owns no timers or AppKit
/// objects: `AppState` feeds it visibility snapshots and live surface sets,
/// and hibernates the returned pane IDs. Value type with an injected clock,
/// in the `PollCadence` style, so every branch is unit-testable without AppKit.
struct SurfaceHibernationPolicy {
    /// Background duration after which an eligible pane is hibernated
    /// regardless of the live surface count.
    static let defaultIdleTimeout: TimeInterval = 600
    /// Target ceiling for simultaneously live surfaces. When exceeded, the
    /// least-recently-visible eligible background panes are hibernated.
    static let defaultMaxLiveSurfaces = 12
    /// Minimum time a pane must stay in the background before LRU eviction
    /// can hibernate it, preventing thrash during rapid tab switching.
    static let defaultMinimumBackgroundAge: TimeInterval = 30

    let idleTimeout: TimeInterval
    let maxLiveSurfaces: Int
    let minimumBackgroundAge: TimeInterval

    private var lastVisibleAt: [UUID: Date] = [:]

    init(
        idleTimeout: TimeInterval = Self.defaultIdleTimeout,
        maxLiveSurfaces: Int = Self.defaultMaxLiveSurfaces,
        minimumBackgroundAge: TimeInterval = Self.defaultMinimumBackgroundAge
    ) {
        self.idleTimeout = idleTimeout
        self.maxLiveSurfaces = maxLiveSurfaces
        self.minimumBackgroundAge = minimumBackgroundAge
    }

    /// Record the panes currently shown in any visible host.
    mutating func markVisible(_ paneIDs: Set<UUID>, at now: Date) {
        for id in paneIDs {
            lastVisibleAt[id] = now
        }
    }

    /// Drop timestamps for panes that no longer exist.
    mutating func prune(keeping existingPaneIDs: Set<UUID>) {
        lastVisibleAt = lastVisibleAt.filter { existingPaneIDs.contains($0.key) }
    }

    /// Return the pane IDs whose surfaces should be hibernated now, ordered
    /// from least-recently-visible to most-recently-visible.
    ///
    /// - Parameters:
    ///   - livePanes: All panes that currently hold a live `NSView`.
    ///   - visiblePanes: Panes currently shown in any visible window/panel.
    ///   - eligiblePanes: Subset of `livePanes` backed by a persistent session
    ///     and safe to detach without losing shell state.
    ///   - now: Current timestamp.
    func candidatesToHibernate(
        livePanes: Set<UUID>,
        visiblePanes: Set<UUID>,
        eligiblePanes: Set<UUID>,
        at now: Date
    ) -> [UUID] {
        let background = eligiblePanes
            .intersection(livePanes)
            .subtracting(visiblePanes)
            .sorted { lhs, rhs in
                let lhsDate = lastVisibleAt[lhs] ?? .distantPast
                let rhsDate = lastVisibleAt[rhs] ?? .distantPast
                if lhsDate != rhsDate { return lhsDate < rhsDate }
                return lhs.uuidString < rhs.uuidString
            }

        guard !background.isEmpty else { return [] }

        var chosen: [UUID] = []
        var chosenSet: Set<UUID> = []

        // Pass 1: hibernate any background pane that has been idle past `idleTimeout`.
        for id in background {
            let age = now.timeIntervalSince(lastVisibleAt[id] ?? .distantPast)
            if age >= idleTimeout {
                chosen.append(id)
                chosenSet.insert(id)
            }
        }

        // Pass 2: if live surface count still exceeds `maxLiveSurfaces`, evict
        // oldest background panes that have passed `minimumBackgroundAge`.
        var remainingLive = livePanes.count - chosen.count
        if remainingLive > maxLiveSurfaces {
            for id in background where !chosenSet.contains(id) {
                guard remainingLive > maxLiveSurfaces else { break }
                let age = now.timeIntervalSince(lastVisibleAt[id] ?? .distantPast)
                guard age >= minimumBackgroundAge else { continue }
                chosen.append(id)
                chosenSet.insert(id)
                remainingLive -= 1
            }
        }

        return chosen
    }
}
