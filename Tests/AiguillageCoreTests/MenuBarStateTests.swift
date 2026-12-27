import Testing
@testable import AiguillageCore

@Suite struct MenuBarStateTests {
    private func snapshot(_ links: [(role: String, state: String)]) -> StatusSnapshot {
        StatusSnapshot(pid: 1, utun: "utun9", mode: "race", dnsMode: "race", uptimeSeconds: 0,
                       links: links.map {
                           .init(role: $0.role, name: $0.role, displayName: $0.role, address: "", router: "",
                                 resolvers: [], state: $0.state, rttMs: nil, bytesUp: 0, bytesDown: 0,
                                 activeTCP: 0, activeUDP: 0)
                       },
                       tcpFlows: 0, udpFlows: 0, natEntries: 0, dnsQueries: 0, learnedRuleAddresses: 0,
                       rules: [], flows: [])
    }

    @Test func secondLinkHintOnlyWhenWiFiIsAlone() {
        var s = snapshot([("primary", "up")])
        #expect(s.secondLinkHint == nil) // not Wi-Fi, or an older daemon
        s.links[0].viaHotspot = false
        #expect(s.secondLinkHint == "For two links: plug in the iPhone by USB")
        s.links[0].viaHotspot = true
        #expect(s.secondLinkHint?.contains("join the other Wi-Fi") == true)
        s.idleLinks = [.init(name: "en7", displayName: "iPhone USB")] // has its own line
        #expect(s.secondLinkHint == nil)
        var two = snapshot([("primary", "up"), ("secondary", "up")])
        two.links[0].viaHotspot = false
        #expect(two.secondLinkHint == nil)
    }

    @Test func noDaemonIsStopped() {
        #expect(MenuBarState(snapshot: nil) == MenuBarState(overall: .stopped, primaryLive: false, secondaryLive: false))
    }

    @Test func stuckDNSIsDownEvenThoughTheDaemonIsGone() {
        #expect(MenuBarState(snapshot: nil, dnsStuck: true).overall == .down)
    }

    @Test func bothLinksUpIsHealthy() {
        let s = MenuBarState(snapshot: snapshot([("primary", "up"), ("secondary", "up")]))
        #expect(s == MenuBarState(overall: .healthy, primaryLive: true, secondaryLive: true))
        #expect(s.summary == "both links up")
    }

    @Test func aSingleLinkThatIsUpIsHealthyWithOneArm() {
        let s = MenuBarState(snapshot: snapshot([("primary", "up")]))
        #expect(s == MenuBarState(overall: .healthy, primaryLive: true, secondaryLive: false))
        #expect(s.summary == "link up")
    }

    @Test func eachArmFollowsItsOwnLink() {
        let wifiDown = MenuBarState(snapshot: snapshot([("primary", "down"), ("secondary", "up")]))
        #expect(wifiDown == MenuBarState(overall: .degraded, primaryLive: false, secondaryLive: true))
        #expect(wifiDown.summary == "primary link down")
        let phoneDown = MenuBarState(snapshot: snapshot([("primary", "up"), ("secondary", "down")]))
        #expect(phoneDown == MenuBarState(overall: .degraded, primaryLive: true, secondaryLive: false))
        #expect(phoneDown.summary == "secondary link down")
    }

    @Test func aCaptiveLinkDoesNotCarryTraffic() {
        let s = MenuBarState(snapshot: snapshot([("primary", "captive"), ("secondary", "up")]))
        #expect(s == MenuBarState(overall: .degraded, primaryLive: false, secondaryLive: true))
    }

    @Test func noLinkUpIsDown() {
        #expect(MenuBarState(snapshot: snapshot([("primary", "down"), ("secondary", "captive")])).overall == .down)
        #expect(MenuBarState(snapshot: snapshot([])).overall == .down)
    }
}
