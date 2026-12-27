import AiguillageCore
import Darwin
import Foundation

enum LinkRole: String, Codable {
    case primary, secondary
}

/// One managed link: discovery info, health, counters. Lives on the engine queue.
final class Link {
    let role: LinkRole
    var info: LinkInfo
    var health = LinkHealth()
    var bytesUp: UInt64 = 0
    var bytesDown: UInt64 = 0
    var activeTCP = 0
    var activeUDP = 0
    /// Last few failed connects ("when what"), logged when the link goes down.
    var recentConnectErrors: [String] = []
    /// The router of this network has been seen resolved to a hardware address. A phone's link
    /// never resolves its router that way and works regardless, so it must never be "repaired".
    /// Kept per link object, so it never carries over from one network to the next.
    var routerSeenResolved = false
    /// macOS treats this network as metered, as it does a phone's Personal Hotspot.
    var isExpensive = false
    /// Bumped when this object is retired, so its probe loop stops.
    var retired = false

    init(role: LinkRole, info: LinkInfo) {
        self.role = role
        self.info = info
    }

    var name: String { info.name }
    var state: LinkState { health.state }
    /// Kernel interface index, looked up live (0 once the interface disappears). Egress binds to it.
    var ifIndex: UInt32 { if_nametoindex(info.name) }
    /// Usable for egress: present in the kernel and healthy.
    var isUp: Bool { health.isUp && ifIndex != 0 }
    var isPresent: Bool { ifIndex != 0 }
}

/// Discovers the two links, probes them, and answers "which link(s) should this flow use".
/// All methods must be called on `queue`.
final class LinkManager {
    let queue: DispatchQueue
    let registry: InterfaceRegistry
    let prober: Prober
    let primaryOverride: String?
    let secondaryOverride: String?

    private(set) var primary: Link?
    private(set) var secondary: Link?

    /// Called when a link's flows must move: it disappeared, changed network, or left `up` while
    /// another link is up.
    var onLinkLost: ((String) -> Void)?
    /// Called after every discovery pass with the current links' info (for scoped-route syncing).
    var onLinksUpdated: (([LinkInfo]) -> Void)?
    /// Reinstalls the scoped routes of one link (called off the engine queue).
    var repairRoutes: ((String) -> Void)?

    init(queue: DispatchQueue, registry: InterfaceRegistry, primary: String?, secondary: String?) {
        self.queue = queue
        self.registry = registry
        self.prober = Prober(queue: queue)
        primaryOverride = primary
        secondaryOverride = secondary
    }

    var links: [Link] { [primary, secondary].compactMap { $0 } }

    func link(named name: String) -> Link? {
        links.first { $0.name == name }
    }

    func start() {
        refresh()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        discoveryTimer = timer
        registry.onChange = { [weak self] in
            self?.queue.async { self?.refresh() }
        }
    }

    private var discoveryTimer: DispatchSourceTimer?

    /// Picks primary/secondary among discovered interfaces.
    static func assignRoles(_ found: [LinkInfo], primary: String?, secondary: String?) -> (LinkInfo?, LinkInfo?) {
        let p: LinkInfo?
        if let primary {
            p = found.first { $0.name == primary }
        } else {
            p = found.first { $0.isWiFi } ?? found.first { $0.name != secondary }
        }
        let s: LinkInfo?
        if let secondary {
            s = found.first { $0.name == secondary && $0.name != p?.name }
        } else {
            s = found.first { $0.name != p?.name && !$0.isWiFi } ?? found.first { $0.name != p?.name }
        }
        return (p, s)
    }

    func refresh() {
        let found = LinkDiscovery.discover()
        let (p, s) = LinkManager.assignRoles(found, primary: primaryOverride, secondary: secondaryOverride)
        primary = update(primary, with: p, role: .primary)
        secondary = update(secondary, with: s, role: .secondary)
        onLinksUpdated?(links.map(\.info))
    }

    private func update(_ current: Link?, with info: LinkInfo?, role: LinkRole) -> Link? {
        if let current, let info, current.info.sameNetwork(as: info) {
            if current.info.resolvers != info.resolvers {
                Log.info("\(role.rawValue) \(info.name): resolvers now \(info.resolvers.map(\.description).joined(separator: ", "))")
            }
            current.info = info
            return current
        }
        if let current {
            current.retired = true
            if let info {
                Log.info("\(role.rawValue) \(current.name): network changed (\(current.info.address) -> \(info.address) on \(info.name))")
            } else {
                Log.info("\(role.rawValue) \(current.name): gone")
            }
            onLinkLost?(current.name)
        }
        guard let info else { return nil }
        let link = Link(role: role, info: info)
        Log.info("\(role.rawValue) link: \(info.name) (\(info.displayName)) \(info.address) via \(info.router), dns \(info.resolvers.map(\.description).joined(separator: ", ")) [\(info.resolverSource)]")
        if link.ifIndex == 0 {
            Log.warn("\(info.name): if_nametoindex is 0; link unusable until the interface appears")
        }
        scheduleProbe(link, after: 0)
        noteNetworkTraits(link)
        return link
    }

    private func scheduleProbe(_ link: Link, after delay: Double) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !link.retired else { return }
            let idx = link.ifIndex
            guard idx != 0 else {
                self.apply(.failure, detail: "interface absent", to: link)
                self.scheduleProbe(link, after: 1)
                return
            }
            self.prober.probe(link: link.info, ifIndex: idx, checkTraffic: link.health.needsTrafficCheck) { result, detail in
                guard !link.retired else { return }
                self.apply(result, detail: detail, to: link)
                let interval = Scheduling.probeInterval(state: link.state, isSecondary: link.role == .secondary,
                                                        primaryIsUp: self.primary?.isUp ?? false)
                self.scheduleProbe(link, after: interval)
            }
        }
    }

    private func apply(_ result: ProbeResult, detail: String, to link: Link) {
        let old = link.state
        if case .success(let rtt) = result {
            Log.debug("probe \(link.name): ok \(formatRTT(rtt))")
        } else {
            Log.debug("probe \(link.name): \(result) (\(detail))")
        }
        if let new = link.health.record(result) {
            transitioned(link, from: old, to: new, reason: detail)
        }
        if case .success = result {} else { repairIfRouterLost(link) }
    }

    /// When the next repair check may run for each link, and the current wait between two
    /// (engine queue only). The wait doubles while repairs do not bring the link back.
    private var nextRepairCheck: [String: Date] = [:]
    private var repairWait: [String: Double] = [:]

    private static func routerResolved(_ router: String) -> Bool {
        let arp = (try? run("/usr/sbin/arp", ["-n", router], allowFailure: true)) ?? ""
        return arp.contains(" at ") && !arp.contains("incomplete")
    }

    /// Notes, a few seconds after a link appears, whether its router resolves like an Ethernet one
    /// and whether the network is metered.
    private func noteNetworkTraits(_ link: Link) {
        let (name, router) = (link.name, link.info.router.description)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in
            let resolved = LinkManager.routerResolved(router)
            let expensive = LinkDiscovery.isExpensive(name)
            self?.queue.async {
                guard !link.retired else { return }
                link.routerSeenResolved = resolved
                link.isExpensive = expensive
            }
        }
    }

    /// A change in the Mac's network interfaces (a dock or a phone plugged in or out) makes the
    /// kernel drop the link's neighbour entries. Our scoped routes then keep pointing at the old
    /// router entry: nothing bound to the link can open a connection and the router is not
    /// resolved again until those routes are reinstalled. Detect that state and reinstall them.
    private func repairIfRouterLost(_ link: Link) {
        guard link.ifIndex != 0, link.routerSeenResolved, let repair = repairRoutes else { return }
        let now = Date()
        if let next = nextRepairCheck[link.name], now < next { return }
        let wait = repairWait[link.name] ?? 2
        nextRepairCheck[link.name] = now.addingTimeInterval(wait)
        let (name, router) = (link.name, link.info.router.description)
        DispatchQueue.global().async { [weak self] in
            guard !LinkManager.routerResolved(router) else { return }
            Log.info("link \(name): router \(router) is no longer resolved, reinstalling routes")
            repair(name)
            self?.queue.async { self?.repairWait[name] = min(wait * 2, 60) }
        }
    }

    /// Feeds a relay connect outcome into the link's health.
    func recordConnect(on name: String, success: Bool, destination: IPv4, detail: String? = nil) {
        guard let link = link(named: name) else { return }
        if !success, let detail {
            link.recentConnectErrors.append(detail)
            if link.recentConnectErrors.count > 6 { link.recentConnectErrors.removeFirst() }
        }
        let old = link.state
        if let new = link.health.recordConnect(success: success, destination: destination) {
            transitioned(link, from: old, to: new, reason: "repeated connect failures")
        }
        // "Network is unreachable" on a link that has a router is the signature of the lost entry.
        if !success, detail?.contains("errno 51") == true { repairIfRouterLost(link) }
    }

    private func transitioned(_ link: Link, from old: LinkState, to new: LinkState, reason: String) {
        Log.info("link \(link.name) (\(link.role.rawValue)): \(old.rawValue) -> \(new.rawValue)" +
                 (new == .up ? " rtt \(formatRTT(link.health.rtt))" : " (\(reason))"))
        if new == .up { repairWait[link.name] = nil; nextRepairCheck[link.name] = nil }
        guard old == .up && new != .up else { return }
        logDiagnostics(link)
        // Moving flows off this link only helps when another link can take them. With nowhere to
        // go, a reset would just cut connections that may well still be working.
        if links.contains(where: { $0 !== link && $0.isUp }) {
            onLinkLost?(link.name)
        } else {
            Log.info("link \(link.name): no other link is up, keeping its connections")
        }
    }

    /// Evidence for a link that just left `up`: the failures that led there, how many descriptors
    /// this process holds, and what the kernel says about the route and the router right now.
    private func logDiagnostics(_ link: Link) {
        for e in link.recentConnectErrors { Log.info("diag \(link.name): connect failed: \(e)") }
        link.recentConnectErrors.removeAll()
        var lim = rlimit()
        getrlimit(RLIMIT_NOFILE, &lim)
        let open = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
        Log.info("diag \(link.name): \(open) descriptors open (limit \(lim.rlim_cur))")
        let (name, router) = (link.name, link.info.router.description)
        DispatchQueue.global().async {
            // Whole IPv4 table first: it shows whether the link's own subnet route is still there.
            let table = (try? run("/usr/sbin/netstat", ["-rn", "-f", "inet"], allowFailure: true)) ?? "?"
            for line in table.split(separator: "\n") where line.contains(name) || line.hasPrefix("default") {
                Log.info("diag \(name): table: \(line.split(separator: " ").joined(separator: " "))")
            }
            let addr = (try? run("/sbin/ifconfig", [name], allowFailure: true)) ?? "?"
            for line in addr.split(separator: "\n") where line.contains("inet ") || line.contains("status") {
                Log.info("diag \(name): ifconfig: \(line.trimmingCharacters(in: .whitespaces))")
            }
            let route = (try? run("/sbin/route", ["-n", "get", "-ifscope", name, "1.1.1.1"], allowFailure: true)) ?? "?"
            let arp = (try? run("/usr/sbin/arp", ["-n", router], allowFailure: true)) ?? "?"
            let ping = (try? run("/sbin/ping", ["-c", "2", "-t", "2", "-b", name, router], allowFailure: true)) ?? "?"
            let flat = { (s: String) in s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "; ") }
            Log.info("diag \(name): route: \(flat(route))")
            Log.info("diag \(name): arp: \(flat(arp))")
            Log.info("diag \(name): ping router: \(flat(ping).suffix(160))")
        }
    }

    /// Links to try for a new flow, best first. Absent interfaces are skipped.
    func orderedLinks() -> [Link] {
        let usable = links.filter { $0.isPresent }
        let ids = Scheduling.order(usable.map { (id: $0.name, state: $0.state) })
        return ids.compactMap { link(named: $0) }
    }

    /// Links and mode for a new flow, given the matching rule's policy (nil = no rule).
    func plan(policy: LinkPolicy?, mode: RelayMode) -> (plan: LinkPlan<String>, links: [Link]) {
        func entry(_ l: Link?) -> LinkCandidate<String>? {
            guard let l, l.isPresent else { return nil }
            return LinkCandidate(id: l.name, state: l.state, rtt: l.health.rtt,
                                 recentFailures: l.health.consecutiveFailures + l.health.consecutiveConnectFailures)
        }
        let p = Scheduling.plan(policy: policy, globalMode: mode, primary: entry(primary), secondary: entry(secondary))
        return (p, p.links.compactMap { link(named: $0) })
    }

    /// Delay before racing the second link, given the first one chosen.
    func stagger(first: Link) -> Double {
        Scheduling.stagger(firstLinkState: first.state, firstLinkRTT: first.health.rtt)
    }
}
