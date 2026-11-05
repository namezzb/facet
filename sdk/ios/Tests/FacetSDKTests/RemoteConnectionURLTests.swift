import XCTest
@testable import FacetSDK

final class RemoteConnectionURLTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    func testParsesCanonicalRemoteLaunchURL() throws {
        let url = try XCTUnwrap(URL(string: "facet://connect?host=example.com&port=443&pairCode=ABC234&ttl=3600&wsScheme=wss&basePath=%2Fws"))

        let config = try XCTUnwrap(RemoteConnectionManager.parseRemoteURL(url, now: now))

        XCTAssertEqual(config.host, "example.com")
        XCTAssertEqual(config.port, 443)
        XCTAssertEqual(config.pairCode, "ABC234")
        XCTAssertEqual(config.expiresAt, now.addingTimeInterval(3_600))
        XCTAssertEqual(config.wsScheme, "wss")
        XCTAssertEqual(config.basePath, "/ws")
    }

    func testParsesIntegratingAppCustomSchemeRoute() throws {
        let url = try XCTUnwrap(URL(string: "example://facet/connect?host=facet.example.test&port=443&pairCode=DEF345&ttl=3600&wsScheme=wss"))

        let config = try XCTUnwrap(RemoteConnectionManager.parseRemoteURL(url, now: now))

        XCTAssertEqual(config.host, "facet.example.test")
        XCTAssertEqual(config.port, 443)
        XCTAssertEqual(config.pairCode, "DEF345")
    }

    func testRejectsMissingConnectionParametersAndInvalidRanges() throws {
        let missingPairCode = try XCTUnwrap(URL(string: "example://facet/connect?host=example.com&port=443&ttl=3600"))
        let invalidPort = try XCTUnwrap(URL(string: "example://facet/connect?host=example.com&port=70000&pairCode=ABC234&ttl=3600"))
        let invalidTTL = try XCTUnwrap(URL(string: "example://facet/connect?host=example.com&port=443&pairCode=ABC234&ttl=0"))

        XCTAssertNil(RemoteConnectionManager.parseRemoteURL(missingPairCode, now: now))
        XCTAssertNil(RemoteConnectionManager.parseRemoteURL(invalidPort, now: now))
        XCTAssertNil(RemoteConnectionManager.parseRemoteURL(invalidTTL, now: now))
    }
}
