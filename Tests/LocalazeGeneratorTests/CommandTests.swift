/// `localaze-generate` as a build runs it: a real process, real files.

import Foundation
import XCTest

/// The directory SwiftPM builds products into, found from the test bundle.
private var productsDirectory: URL {
    #if os(macOS)
    for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
        return bundle.bundleURL.deletingLastPathComponent()
    }
    fatalError("Could not find the products directory")
    #else
    return Bundle.main.bundleURL
    #endif
}

private func generate(
    _ arguments: [String], environment: [String: String] = [:]
) throws -> (status: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = productsDirectory.appendingPathComponent("localaze-generate")
    process.arguments = arguments
    var inherited = ProcessInfo.processInfo.environment
    inherited["LOCALAZE_KEY"] = nil
    process.environment = inherited.merging(environment) { $1 }
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    process.waitUntilExit()
    return (process.terminationStatus,
            String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
}

final class CommandTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("localaze-gen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testWritesTheGoldenSourceAndEveryCatalog() throws {
        let result = try generate([
            "--manifest", fixtures.appendingPathComponent("manifest.json").path,
            "--catalogs", fixtures.appendingPathComponent("catalogs").path,
            "--out", directory.appendingPathComponent("Sources/Localaze.g.swift").path,
            "--assets", directory.appendingPathComponent("Localaze").path,
        ])

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(
            try String(contentsOf: directory.appendingPathComponent("Sources/Localaze.g.swift"), encoding: .utf8),
            try String(contentsOf: goldenPath, encoding: .utf8))
        for language in ["az", "ru"] {
            XCTAssertEqual(
                try Data(contentsOf: directory.appendingPathComponent("Localaze/\(language).json")),
                try Data(contentsOf: fixtures.appendingPathComponent("catalogs/\(language).json")))
        }
    }

    func testAFailureExitsOneNamesTheProblemAndWritesNothing() throws {
        let onlyAz = directory.appendingPathComponent("only-az")
        try FileManager.default.createDirectory(at: onlyAz, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixtures.appendingPathComponent("catalogs/az.json"),
            to: onlyAz.appendingPathComponent("az.json"))

        let result = try generate([
            "--manifest", fixtures.appendingPathComponent("manifest.json").path,
            "--catalogs", onlyAz.path,
            "--out", directory.appendingPathComponent("Sources/Localaze.g.swift").path,
            "--assets", directory.appendingPathComponent("Localaze").path,
        ])

        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.stderr.contains("No catalog for language \"ru\"."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Sources").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Localaze").path))
    }

    func testAUsageErrorExits64() throws {
        let result = try generate(["--nonsense"])
        XCTAssertEqual(result.status, 64)
        XCTAssertTrue(result.stderr.contains("Unknown option \"--nonsense\""))
    }

    func testAnUnreachableServerIsAFailureNotACrash() throws {
        let result = try generate([
            "--key", "k", "--base-url", "http://127.0.0.1:9",
            "--out", directory.appendingPathComponent("Localaze.g.swift").path,
            "--assets", directory.appendingPathComponent("Localaze").path,
        ])
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.stderr.contains("Could not reach http://127.0.0.1:9"), result.stderr)
    }

    private var outputs: [String] {
        ["--out", directory.appendingPathComponent("Localaze.g.swift").path,
         "--assets", directory.appendingPathComponent("Localaze").path]
    }

    func testKeyFromEnv() throws {
        let server = try ReadApiServer(goodKey: "env-key")
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)"

        let fromEnvironment = try generate(["--base-url", base] + outputs, environment: ["LOCALAZE_KEY": "env-key"])
        XCTAssertEqual(fromEnvironment.status, 0, fromEnvironment.stderr)
        XCTAssertFalse(server.requests.isEmpty)
        XCTAssertTrue(server.requests.allSatisfy { $0.key == "env-key" }, "\(server.requests)")
        XCTAssertEqual(
            try String(contentsOf: directory.appendingPathComponent("Localaze.g.swift"), encoding: .utf8),
            try String(contentsOf: goldenPath, encoding: .utf8))

        let before = server.requests.count
        let both = try generate(["--key", "option-key", "--base-url", base] + outputs,
                                environment: ["LOCALAZE_KEY": "env-key"])
        XCTAssertEqual(both.status, 1)
        XCTAssertTrue(both.stderr.contains("returned 401"), both.stderr)
        XCTAssertEqual(server.requests.dropFirst(before).map(\.key), ["option-key"])
    }

    func testWithNeitherKeyItIsAUsageError() throws {
        let result = try generate(outputs)
        XCTAssertEqual(result.status, 64)
        XCTAssertTrue(result.stderr.contains("LOCALAZE_KEY or --key is required"), result.stderr)
    }

    func testHttpBaseUrlRefused() throws {
        let result = try generate(["--key", "k", "--base-url", "http://example.com"] + outputs)
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.stderr.contains("\"http://example.com\" must use https"), result.stderr)
        XCTAssertFalse(result.stderr.contains("Could not reach"), result.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Localaze.g.swift").path))

        // A local host is accepted: nothing listens on port 9, so it gets as
        // far as trying to connect.
        let local = try generate(["--key", "k", "--base-url", "http://localhost:9"] + outputs)
        XCTAssertEqual(local.status, 1)
        XCTAssertFalse(local.stderr.contains("must use https"), local.stderr)
        XCTAssertTrue(local.stderr.contains("Could not reach http://localhost:9"), local.stderr)
    }

    func testPathTraversal() throws {
        // A manifest naming "../../package", with a catalog where that name
        // resolves from the catalogs directory.
        let manager = FileManager.default
        let catalogs = directory.appendingPathComponent("in/a/catalogs")
        try manager.createDirectory(at: catalogs, withIntermediateDirectories: true)
        for language in ["az", "ru"] {
            try manager.copyItem(at: fixtures.appendingPathComponent("catalogs/\(language).json"),
                                 to: catalogs.appendingPathComponent("\(language).json"))
        }
        try manager.copyItem(at: fixtures.appendingPathComponent("catalogs/ru.json"),
                             to: directory.appendingPathComponent("in/package.json"))
        let manifest = directory.appendingPathComponent("in/manifest.json")
        try fixture("manifest.json")
            .replacingOccurrences(of: #""languages": ["az", "ru"]"#, with: #""languages": ["az", "ru", "../../package"]"#)
            .write(to: manifest, atomically: true, encoding: .utf8)
        XCTAssertTrue(try String(contentsOf: manifest, encoding: .utf8).contains("../../package"),
                      "the fixture's languages line moved")
        let before = try listing()

        let result = try generate(["--manifest", manifest.path, "--catalogs", catalogs.path] + outputs)

        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.stderr.contains("Language \"../../package\""), result.stderr)
        XCTAssertEqual(try listing(), before, "nothing written anywhere")
    }

    private func listing() throws -> [String] {
        let enumerator = FileManager.default.enumerator(atPath: directory.path)
        return (enumerator?.allObjects as? [String] ?? []).sorted()
    }
}
