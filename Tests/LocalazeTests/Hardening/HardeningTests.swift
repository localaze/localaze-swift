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
}
