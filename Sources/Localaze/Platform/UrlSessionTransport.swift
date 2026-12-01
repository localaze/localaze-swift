/// The default transport. The only network code in the package.
///
/// This file and `FileStorage.swift` are the only ones permitted to touch
/// `URLSession` and `FileManager`.

import Foundation

public struct LocalazeUrlSessionTransport: LocalazeTransport {
    /// 5 MiB. A catalog of several thousand keys is well under 1 MiB.
    static let maxBodyBytes = 5 * 1024 * 1024

    /// Same-origin redirects followed before the request fails.
    static let maxRedirects = 5

    private let configuration: URLSessionConfiguration
    private let timeout: TimeInterval
    private let maxBytes: Int

    public init(timeout: TimeInterval = 10) {
        self.init(configuration: .ephemeral, timeout: timeout)
    }

    /// For tests, which substitute a `URLProtocol` through the configuration.
    init(configuration base: URLSessionConfiguration, timeout: TimeInterval, maxBytes: Int = maxBodyBytes) {
        let configuration = base.copy() as! URLSessionConfiguration
        configuration.timeoutIntervalForRequest = timeout
        // The whole request, body included. The request timeout alone is the
        // longest silence between packets, so a server trickling a byte at a
        // time would never trip it.
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData

        self.configuration = configuration
        self.timeout = timeout
        self.maxBytes = maxBytes
    }

    /// Returns a failed response rather than throwing, whatever goes wrong.
    ///
    /// A caller that has to wrap every call in a `do`/`catch` has an interface
    /// that lied to it, and this one promises not to throw. The body is capped
    /// at 5 MiB, the timeout covers the whole request, and a redirect to
    /// another origin fails rather than carrying the key there.
    public func get(_ url: String, headers: [String: String]) async -> LocalazeResponse {
        guard let target = URL(string: url) else {
            return .failed("not a URL: \(url)")
        }

        var request = URLRequest(url: target, timeoutInterval: timeout)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let outcome = await BoundedRequest(origin: requestOrigin(of: target), maxBytes: maxBytes)
            .run(request, configuration: configuration)

        if let failure = outcome.failure { return .failed(failure) }
        guard let http = outcome.response else { return .failed("not an HTTP response") }

        // URLSession normalises header names, so the ETag comes back however
        // the server spelled it.
        let etag = http.value(forHTTPHeaderField: "ETag")

        // 304 carries no body, and decoding an empty one as a missing body
        // would turn the cheap path into a reported failure.
        if http.statusCode == 304 {
            return LocalazeResponse(status: 304, etag: etag)
        }

        // utf8 explicitly: catalogs carry Cyrillic and Azerbaijani, and a lossy
        // conversion would corrupt both.
        return LocalazeResponse(
            status: http.statusCode,
            body: String(data: outcome.body, encoding: .utf8),
            etag: etag)
    }
}

/// Scheme, host and effective port: what decides whether a redirect may be
/// followed.
func requestOrigin(of url: URL) -> String {
    let scheme = url.scheme?.lowercased() ?? ""
    let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
    return "\(scheme)://\(url.host?.lowercased() ?? ""):\(port)"
}

/// One request, with its own session and delegate, so a redirect can be judged
/// and the body counted as it arrives.
private final class BoundedRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Outcome {
        var response: HTTPURLResponse?
        var body = Data()
        var failure: String?
    }

    private let origin: String
    private let maxBytes: Int

    // Touched only from the session's serial delegate queue.
    private var outcome = Outcome()
    private var redirects = 0
    private var continuation: CheckedContinuation<Outcome, Never>?

    init(origin: String, maxBytes: Int) {
        self.origin = origin
        self.maxBytes = maxBytes
    }

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async -> Outcome {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let result = await withCheckedContinuation { continuation in
            queue.addOperation {
                self.continuation = continuation
                session.dataTask(with: request).resume()
            }
        }
        // The session holds its delegate until invalidated.
        session.finishTasksAndInvalidate()
        return result
    }

    /// `URLSession` would follow a redirect to any host and resend every
    /// header, the integration key included. Only the same origin is followed,
    /// and only five times.
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let next = request.url, requestOrigin(of: next) == origin else {
            let elsewhere = request.url.map { requestOrigin(of: $0) } ?? "nowhere"
            outcome.failure = "refused a redirect from \(origin) to another origin, \(elsewhere)"
            completionHandler(nil)
            task.cancel()
            return
        }
        redirects += 1
        guard redirects <= LocalazeUrlSessionTransport.maxRedirects else {
            outcome.failure = "stopped after \(LocalazeUrlSessionTransport.maxRedirects) redirects"
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if response.expectedContentLength > Int64(maxBytes) {
            outcome.failure = tooLarge
            completionHandler(.cancel)
            return
        }
        outcome.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard outcome.failure == nil else { return }
        if outcome.body.count + data.count > maxBytes {
            outcome.failure = tooLarge
            outcome.body = Data()
            dataTask.cancel()
            return
        }
        outcome.body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if outcome.failure == nil, let error {
            outcome.failure = error.localizedDescription
        }
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    private var tooLarge: String { "the response body is larger than \(maxBytes / (1024 * 1024)) MiB" }
}
