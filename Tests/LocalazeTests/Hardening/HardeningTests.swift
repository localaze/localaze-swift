/// What a hostile or intercepted server, or a mistaken configuration, can do to
/// the runtime: each case returns rather than throws, and leaves the app on the
/// content it had.
///
/// These follow the security scan of 2026-12-01. They sit beside the
/// conformance suite rather than in it until `contract/conformance.json` names
/// them.

import XCTest

@testable import Localaze

final class HardeningTests: XCTestCase {

    // MARK: - L7: https only, except a local stub

    func testOnlyHttpsOrALocalStubIsAccepted() {
        for good in [
            "https://localaze.com", "HTTPS://localaze.com/", "https://staging.example.org:8443/base",
            "http://localhost:8787", "http://127.0.0.1", "http://[::1]:8080", "http://10.0.2.2:8787",
            "http://LOCALHOST",
        ] {
            XCTAssertNil(LocalazeBaseUrl.problem(good), good)
        }
        for bad in [
            "http://localaze.com", "http://10.0.2.3", "http://localhost.evil.com", "ftp://localaze.com",
            "localaze.com", "", "https://", "not a url",
        ] {
            XCTAssertNotNil(LocalazeBaseUrl.problem(bad), bad)
        }
    }

    func testAnHttpBaseUrlIsAConfigurationErrorAndSendsNothing() async {
        let reported = Reported()
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json")),
        ])
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "secret-key", baseUrl: "http://localaze.com", applyImmediately: true,
            onDiagnostic: reported.callback, transport: transport))

        let status = await runtime.update()

        XCTAssertEqual(status.outcome, .failed)
        XCTAssertTrue(status.detail?.contains("must use https") ?? false, status.detail ?? "")
        XCTAssertTrue(transport.urls.isEmpty, "the key must never be sent: \(transport.urls)")
        XCTAssertTrue(reported.mentions("must use https"), "\(reported.messages)")
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
    }

    func testALocalStubOverHttpStillWorks() async {
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json")),
        ])
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", baseUrl: "http://10.0.2.2:8787", applyImmediately: true, transport: transport))

        let status = await runtime.update()
        XCTAssertEqual(status.outcome, .applied)
    }

    // MARK: - L4: the catalog applied is the version the policy accepted

    func testTheCatalogIsFetchedPinnedToTheAcceptedVersion() async {
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json")),
        ])
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", applyImmediately: true, transport: transport))

        let status = await runtime.update()

        XCTAssertEqual(status.outcome, .applied)
        let catalogUrl = transport.urls.first { $0.contains("/translations/") } ?? ""
        XCTAssertTrue(catalogUrl.hasSuffix("/api/v1/read/translations/ru?format=resolved&version=1.0.1"), catalogUrl)
    }

    func testACatalogOfAnotherVersionIsRefused() async {
        // /version offers a patch the policy accepts; the catalog that comes
        // back is a major, which no policy accepts.
        let storage = FakeStorage()
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(catalogSaying("swapped", "2.0.0")),
        ])
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", applyImmediately: true, transport: transport, storage: storage))

        let status = await runtime.update()

        XCTAssertEqual(status.outcome, .failed)
        XCTAssertTrue(status.detail?.contains("version 2.0.0, not the 1.0.1") ?? false, status.detail ?? "")
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        XCTAssertEqual(runtime.version, "1.0.0")
        XCTAssertEqual(storage.writes, 0, "a refused catalog leaves no trace")
    }

    func testACatalogWithNoVersionIsRefused() async {
        let unversioned = catalogSaying("unversioned", "1.0.1")
            .replacingOccurrences(of: "\"version\":\"1.0.1\",", with: "")
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(unversioned),
        ])
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", applyImmediately: true, transport: transport))

        let status = await runtime.update()

        XCTAssertEqual(status.outcome, .failed)
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
    }

    // MARK: - L5: the cache is namespaced by base URL and key

    func testTheCacheKeyIsAHashOfBaseUrlAndKeyThenTheLanguage() {
        // printf 'https://localaze.com\nk' | shasum -a 256 — worked out outside
        // the code, and the same value the Kotlin suite pins.
        XCTAssertEqual(localazeCacheKey(LocalazeConfig(apiKey: "k"), "ru"), "53f04309d977db37-ru")
        XCTAssertNotEqual(
            localazeCacheKey(LocalazeConfig(apiKey: "k"), "ru"),
            localazeCacheKey(LocalazeConfig(apiKey: "k", baseUrl: "https://staging.localaze.com"), "ru"))
        XCTAssertNotEqual(
            localazeCacheKey(LocalazeConfig(apiKey: "staging"), "ru"),
            localazeCacheKey(LocalazeConfig(apiKey: "production"), "ru"))
    }

    func testACatalogCachedUnderOneKeyIsNotReadUnderAnother() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("localaze-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = LocalazeFileStorage(assetDirectory: nil, cacheDirectory: directory)

        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(catalogSaying("from-staging", "1.0.1")),
        ])
        let staging = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "staging-key", transport: transport, storage: storage),
            compiledIn: catalogSaying("compiled", "1.0.0"))
        let status = await staging.update()
        XCTAssertEqual(status.outcome, .applied)

        let production = runtimeFor("ru", config: LocalazeConfig(apiKey: "production-key", storage: storage),
                                    compiledIn: catalogSaying("compiled", "1.0.0"))
        await production.load()
        XCTAssertEqual(production.render("auth.sign_out"), "compiled")

        let stagingAgain = runtimeFor("ru", config: LocalazeConfig(apiKey: "staging-key", storage: storage),
                                      compiledIn: catalogSaying("compiled", "1.0.0"))
        await stagingAgain.load()
        XCTAssertEqual(stagingAgain.render("auth.sign_out"), "from-staging")
    }

    func testAnEntryUnderTheBareLanguageIsIgnoredAndRemovedOnTheNextWrite() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("localaze-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = directory.appendingPathComponent("ru.json")
        try catalogSaying("from-an-older-sdk", "1.0.1").write(to: legacy, atomically: true, encoding: .utf8)
        let storage = LocalazeFileStorage(assetDirectory: nil, cacheDirectory: directory)

        let runtime = runtimeFor("ru", config: LocalazeConfig(apiKey: "k", storage: storage),
                                 compiledIn: catalogSaying("compiled", "1.0.0"))
        await runtime.load()
        XCTAssertEqual(runtime.render("auth.sign_out"), "compiled")

        let written = await storage.writeCache(localazeCacheKey(LocalazeConfig(apiKey: "k"), "ru"), "{}")
        XCTAssertTrue(written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertNil(LocalazeFileStorage.language(inNamespaced: "ru"))
        XCTAssertEqual(LocalazeFileStorage.language(inNamespaced: "53f04309d977db37-pt-BR"), "pt-BR")
    }

    // MARK: - L6: a newer bundled catalog beats an older cache

    func testACacheOlderThanTheBundleIsDropped() async {
        let reported = Reported()
        let storage = FakeStorage(
            asset: catalogSaying("from-bundled", "1.2.0"), cache: catalogSaying("from-old-cache", "1.1.3"))
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", onDiagnostic: reported.callback, storage: storage),
            compiledIn: catalogSaying("compiled", "1.2.0"))

        await runtime.load()

        XCTAssertEqual(runtime.render("auth.sign_out"), "from-bundled")
        XCTAssertEqual(runtime.version, "1.2.0")
        XCTAssertTrue(reported.mentions("older than the bundled 1.2.0"), "\(reported.messages)")
    }

    func testACacheOlderThanTheCompiledInCopyIsDroppedWhenNoBundleIsFound() async {
        let storage = FakeStorage(cache: catalogSaying("from-old-cache", "1.1.3"))
        let runtime = runtimeFor("ru", config: LocalazeConfig(apiKey: "k", storage: storage),
                                 compiledIn: catalogSaying("compiled", "1.2.0"))

        await runtime.load()

        XCTAssertEqual(runtime.render("auth.sign_out"), "compiled")
    }

    func testACacheAtOrAboveTheBundleIsKept() async {
        for version in ["1.2.0", "1.2.1", "1.10.0"] {
            let storage = FakeStorage(
                asset: catalogSaying("from-bundled", "1.2.0"), cache: catalogSaying("from-cache", version))
            let runtime = runtimeFor("ru", config: LocalazeConfig(apiKey: "k", storage: storage),
                                     compiledIn: catalogSaying("compiled", "1.2.0"))

            await runtime.load()

            XCTAssertEqual(runtime.render("auth.sign_out"), "from-cache", version)
        }
    }

    // MARK: - I10: the key never reaches a log through a description

    func testConfigDescriptionsMaskTheKey() {
        let config = LocalazeConfig(apiKey: "lz_live_0123456789abcdef", baseUrl: "https://example.org")
        var dumped = ""
        dump(config, to: &dumped)
        for text in [config.description, config.debugDescription, "\(config)", String(reflecting: config), dumped] {
            XCTAssertFalse(text.contains("lz_live") || text.contains("0123456789abcdef"), text)
            XCTAssertTrue(text.contains("***"), text)
        }
        XCTAssertTrue(config.description.contains("https://example.org"))
        XCTAssertEqual(config.apiKey, "lz_live_0123456789abcdef")
    }
}
