import XCTest

// Host matching and TLS server-name parsing in the network filter.
final class FilterPolicyTests: XCTestCase {
    func testFallbackKeepsDefaultsClosed() {
        XCTAssertEqual(FilterPolicy.fallback.site(for: "x.com")?.open, false)
        XCTAssertEqual(FilterPolicy.fallback.site(for: "www.youtube.com")?.name, "YouTube")
        XCTAssertNil(FilterPolicy.fallback.site(for: "example.com"))
        XCTAssertNil(FilterPolicy.fallback.site(for: "notx.com"))
    }

    // Quitting PlusOne while a site is open must not leave it open.
    func testOpenSitesCloseWhenTheAppStopsPushing() {
        var policy = FilterPolicy.fallback
        policy.sites[0].open = true
        let now = Date()
        XCTAssertEqual(policy.enforced(pushedAt: now.addingTimeInterval(-5), now: now).sites[0].open, true)
        XCTAssertEqual(policy.enforced(pushedAt: now.addingTimeInterval(-31), now: now).sites[0].open, false)
        XCTAssertEqual(policy.enforced(pushedAt: nil, now: now).sites[0].open, false)
    }

    func testTrailingDotHostsMatch() {
        XCTAssertNotNil(FilterPolicy.fallback.site(for: "x.com."))
    }

    // A ClientHello as Chrome sends it, built field by field.
    private func clientHello(serverName: String) -> Data {
        let name = Array(serverName.utf8)
        let sniBody: [UInt8] = [0x00, UInt8(name.count + 3), 0x00, 0x00, UInt8(name.count)] + name
        let sni: [UInt8] = [0x00, 0x00, 0x00, UInt8(sniBody.count)] + sniBody
        let other: [UInt8] = [0x00, 0x0b, 0x00, 0x02, 0x01, 0x00]  // ec_point_formats
        let extensions = other + sni
        var hello: [UInt8] = [0x03, 0x03] + [UInt8](repeating: 7, count: 32)
        hello += [0x00]                         // session id
        hello += [0x00, 0x02, 0x13, 0x01]       // one cipher suite
        hello += [0x01, 0x00]                   // null compression
        hello += [UInt8(extensions.count >> 8), UInt8(extensions.count & 0xff)] + extensions
        let handshake: [UInt8] = [0x01, 0x00, UInt8(hello.count >> 8), UInt8(hello.count & 0xff)] + hello
        let record: [UInt8] = [0x16, 0x03, 0x01, UInt8(handshake.count >> 8), UInt8(handshake.count & 0xff)] + handshake
        return Data(record)
    }

    func testServerNameIsReadFromClientHello() {
        XCTAssertEqual(TLSServerName.parse(clientHello(serverName: "www.youtube.com")), "www.youtube.com")
    }

    func testNonTLSDataHasNoServerName() {
        XCTAssertNil(TLSServerName.parse(Data("GET / HTTP/1.1\r\n".utf8)))
        XCTAssertNil(TLSServerName.parse(Data()))
        XCTAssertNil(TLSServerName.parse(clientHello(serverName: "x.com").prefix(20)))
    }

    func testTypedDomainsAreCleanedUp() {
        XCTAssertEqual(SiteRule.domains(from: "x.com, twitter.com"), ["x.com", "twitter.com"])
        XCTAssertEqual(SiteRule.domains(from: "https://www.YouTube.com/watch?v=1\nyoutu.be"), ["youtube.com", "youtu.be"])
        XCTAssertEqual(SiteRule.domains(from: "reddit.com:443 .reddit.com. reddit.com"), ["reddit.com"])
        XCTAssertEqual(SiteRule.domains(from: "com, reddit, a..b, exa mple, ,"), [])
    }
}
