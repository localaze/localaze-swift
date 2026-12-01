/// Conformance group: fetch. Contract section 6.

import XCTest

@testable import Localaze

private func runtimeWith(
    _ transport: FakeTransport,
    storage: FakeStorage? = nil,
    reported: Reported? = nil,
    policy: LocalazeUpdatePolicy = .minorAndPatch,
    applyImmediately: Bool = true
) -> LocalazeRuntime {
    runtimeFor(
        "ru",
        config: LocalazeConfig(
            apiKey: "test-key",
            policy: policy,
            applyImmediately: applyImmediately,
            onDiagnostic: reported?.callback,
            transport: transport,
            storage: storage))
}

final class FetchTests: XCTestCase {

    func testSendsApiKey() async {
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json")),
        ])

        await runtimeWith(transport).update()

        XCTAssertFalse(transport.headers.isEmpty)
        for headers in transport.headers {
            XCTAssertEqual(headers["X-Localaze-Key"], "test-key")
        }
        // The key carries the project and the environment, so neither appears
        // in any URL. A staging build cannot read production by editing one.
        for url in transport.urls {
            XCTAssertFalse(url.contains("project"), url)
            XCTAssertFalse(url.contains("environment"), url)
        }
    }

    func testSendsIfNoneMatch() async {
        // Not done by the implementation this replaces, though the server has
        // served version-scoped ETags all along.
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json"), etag: "\"1.0.1-ab\""),
        ])
        let runtime = runtimeWith(transport)

        await runtime.update()
        XCTAssertNil(
            transport.headerValue("If-None-Match"),
            "nothing is held before the first fetch")

        transport.responses["/version"] = ok(versionBody("1.0.2"))
        await runtime.update()

        XCTAssertEqual(transport.headerValue("If-None-Match"), "\"1.0.1-ab\"")
    }

    func testVersionEndpointReportsItsStatus() async {
        // Found by the example app, not by a unit test. Without the status a
        // wrong API key and a quiet network produce the same diagnostic.
        let reported = Reported()
        let transport = FakeTransport(["/version": LocalazeResponse(status: 401)])

        let status = await runtimeWith(transport, reported: reported).update()

        XCTAssertEqual(status.outcome, .failed)
        XCTAssertTrue(
            reported.mentions("401"),
            "a 401 must be distinguishable from a quiet network")
    }

    func testSameVersionIsUpToDate() async {
        // Nothing was refused: the server and the app agree. This is the most
        // common outcome in production, so its wording matters most.
        let reported = Reported()
        let transport = FakeTransport(["/version": ok(versionBody("1.0.0"))])

        let status = await runtimeWith(transport, reported: reported).update()

        XCTAssertEqual(status.outcome, .upToDate)
        XCTAssertEqual(status.version, "1.0.0")
        XCTAssertTrue(reported.isEmpty, "\(reported.messages)")
    }

    func testNotModifiedKeepsContent() async {
        let reported = Reported()
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": LocalazeResponse(status: 304, etag: "\"1.0.1-ab\""),
        ])
        let runtime = runtimeWith(transport, reported: reported)

        let status = await runtime.update()

        // A success, not a failure. This is the cheap path the ETag exists for.
        XCTAssertEqual(status.outcome, .upToDate)
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        XCTAssertTrue(reported.isEmpty, "\(reported.messages)")
    }

    func testPinnedVersion() async throws {
        let transport = FakeTransport([
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json"))
        ])

        let status = await runtimeWith(transport).update(pinnedVersion: "1.0.1")

        XCTAssertEqual(status.outcome, .applied)
        let url = try XCTUnwrap(transport.urls.first)
        XCTAssertTrue(url.contains("version=1.0.1"), url)
        XCTAssertTrue(url.contains("format=resolved"), url)
        // A pin answers the version question, so that endpoint is not hit.
        XCTAssertFalse(transport.urls.contains { $0.contains("/read/version") })
    }

    func testNothingWrittenBeforeSignaturePasses() async {
        let storage = FakeStorage()
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.2")),
            "/translations": ok(fixture("updates/retyped-1.0.2-ru.json")),
        ])

        let status = await runtimeWith(transport, storage: storage).update()

        XCTAssertEqual(status.outcome, .refusedBySignature)
        XCTAssertEqual(storage.writes, 0, "a refused catalog must leave no trace")
        XCTAssertNil(storage.cache)
    }

    func testOrderIsPolicyVersionDownloadSignaturePersist() async {
        // policy none short-circuits before the transport is touched.
        let first = FakeTransport(["/version": ok(versionBody("1.0.1"))])
        await runtimeWith(first, policy: .none).update()
        XCTAssertTrue(first.urls.isEmpty)

        // A version the policy refuses stops before the catalog is downloaded.
        let second = FakeTransport([
            "/version": ok(versionBody("1.1.0")),
            "/translations": ok(fixture("updates/minor-1.1.0-ru.json")),
        ])
        await runtimeWith(second, policy: .patchOnly).update()

        XCTAssertEqual(second.urls.count, 1)
        XCTAssertTrue(second.urls[0].contains("/read/version"))
    }

    func testAppliedCatalogIsPersisted() async {
        let storage = FakeStorage()
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json")),
        ])

        await runtimeWith(transport, storage: storage).update()

        XCTAssertEqual(storage.writes, 1)
        XCTAssertTrue(storage.cache?.contains("Выйти") ?? false)
    }

    func testPatchChangesWordingWithoutRegenerating() async {
        // The outcome the whole design exists for: a typo fix reaching a
        // running app with no rebuild and no new generated source.
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/patch-1.0.1-ru.json")),
        ])
        let runtime = runtimeWith(transport)

        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        await runtime.update()
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выйти")
        XCTAssertEqual(runtime.version, "1.0.1")
    }

    func testCatalogVersionMustMatch() async {
        // /version offers a patch the policy accepts. The translations endpoint
        // serves a minor instead, as it would if one were published between
        // the two requests.
        let storage = FakeStorage()
        let reported = Reported()
        let transport = FakeTransport([
            "/version": ok(versionBody("1.0.1")),
            "/translations": ok(fixture("updates/minor-1.1.0-ru.json")),
        ])
        let runtime = runtimeWith(transport, storage: storage, reported: reported)

        let status = await runtime.update()

        let catalogUrl = transport.urls.first { $0.contains("/translations/") } ?? ""
        XCTAssertTrue(catalogUrl.hasSuffix("/api/v1/read/translations/ru?format=resolved&version=1.0.1"), catalogUrl)
        XCTAssertEqual(status.outcome, .failed)
        XCTAssertTrue(status.detail?.contains("version 1.1.0, not the 1.0.1") ?? false, status.detail ?? "")
        XCTAssertTrue(reported.mentions("version 1.1.0, not the 1.0.1"), "\(reported.messages)")
        XCTAssertEqual(runtime.version, "1.0.0")
        XCTAssertEqual(runtime.render("settings.title"), "settings.title", "1.1.0's new key is absent")
        XCTAssertEqual(storage.writes, 0, "a refused catalog leaves no trace")

        // A catalog with no version at all is refused the same way.
        transport.responses["/translations"] = ok(
            catalogSaying("unversioned", "1.0.1").replacingOccurrences(of: "\"version\":\"1.0.1\",", with: ""))
        let unversioned = await runtime.update()

        XCTAssertEqual(unversioned.outcome, .failed)
        XCTAssertTrue(unversioned.detail?.contains("has no version, not the 1.0.1") ?? false, unversioned.detail ?? "")
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        XCTAssertEqual(storage.writes, 0)
    }

    func testCrossOriginRedirectRefused() async {
        HostileServer.reset()
        let storage = FakeStorage()
        let reported = Reported()
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "secret-key", baseUrl: "https://away.test", applyImmediately: true,
            onDiagnostic: reported.callback, transport: hostileTransport(), storage: storage))

        let status = await runtime.update()

        XCTAssertEqual(status.outcome, .failed)
        XCTAssertTrue(reported.mentions("another origin"), "\(reported.messages) \(reported.details)")
        XCTAssertFalse(HostileServer.requests.contains { $0.contains("collector.test") },
                       "the other origin never sees the key: \(HostileServer.requests)")
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        XCTAssertEqual(storage.writes, 0)
    }

    func testBodyCapped() async {
        let storage = FakeStorage()
        let reported = Reported()
        let runtime = runtimeFor("ru", config: LocalazeConfig(
            apiKey: "k", baseUrl: "https://big.test", applyImmediately: true,
            onDiagnostic: reported.callback, transport: hostileTransport(), storage: storage))

        let status = await runtime.update()

        XCTAssertEqual(status.outcome, .failed)
        XCTAssertTrue(reported.mentions("larger than 5 MiB"), "\(reported.messages) \(reported.details)")
        XCTAssertEqual(runtime.render("auth.sign_out"), "Выход")
        XCTAssertEqual(storage.writes, 0)
    }
}
