/// Pure link health state machine fed by probe results and TCP connect results.

public enum LinkState: String, Codable, Sendable {
    /// No probe has completed yet.
    case unknown
    case up
    /// The captive-portal probe got an HTTP answer, but not Apple's "Success" page.
    case captive
    case down
}

public enum ProbeResult: Equatable, Sendable {
    case success(rtt: Double)
    case captive
    case failure
}

public struct LinkHealthConfig: Sendable {
    /// Consecutive failed (or captive) probes before an `up` link leaves `up`.
    public var failuresToLeaveUp = 2
    /// Consecutive successful probes before a non-up link becomes `up`.
    public var successesToBecomeUp = 3
    /// Distinct destinations whose relay connects failed, with no success in between (see
    /// `recordConnect`), before an `up` link is marked down.
    public var connectFailuresToDown = 3
    /// Distinct destinations that must connect, with no failure in between, to trust the plain
    /// probe again after connect failures took the link down.
    public var connectSuccessesToTrust = 3
    /// Weight of a new RTT sample in the EWMA.
    public var rttAlpha = 0.25

    public init() {}
}

public struct LinkHealth: Sendable {
    public let config: LinkHealthConfig
    public private(set) var state: LinkState = .unknown
    /// Smoothed RTT in seconds, from successful probes.
    public private(set) var rtt: Double?
    public private(set) var consecutiveSuccesses = 0
    public private(set) var consecutiveFailures = 0
    /// Destinations whose connects failed since the last successful connect.
    private var failedDestinations: Set<IPv4> = []
    /// Destinations that connected since the last failed connect, while `needsTrafficCheck`.
    private var workingDestinations: Set<IPv4> = []
    /// Real connections failed although the probe succeeded: some networks (train Wi-Fi) answer
    /// the captive-portal page themselves and block everything else. Until the link is up again,
    /// a probe only counts as a success if an ordinary connection gets through as well.
    public private(set) var needsTrafficCheck = false
    /// Number of distinct destinations that failed since the last successful connect.
    public var consecutiveConnectFailures: Int { failedDestinations.count }

    public init(config: LinkHealthConfig = LinkHealthConfig()) {
        self.config = config
    }

    public var isUp: Bool { state == .up }

    /// Applies a probe result. Returns the new state if it changed.
    ///
    /// Rules: the first result decides directly (so startup is not delayed); afterwards `up` is left
    /// after `failuresToLeaveUp` consecutive non-successes (becoming `captive` or `down` according to
    /// the latest result), and `up` is reached after `successesToBecomeUp` consecutive successes.
    /// While not up, the state follows the latest non-success result (captive vs down).
    @discardableResult
    public mutating func record(_ result: ProbeResult) -> LinkState? {
        let old = state
        switch result {
        case .success(let sample):
            consecutiveSuccesses += 1
            consecutiveFailures = 0
            rtt = rtt.map { $0 + config.rttAlpha * (sample - $0) } ?? sample
            if state == .unknown || (state != .up && consecutiveSuccesses >= config.successesToBecomeUp) {
                state = .up
                failedDestinations.removeAll()
                workingDestinations.removeAll()
                needsTrafficCheck = false
            }
        case .captive, .failure:
            consecutiveFailures += 1
            consecutiveSuccesses = 0
            let target: LinkState = result == .captive ? .captive : .down
            if state != .up || consecutiveFailures >= config.failuresToLeaveUp {
                state = target
            }
        }
        return state == old ? nil : state
    }

    /// Feeds the outcome of a relay connection attempt on this link.
    /// Failures to several distinct destinations while the probe still says `up` mark the link down
    /// early; the probe then needs `successesToBecomeUp` successes, each confirmed by a real
    /// connection (`needsTrafficCheck`), to bring it back. Repeated
    /// failures to one destination count once: a single dead host says nothing about the link.
    @discardableResult
    public mutating func recordConnect(success: Bool, destination: IPv4) -> LinkState? {
        if success {
            failedDestinations.removeAll()
            // The check uses fixed public addresses, which a network may block while the rest
            // works: enough real connections are proof too. One is not (a portal lets a few through).
            if needsTrafficCheck {
                workingDestinations.insert(destination)
                if workingDestinations.count >= config.connectSuccessesToTrust {
                    needsTrafficCheck = false
                    workingDestinations.removeAll()
                }
            }
            return nil
        }
        workingDestinations.removeAll()
        failedDestinations.insert(destination)
        if state == .up && failedDestinations.count >= config.connectFailuresToDown {
            state = .down
            needsTrafficCheck = true
            consecutiveSuccesses = 0
            failedDestinations.removeAll()
            return .down
        }
        return nil
    }
}
