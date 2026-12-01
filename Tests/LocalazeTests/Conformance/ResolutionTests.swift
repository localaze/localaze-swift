/// Conformance group: resolution. Contract section 7.

import Foundation
import XCTest

@testable import Localaze

final class ResolutionTests: XCTestCase {

    func testAppliedOverCachedOverBundled() async {
        let storage = FakeStorage(
            asset: catalogSaying("from-bundled", "1.0.0"),
            cache: catalogSaying("from-cached", "1.0.0"))
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(catalogSaying("from-applied", "1.0.1")),
        ])

        let runtime = runtimeFor(
            "ru",
            config: LocalazeConfig(
                apiKey: "k", applyImmediately: true,
                transport: transport, storage: storage),
            compiledIn: catalogSaying("from-compiled-in", "1.0.0"))

        XCTAssertEqual(runtime.render("auth.sign_out"), "from-compiled-in")

        await runtime.load()
        XCTAssertEqual(runtime.render("auth.sign_out"), "from-cached")

        await runtime.update()
        XCTAssertEqual(runtime.render("auth.sign_out"), "from-applied")
    }

    func testBundledBeatsCompiledInWhenThereIsNoCache() async {
        let storage = FakeStorage(asset: catalogSaying("from-bundled", "1.0.0"))
        let runtime = runtimeFor(
            "ru",
            config: LocalazeConfig(apiKey: "k", storage: storage),
            compiledIn: catalogSaying("from-compiled-in", "1.0.0"))

        await runtime.load()
        XCTAssertEqual(runtime.render("auth.sign_out"), "from-bundled")
    }

    func testPerKeyFallback() async {
        // partial-ru.json omits billing.due. The three keys it has come from
        // the asset; the missing one falls through to the compiled-in copy.
        // Per key, not per catalog.
        let storage = FakeStorage(asset: fixture("bundled/partial-ru.json"))
        let runtime = runtimeFor(
            "ru", config: LocalazeConfig(apiKey: "k", storage: storage))

        await runtime.load()

        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        XCTAssertEqual(
            runtime.render("billing.due", args: ["when": utc(2026, 3, 1)]),
            "Оплата до 2026-03-01T00:00:00Z")
    }

    func testCacheSurvivesLaunch() async {
        let storage = FakeStorage(asset: catalogSaying("from-bundled", "1.0.0"))
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(catalogSaying("from-applied", "1.0.1")),
        ])

        let first = runtimeFor(
            "ru",
            config: LocalazeConfig(
                apiKey: "k", applyImmediately: true,
                transport: transport, storage: storage),
            compiledIn: catalogSaying("compiled", "1.0.0"))
        await first.load()
        await first.update()

        let relaunched = runtimeFor(
            "ru",
            config: LocalazeConfig(apiKey: "k", storage: storage),
            compiledIn: catalogSaying("compiled", "1.0.0"))
        await relaunched.load()

        XCTAssertEqual(relaunched.render("auth.sign_out"), "from-applied")
        XCTAssertEqual(relaunched.version, "1.0.1")
    }

    func testNoStorageIsSessionOnly() async {
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(catalogSaying("from-applied", "1.0.1")),
        ])
        let config = LocalazeConfig(
            apiKey: "k", applyImmediately: true, transport: transport)

        let session = runtimeFor(
            "ru", config: config, compiledIn: catalogSaying("compiled", "1.0.0"))
        let status = await session.update()

        XCTAssertEqual(status.outcome, .applied)
        XCTAssertTrue(status.detail?.contains("this session only") ?? false)
        XCTAssertEqual(session.render("auth.sign_out"), "from-applied")

        let relaunched = runtimeFor(
            "ru", config: config, compiledIn: catalogSaying("compiled", "1.0.0"))
        await relaunched.load()
        XCTAssertEqual(relaunched.render("auth.sign_out"), "compiled")
    }

    func testOfflineFirstLaunch() {
        // Fresh install, no network, no cache. Every key still renders, and no
        // request is made at all.
        let transport = FakeTransport()
        let runtime = runtimeFor(
            "ru", config: LocalazeConfig(apiKey: "k", transport: transport))

        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        XCTAssertEqual(
            runtime.render("auth.welcome", args: ["name": "Аян"]),
            "Добро пожаловать, Аян")
        XCTAssertEqual(
            runtime.render("inbox.unread", args: ["count": 11], selector: 11),
            "У вас 11 сообщений")
        XCTAssertTrue(transport.urls.isEmpty)
    }

    func testApplyImmediatelyOffHoldsTheCatalog() async {
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(catalogSaying("from-applied", "1.0.1")),
        ])
        let runtime = runtimeFor(
            "ru",
            config: LocalazeConfig(apiKey: "k", transport: transport),
            compiledIn: catalogSaying("compiled", "1.0.0"))

        await runtime.update()
        XCTAssertEqual(
            runtime.render("auth.sign_out"), "compiled",
            "text must not change under a user mid-session")

        XCTAssertTrue(runtime.applyPending())
        XCTAssertEqual(runtime.render("auth.sign_out"), "from-applied")
        XCTAssertFalse(runtime.applyPending())
    }

    func testCacheNamespaced() async throws {
        // The contract's own value, so every SDK is checked against one number.
        XCTAssertEqual(localazeCacheKey(LocalazeConfig(apiKey: "demo-key"), "ru"), "85935ec9ad72b055-ru")
        XCTAssertEqual(
            localazeCacheKey(LocalazeConfig(apiKey: "demo-key", baseUrl: "https://localaze.com/"), "ru"),
            "85935ec9ad72b055-ru", "a trailing slash is not another configuration")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("localaze-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = LocalazeFileStorage(assetDirectory: nil, cacheDirectory: directory)
        let compiled = catalogSaying("compiled", "1.0.0")

        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(catalogSaying("from-staging", "1.0.1")),
        ])
        let staging = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "staging-key", transport: transport, storage: storage), compiledIn: compiled)
        let status = await staging.update()
        XCTAssertEqual(status.outcome, .applied)
        let namespaced = localazeCacheKey(LocalazeConfig(apiKey: "staging-key"), "ru")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["\(namespaced).json"])

        // Another key, then another base URL: neither reads staging's entry.
        for config in [
            LocalazeConfig(apiKey: "production-key", storage: storage),
            LocalazeConfig(apiKey: "staging-key", baseUrl: "https://eu.localaze.com", storage: storage),
        ] {
            let other = runtimeFor("ru", config: config, compiledIn: compiled)
            await other.load()
            XCTAssertEqual(other.render("auth.sign_out"), "compiled", config.baseUrl)
        }

        let stagingAgain = runtimeFor("ru", config: LocalazeConfig(apiKey: "staging-key", storage: storage),
                                      compiledIn: compiled)
        await stagingAgain.load()
        XCTAssertEqual(stagingAgain.render("auth.sign_out"), "from-staging")

        // An entry an older SDK wrote under the bare language is never read,
        // and the default storage deletes it when it writes the namespaced one.
        let legacy = directory.appendingPathComponent("ru.json")
        try catalogSaying("from-an-older-sdk", "1.0.1").write(to: legacy, atomically: true, encoding: .utf8)
        let upgraded = runtimeFor("ru", config: LocalazeConfig(apiKey: "k", storage: storage), compiledIn: compiled)
        await upgraded.load()
        XCTAssertEqual(upgraded.render("auth.sign_out"), "compiled")

        let written = await storage.writeCache(localazeCacheKey(LocalazeConfig(apiKey: "k"), "ru"), "{}")
        XCTAssertTrue(written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertNil(LocalazeFileStorage.language(inNamespaced: "ru"))
        XCTAssertEqual(LocalazeFileStorage.language(inNamespaced: "85935ec9ad72b055-pt-BR"), "pt-BR")
    }

    func testBundledNewerThanCache() async {
        let reported = Reported()
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", onDiagnostic: reported.callback,
            storage: FakeStorage(
                asset: fixture("updates/minor-1.1.0-ru.json"),
                cache: fixture("updates/patch-1.0.1-ru.json"))))

        await runtime.load()

        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход", "not the cached 1.0.1's Выйти")
        XCTAssertEqual(runtime.version, "1.1.0")
        XCTAssertTrue(reported.mentions("older than the bundled 1.1.0"), "\(reported.messages)")

        // With no bundled asset readable, the compiled-in copy is the floor.
        let noAsset = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", storage: FakeStorage(cache: catalogSaying("from-old-cache", "1.1.3"))),
            compiledIn: catalogSaying("compiled", "1.2.0"))
        await noAsset.load()
        XCTAssertEqual(noAsset.render("auth.sign_out"), "compiled")

        // A version that does not parse cannot be shown to be newer.
        let garbled = Reported()
        let unparseable = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", onDiagnostic: garbled.callback,
            storage: FakeStorage(cache: catalogSaying("from-garbled-cache", "latest"))))
        await unparseable.load()
        XCTAssertEqual(unparseable.render("auth.sign_out"), "Выход")
        XCTAssertTrue(garbled.mentions("\"latest\" is not a version"), "\(garbled.messages)")

        // Equal or higher is kept, compared numerically.
        for version in ["1.2.0", "1.2.1", "1.10.0"] {
            let kept = runtimeFor("ru", config: LocalazeConfig(
                apiKey: "k",
                storage: FakeStorage(
                    asset: catalogSaying("from-bundled", "1.2.0"), cache: catalogSaying("from-cache", version))),
                compiledIn: catalogSaying("compiled", "1.2.0"))
            await kept.load()
            XCTAssertEqual(kept.render("auth.sign_out"), "from-cache", version)
        }
    }

}

private func utc(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(from: DateComponents(year: year, month: month, day: day))!
}
