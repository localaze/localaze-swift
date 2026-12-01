/// `swift run localaze-generate` — the typed source and catalogs for one
/// published release.
///
/// See `contract/generator-contract.md`. This file is the only part of the
/// generator that touches the network or the filesystem; the decisions are in
/// `LocalazeGenerator`, where the tests reach them without either.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LocalazeGenerator

let usage = """
Generates typed Localaze translations for one published release.

Usage:
  LOCALAZE_KEY=<integration key> swift run localaze-generate --version <x.y.z> --out <file> --assets <dir>
  swift run localaze-generate --manifest <file> --catalogs <dir> --out <file> --assets <dir>

Options:
  --key          Integration key. Carries the project and the environment.
                 Prefer the LOCALAZE_KEY environment variable: an argument
                 shows in the process list and the shell history. --key wins
                 when both are set.
  --version      Release to generate from. A build should pin it.
                 Omitted means the environment's live release.
  --base-url     Default https://localaze.com. Must be https, except for
                 localhost, 127.0.0.1, ::1 and 10.0.2.2.
  --out          Generated file. Default Localaze.g.swift
  --assets       Catalog directory. Default localaze, the folder LocalazeFileStorage reads
  --allow-gaps   Generate even when a translation is missing.
  --manifest     Read the manifest from a file instead of the server.
  --catalogs     Read <language>.json catalogs from a directory.
  --help         Show this text.

"""

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func fail(_ problems: [String]) -> Int32 {
    printError("Generation failed:")
    for problem in problems { printError("  - \(problem)") }
    return 1
}

let flags: Set<String> = ["allow-gaps", "help"]
let valued: Set<String> = ["key", "version", "base-url", "out", "assets", "manifest", "catalogs"]

enum UsageError: Error { case message(String) }

func parse(_ arguments: [String]) throws -> [String: String?] {
    var options: [String: String?] = [:]
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        guard argument.hasPrefix("--") else { throw UsageError.message("Unexpected argument \"\(argument)\".") }
        let body = argument.dropFirst(2)
        let name: String
        var inline: String?
        if let equals = body.firstIndex(of: "=") {
            name = String(body[..<equals])
            inline = String(body[body.index(after: equals)...])
        } else {
            name = String(body)
        }
        if flags.contains(name) {
            options[name] = .some(nil)
        } else if valued.contains(name) {
            if let inline {
                options[name] = inline
            } else if index + 1 < arguments.count {
                index += 1
                options[name] = arguments[index]
            } else {
                throw UsageError.message("--\(name) needs a value.")
            }
        } else {
            throw UsageError.message("Unknown option \"--\(name)\".")
        }
        index += 1
    }
    return options
}

struct Inputs {
    var manifest: String?
    var catalogs: [String: String] = [:]
    var problems: [String] = []
}

func readOffline(_ manifestPath: String, _ catalogsPath: String) -> Inputs {
    guard let manifest = try? String(contentsOfFile: manifestPath, encoding: .utf8) else {
        return Inputs(problems: ["No manifest at \(manifestPath)."])
    }
    var inputs = Inputs(manifest: manifest)
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: catalogsPath) else {
        inputs.problems.append("No catalog directory at \(catalogsPath).")
        return inputs
    }
    // Every catalog present. A missing language is the plan's to report,
    // alongside every other problem.
    for name in names where name.hasSuffix(".json") {
        let path = (catalogsPath as NSString).appendingPathComponent(name)
        if let body = try? String(contentsOfFile: path, encoding: .utf8) {
            inputs.catalogs[String(name.dropLast(5))] = body
        }
    }
    return inputs
}

/// 5 MiB, the same cap as the runtime's transport.
let maxBodyBytes = 5 * 1024 * 1024
let maxRedirects = 5

/// Scheme, host and effective port: what decides whether a redirect may be
/// followed.
func requestOrigin(of url: URL) -> String {
    let scheme = url.scheme?.lowercased() ?? ""
    let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
    return "\(scheme)://\(url.host?.lowercased() ?? ""):\(port)"
}

/// One request, bounded as the runtime's are: the timeout covers the whole
/// request, the body is capped, and a redirect is followed only to the same
/// origin, because `URLSession` would otherwise resend the key to any host a
/// redirect names. The same shape as `BoundedRequest` in the runtime, which is
/// a separate module.
final class BoundedFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let origin: String
    private var response: HTTPURLResponse?
    private var body = Data()
    private var failure: String?
    private var redirects = 0
    private var continuation: CheckedContinuation<(HTTPURLResponse?, Data, String?), Never>?

    init(origin: String) { self.origin = origin }

    func run(_ request: URLRequest, timeout: TimeInterval) async -> (HTTPURLResponse?, Data, String?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let result = await withCheckedContinuation { continuation in
            queue.addOperation {
                self.continuation = continuation
                session.dataTask(with: request).resume()
            }
        }
        session.finishTasksAndInvalidate()
        return result
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let next = request.url, requestOrigin(of: next) == origin else {
            let elsewhere = request.url.map(requestOrigin(of:)) ?? "nowhere"
            failure = "refused a redirect from \(origin) to another origin, \(elsewhere)"
            completionHandler(nil)
            task.cancel()
            return
        }
        redirects += 1
        guard redirects <= maxRedirects else {
            failure = "stopped after \(maxRedirects) redirects"
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > Int64(maxBodyBytes) {
            failure = "the response body is larger than 5 MiB"
            completionHandler(.cancel)
            return
        }
        self.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        if body.count + data.count > maxBodyBytes {
            failure = "the response body is larger than 5 MiB"
            body = Data()
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if failure == nil, let error { failure = error.localizedDescription }
        continuation?.resume(returning: (response, body, failure))
        continuation = nil
    }
}

func get(_ url: URL, key: String) async -> (String?, [String]) {
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.setValue(key, forHTTPHeaderField: "X-Localaze-Key")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (response, data, failure) = await BoundedFetch(origin: requestOrigin(of: url)).run(request, timeout: 30)
    if let failure {
        return (nil, ["Could not reach \(url.scheme ?? "")://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? ""): \(failure)"])
    }
    let body = String(decoding: data, as: UTF8.self)
    let status = response?.statusCode ?? 0
    if status == 200 { return (body, []) }
    return (nil, problemsOf(url, status, body))
}

/// The server's RFC 9457 problem, read for its detail and any gaps.
func problemsOf(_ url: URL, _ status: Int, _ body: String) -> [String] {
    var gaps: [String] = []
    var detail = ""
    if let data = body.data(using: .utf8),
       let problem = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let text = problem["detail"] as? String { detail = ": \(text)" }
        if let list = problem["gaps"] as? [Any] { gaps = list.map { "\($0)" } }
    }
    let hint = status == 401 || status == 403 ? " Check the integration key." : ""
    return ["\(url.path) returned \(status)\(detail.isEmpty ? "." : detail)\(hint)"] + gaps
}

func endpoint(_ base: String, _ path: String, _ query: [(String, String)]) -> URL? {
    guard var components = URLComponents(string: base + path) else { return nil }
    components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
    return components.url
}

func fetch(key: String, version: String?, baseUrl: String, allowGaps: Bool) async -> Inputs {
    let base = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
    var query: [(String, String)] = []
    if let version, !version.isEmpty { query.append(("version", version)) }
    query.append(("strict", allowGaps ? "false" : "true"))
    guard let manifestUrl = endpoint(base, "/api/v1/read/manifest", query) else {
        return Inputs(problems: ["\(baseUrl) is not a valid base URL."])
    }

    let (manifest, problems) = await get(manifestUrl, key: key)
    guard let manifest else { return Inputs(problems: problems) }

    guard let data = manifest.data(using: .utf8),
          let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let pinned = parsed["version"] as? String,
          let languages = parsed["languages"] as? [String] else {
        return Inputs(manifest: manifest)
    }

    // Pinned to the version the manifest returned, even when the caller did
    // not pin: a release published between the two requests would otherwise
    // pair one version's manifest with another's catalogs.
    var inputs = Inputs(manifest: manifest)
    // A language that is not a tag is never put into a URL. The plan reports
    // it, beside every other problem.
    for language in languages where isLanguageTag(language) {
        let encoded = language.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? language
        guard let url = endpoint(base, "/api/v1/read/translations/\(encoded)",
                                 [("format", "resolved"), ("version", pinned)]) else { continue }
        let (body, failures) = await get(url, key: key)
        inputs.problems += failures
        if let body { inputs.catalogs[language] = body }
    }
    return inputs
}

func write(_ content: String, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(content.utf8).write(to: url)
}

func run(_ arguments: [String]) async -> Int32 {
    let options: [String: String?]
    do {
        options = try parse(arguments)
    } catch UsageError.message(let message) {
        printError("error: \(message)\n")
        printError(usage)
        return 64
    } catch {
        return 64
    }

    if options["help"] != nil {
        print(usage, terminator: "")
        return 0
    }

    func value(_ name: String) -> String? { options[name] ?? nil }

    let offline = value("manifest") != nil || value("catalogs") != nil
    if offline && (value("manifest") == nil || value("catalogs") == nil) {
        printError("error: --manifest and --catalogs go together.")
        return 64
    }
    let key = resolveKey(option: value("key"), environment: ProcessInfo.processInfo.environment["LOCALAZE_KEY"])
    if !offline && key == nil {
        printError("error: LOCALAZE_KEY or --key is required, or --manifest with --catalogs.")
        return 64
    }

    let allowGaps = options["allow-gaps"] != nil
    let baseUrl = value("base-url") ?? "https://localaze.com"
    if !offline, let problem = baseUrlProblem(baseUrl) {
        return fail(["--base-url: \(problem)."])
    }
    let inputs = offline
        ? readOffline(value("manifest")!, value("catalogs")!)
        : await fetch(key: key!, version: value("version"),
                      baseUrl: baseUrl,
                      allowGaps: allowGaps)
    guard inputs.problems.isEmpty, let manifest = inputs.manifest else {
        return fail(inputs.problems.isEmpty ? ["No manifest was read."] : inputs.problems)
    }

    let result = plan(manifest: manifest, catalogs: inputs.catalogs, allowGaps: allowGaps)
    for warning in result.warnings { printError("warning: \(warning)") }
    guard let planned = result.plan else { return fail(result.problems) }

    let out = value("out") ?? "Localaze.g.swift"
    let assets = value("assets") ?? "localaze"
    // Every path is checked before anything is written, so a refused one
    // leaves the previous output untouched.
    var files: [(String, String)] = []
    var outside: [String] = []
    for language in planned.languages {
        if let path = catalogPath(assets: assets, language: language) {
            files.append((path, planned.catalogs[language]!))
        } else {
            outside.append("The \"\(language)\" catalog would be written outside \(assets).")
        }
    }
    guard outside.isEmpty else { return fail(outside) }

    do {
        try write(emitSwift(planned), to: out)
        for (path, content) in files { try write(content, to: path) }
    } catch {
        return fail(["Could not write: \(error.localizedDescription)"])
    }

    print("Generated \(out) from \(planned.version) (\(planned.environment)): "
        + "\(planned.keys.count) keys, \(planned.languages.count) languages. Catalogs in \(assets)/.")
    return 0
}

exit(await run(Array(CommandLine.arguments.dropFirst())))
