/// `LocalazeUrlSessionTransport` against a server it should not trust, through
/// the `HostileServer` stub in `Fakes/`, so no socket is opened.
///
/// The transport's own details. `FetchTests` holds the conformance cases
/// (`fetch.cross-origin-redirect-refused`, `fetch.body-capped`), which run the
/// same transport under a runtime.

import Foundation
import XCTest

@testable import Localaze

final class TransportTests: XCTestCase {
    private func transport(timeout: TimeInterval = 10) -> LocalazeUrlSessionTransport {
        hostileTransport(timeout: timeout)
    }

    override func setUp() {
        HostileServer.reset()
    }

    func testAPlainRequestComesBack() async {
        let response = await transport().get("https://api.test/plain", headers: ["X-Localaze-Key": "k"])
        XCTAssertNil(response.error)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.body, "here")
        XCTAssertEqual(response.etag, "\"v1\"")
    }

    func testASameOriginRedirectIsFollowed() async {
        let response = await transport().get("https://api.test/same", headers: ["X-Localaze-Key": "k"])
        XCTAssertNil(response.error)
        XCTAssertEqual(response.body, "here")
    }

    func testACrossOriginRedirectFailsAndTheKeyNeverLeaves() async {
        let response = await transport().get("https://api.test/away", headers: ["X-Localaze-Key": "secret"])

        XCTAssertEqual(response.status, 0)
        XCTAssertTrue(response.error?.contains("another origin") ?? false, response.error ?? "no error")
        XCTAssertFalse(HostileServer.requests.contains { $0.contains("collector.test") },
                       "the other origin must never be contacted: \(HostileServer.requests)")
    }

    func testSameOriginRedirectsStopAfterFive() async {
        let response = await transport().get("https://api.test/loop", headers: ["X-Localaze-Key": "k"])
        XCTAssertTrue(response.error?.contains("stopped after 5 redirects") ?? false, response.error ?? "no error")
        XCTAssertEqual(HostileServer.requests.count, 6, "the first request and five redirects: \(HostileServer.requests)")
    }

    func testARedirectToPlainHttpIsAnotherOrigin() async {
        let response = await transport().get("https://api.test/downgrade", headers: ["X-Localaze-Key": "secret"])
        XCTAssertTrue(response.error?.contains("another origin") ?? false, response.error ?? "no error")
        XCTAssertFalse(HostileServer.requests.contains { $0.hasPrefix("http://") })
    }

    func testABodyWithAnOversizedLengthIsRefused() async {
        let response = await transport().get("https://api.test/declared-too-big", headers: [:])
        XCTAssertTrue(response.error?.contains("larger than 5 MiB") ?? false, response.error ?? "no error")
        XCTAssertNil(response.body)
    }

    func testAStreamedBodyIsAbandonedOnceItPassesTheCap() async {
        let response = await transport().get("https://api.test/streamed-too-big", headers: [:])
        XCTAssertTrue(response.error?.contains("larger than 5 MiB") ?? false, response.error ?? "no error")
        XCTAssertNil(response.body)
    }

    func testABodyAtTheCapIsRead() async {
        let response = await transport().get("https://api.test/at-cap", headers: [:])
        XCTAssertNil(response.error)
        XCTAssertEqual(response.body?.utf8.count, LocalazeUrlSessionTransport.maxBodyBytes)
    }

    func testTheTimeoutCoversTheWholeRequest() async {
        let started = Date()
        let response = await transport(timeout: 1).get("https://api.test/stalls", headers: [:])
        XCTAssertNotNil(response.error)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testOriginsCompareSchemeHostAndPort() {
        XCTAssertEqual(requestOrigin(of: URL(string: "https://LOCALAZE.com/a")!),
                       requestOrigin(of: URL(string: "https://localaze.com:443/b")!))
        XCTAssertNotEqual(requestOrigin(of: URL(string: "https://localaze.com")!),
                          requestOrigin(of: URL(string: "http://localaze.com")!))
        XCTAssertNotEqual(requestOrigin(of: URL(string: "https://localaze.com")!),
                          requestOrigin(of: URL(string: "https://localaze.com:8443")!))
    }
}
