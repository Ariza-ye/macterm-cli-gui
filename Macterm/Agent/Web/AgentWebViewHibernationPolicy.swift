import Foundation

/// Pure policy for background Agent transcript `WKWebView` hibernation.
/// Tracks each `(SurfaceHost, paneID)` independently so two windows viewing
/// the same pane never evict each other's visible web view.
struct AgentWebViewHibernationPolicy {
    /// Background duration after which a hidden transcript web view is released.
    static let defaultIdleTimeout: TimeInterval = 300
    /// Target ceiling for simultaneously live transcript web views across all hosts.
    static let defaultMaxLiveWebViews = 4
    /// Minimum time a transcript web view stays hidden before LRU eviction applies.
    static let defaultMinimumBackgroundAge: TimeInterval = 30

    let idleTimeout: TimeInterval
    let maxLiveWebViews: Int
    let minimumBackgroundAge: TimeInterval

    private var lastVisibleAt: [AgentTranscriptHostKey: Date] = [:]

    init(
        idleTimeout: TimeInterval = Self.defaultIdleTimeout,
        maxLiveWebViews: Int = Self.defaultMaxLiveWebViews,
        minimumBackgroundAge: TimeInterval = Self.defaultMinimumBackgroundAge
    ) {
        self.idleTimeout = idleTimeout
        self.maxLiveWebViews = maxLiveWebViews
        self.minimumBackgroundAge = minimumBackgroundAge
    }

    mutating func markVisible(_ keys: Set<AgentTranscriptHostKey>, at now: Date) {
        for key in keys {
            lastVisibleAt[key] = now
        }
    }

    mutating func prune(keeping existingKeys: Set<AgentTranscriptHostKey>) {
        lastVisibleAt = lastVisibleAt.filter { existingKeys.contains($0.key) }
    }

    func candidatesToHibernate(
        liveKeys: Set<AgentTranscriptHostKey>,
        visibleKeys: Set<AgentTranscriptHostKey>,
        at now: Date
    ) -> [AgentTranscriptHostKey] {
        let background = liveKeys
            .subtracting(visibleKeys)
            .sorted { lhs, rhs in
                let lhsDate = lastVisibleAt[lhs] ?? .distantPast
                let rhsDate = lastVisibleAt[rhs] ?? .distantPast
                if lhsDate != rhsDate { return lhsDate < rhsDate }
                if lhs.paneID != rhs.paneID { return lhs.paneID.uuidString < rhs.paneID.uuidString }
                return String(describing: lhs.host) < String(describing: rhs.host)
            }

        guard !background.isEmpty else { return [] }

        var chosen: [AgentTranscriptHostKey] = []
        var chosenSet: Set<AgentTranscriptHostKey> = []

        for key in background {
            let age = now.timeIntervalSince(lastVisibleAt[key] ?? .distantPast)
            if age >= idleTimeout {
                chosen.append(key)
                chosenSet.insert(key)
            }
        }

        var remainingLive = liveKeys.count - chosen.count
        if remainingLive > maxLiveWebViews {
            for key in background where !chosenSet.contains(key) {
                guard remainingLive > maxLiveWebViews else { break }
                let age = now.timeIntervalSince(lastVisibleAt[key] ?? .distantPast)
                guard age >= minimumBackgroundAge else { continue }
                chosen.append(key)
                chosenSet.insert(key)
                remainingLive -= 1
            }
        }

        return chosen
    }
}
