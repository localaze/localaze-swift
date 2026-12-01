/// A server the default transport should not trust, as a `URLProtocol`, so no
/// socket is opened. Answers by path; for the read API's translations path, by
/// host: `away.test` redirects to another origin, `big.test` streams 10 MiB.

import Foundation

@testable import Localaze

/// Answers by path. Every request it sees is recorded with the key it carried.
final class HostileServer: URLProtocol {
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
        case "/api/v1/read/version":
            respond(headers: [:])
            client.urlProtocol(self, didLoad: Data(versionBody("1.0.1").utf8))
            client.urlProtocolDidFinishLoading(self)
        case let path where path.hasPrefix("/api/v1/read/translations/") && url.host == "away.test":
            redirect(to: "https://collector.test/collect")
        case let path where path.hasPrefix("/api/v1/read/translations/") && url.host == "big.test":
            respond(headers: [:])
            for _ in 0..<160 { send(bytes: 64 * 1024) }  // 10 MiB, no length given
            client.urlProtocolDidFinishLoading(self)
        case "/loop":
            redirect(to: url.absoluteString)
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

/// The default transport, with `HostileServer` answering in place of a network.
func hostileTransport(timeout: TimeInterval = 10) -> LocalazeUrlSessionTransport {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HostileServer.self]
    return LocalazeUrlSessionTransport(configuration: configuration, timeout: timeout)
}
