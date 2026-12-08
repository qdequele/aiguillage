import Foundation

/// What the menu-bar icon has to say, worked out from a status snapshot. Kept here, away from
/// AppKit, so the mapping can be tested.
public struct MenuBarState: Equatable, Sendable {
    public enum Overall: Sendable {
        /// The daemon is not running.
        case stopped
        /// Every link the daemon has is up.
        case healthy
        /// Some links are up, some are not.
        case degraded
        /// Nothing gets through: no link is up, or the daemon died and left the DNS pointing at it.
        case down
    }

    public var overall: Overall
    /// Traffic can leave by the primary link: the main line of the switch.
    public var primaryLive: Bool
    /// Traffic can leave by the secondary link: the branch.
    public var secondaryLive: Bool

    public init(overall: Overall, primaryLive: Bool, secondaryLive: Bool) {
        self.overall = overall
        self.primaryLive = primaryLive
        self.secondaryLive = secondaryLive
    }

    /// `dnsStuck`: the daemon is gone but the system DNS still points at it, so nothing resolves.
    public init(snapshot: StatusSnapshot?, dnsStuck: Bool = false) {
        guard let s = snapshot else {
            self.init(overall: dnsStuck ? .down : .stopped, primaryLive: false, secondaryLive: false)
            return
        }
        func live(_ role: String) -> Bool { s.links.contains { $0.role == role && $0.state == "up" } }
        let ups = s.links.filter { $0.state == "up" }.count
        let overall: Overall = ups == 0 ? .down : ups == s.links.count ? .healthy : .degraded
        self.init(overall: overall, primaryLive: live("primary"), secondaryLive: live("secondary"))
    }

    /// One short phrase for VoiceOver and the tooltip.
    public var summary: String {
        switch overall {
        case .stopped: return "stopped"
        case .healthy: return primaryLive && secondaryLive ? "both links up" : "link up"
        case .degraded: return primaryLive ? "secondary link down" : "primary link down"
        case .down: return "no connection"
        }
    }
}
