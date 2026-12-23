import EddyKit
import XCTest

final class PairingLinkTests: XCTestCase {
    func testHTTPS() throws {
        let url = try XCTUnwrap(URL(string: "eddy://pair?url=https%3A%2F%2Feddy.example.com&code=ABCD-EFGH"))
        let link = try XCTUnwrap(EddyPairingLink(url: url))
        XCTAssertEqual(link.serverURL, "https://eddy.example.com")
        XCTAssertEqual(link.hostLabel, "eddy.example.com")
        XCTAssertEqual(link.code, "ABCD-EFGH")
        XCTAssertEqual(link.id, "https://eddy.example.com#ABCD-EFGH")
        XCTAssertEqual(link, EddyPairingLink(string: url.absoluteString))
    }

    func testLANAddress() throws {
        let link = try XCTUnwrap(EddyPairingLink(string: "eddy://pair?url=http%3A%2F%2F192.168.1.20%3A8788&code=WXYZ-1234"))
        XCTAssertEqual(link.serverURL, "http://192.168.1.20:8788")
        XCTAssertEqual(link.hostLabel, "192.168.1.20:8788")
        XCTAssertEqual(link.code, "WXYZ-1234")
    }

    func testNormalization() throws {
        let link = try XCTUnwrap(EddyPairingLink(string: " \n EdDy://PAIR/?code=%20aB-cD%0A&url=HTTPS%3A%2F%2Fhost%3A443%2F \t"))
        XCTAssertEqual(link.serverURL, "https://host:443")
        XCTAssertEqual(link.hostLabel, "host")
        XCTAssertEqual(link.code, "aB-cD")
        XCTAssertEqual(parse(address: "http://[::1]:8788/")?.serverURL, "http://[::1]:8788")
    }

    func testInvalidLinks() {
        for raw in [
            "not a link", "https://host", "https://pair?url=https://host&code=A",
            "eddy://show?url=https://host&code=A", "eddy://pair/sub?url=https://host&code=A",
            "eddy://user@pair?url=https://host&code=A", "eddy://pair:42?url=https://host&code=A",
            "eddy://pair:?url=https://host&code=A", "eddy://pair:99999999999999999999999?url=https://host&code=A",
            "eddy://pair?url=https://host&code=A#fragment", "eddy://pair?code=A", "eddy://pair?url=https://host",
            "eddy://pair?url=&code=A", "eddy://pair?url=https://host&code=", "eddy://pair?url=https://host&code=%zz",
            "eddy://pair?url=https://host&code=A&code=B", "eddy://pair?url=https://host&code=A&url=http://other",
        ] {
            XCTAssertNil(EddyPairingLink(string: raw), raw)
        }
    }

    func testInvalidOrigins() {
        for address in [
            "host", "http://", "https:///host", "http://user:pass@host", "https://user@host", "http://@host",
            "https://host/sub", "https://host//", "https://host/%2F", "https://host?q=1", "http://host/#test",
            "https://host?", "https://host#", "javascript:alert(1)", "file:///tmp", "ftp://host",
            "https://bad host", "http://host%00", "http://host:0", "http://host:65536", "http://host:",
            "https://host:99999999999999999999999", "http://bad..host", "http://[not-an-ip]/",
        ] {
            XCTAssertNil(parse(address: address), address)
        }
    }

    func testCodeRestrictions() {
        XCTAssertNotNil(parse(code: String(repeating: "A", count: 128)))
        for code in ["", " \n", "A B", "A\nB", "A\tB", "A\u{00a0}B", "A\u{00}B", String(repeating: "x", count: 129)] {
            XCTAssertNil(parse(code: code))
        }
    }

    private func parse(address: String = "https://host", code: String = "A") -> EddyPairingLink? {
        var components = URLComponents(string: "eddy://pair")!
        components.queryItems = [URLQueryItem(name: "url", value: address), URLQueryItem(name: "code", value: code)]
        return components.url.flatMap(EddyPairingLink.init(url:))
    }
}
