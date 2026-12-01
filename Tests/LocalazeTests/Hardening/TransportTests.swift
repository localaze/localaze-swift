/// `LocalazeUrlSessionTransport` against a server it should not trust, through
/// a `URLProtocol` stub so no socket is opened.
///
/// Scan findings L7 (redirects) and L8 (body size, whole-request timeout).

import Foundation
import XCTest

@testable import Localaze

/// Answers by path. Every request it sees is recorded with the key it carried.
private final class HostileServer: URLProtocol {
    private static let lock = NSLock()
    private static var seen: [String] = []

    static var requests: [String] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }

    static func reset() {
        lock.lock(); seen = []; lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let client else { return }
        Self.lock.lock()
        Self.seen.append("\(url.absoluteString) key=\(request.value(forHTTPHeaderField: "X-Localaze-Key") ?? "-")")
        Self.lock.unlock()

        switch url.path {
        case "/same":
            redirect(to: "https://api.test/final")
        case "/away":
            redirect(to: "https://collector.test/collect")
        case "/downgrade":
            redirect(to: "http://api.test/final")
        case "/declared-too-big":
            respond(headers: ["Content-Length": "\(LocalazeUrlSessionTransport.maxBodyBytes + 1)"])
            send(bytes: 64 * 1024)
            client.urlProtocolDidFinishLoading(self)
        case "/streamed-too-big":
            respond(headers: [:])
            for _ in 0..<160 { send(bytes: 64 * 1024) }  // 10 MiB, no length given
            client.urlProtocolDidFinishLoading(self)
        case "/at-cap":
            respond(headers: [:])
            for _ in 0..<80 { send(bytes: 64 * 1024) }   // exactly 5 MiB
            client.urlProtocolDidFinishLoading(self)
        case "/stalls":
            respond(headers: [:])
            send(bytes: 1)
            // Never finishes: only the whole-request timeout can end it.
        default:
            respond(headers: ["ETag": "\"v1\""])
            client.urlProtocol(self, didLoad: Data("here".utf8))
            client.urlProtocolDidFinishLoading(self)
        }
    }

    private func respond(headers: [String: String]) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    private func send(bytes: Int) {
        client?.urlProtocol(self, didLoad: Data(repeating: UInt8(ascii: "x"), count: bytes))
    }

    private func redirect(to location: String) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
            headerFields: ["Location": location])!
        var next = request
        next.url = URL(string: location)
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TransportTests: XCTestCase {
    private func transport(timeout: TimeInterval = 10) -> LocalazeUrlSessionTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HostileServer.self]
        return LocalazeUrlSessionTransport(configuration: configuration, timeout: timeout)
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
