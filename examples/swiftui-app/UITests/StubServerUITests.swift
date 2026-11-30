/// The demo on a simulator or device, against the contract's stub server.
///
/// `Tests/LocalazeDemoTests` drive `DemoModel` with a fake transport, so they
/// run anywhere. These drive the app itself, through its own URLSession
/// transport on iOS: what they prove is that the update path works where the
/// app actually runs.
///
/// Needs the stub server and an iOS destination, so `swift test` does not run
/// them. Run them with `scripts/e2e-ios.sh`.

import XCTest

final class StubServerUITests: XCTestCase {
    /// xcodebuild hands the runner every TEST_RUNNER_-prefixed variable, unprefixed.
    private let baseUrl = ProcessInfo.processInfo.environment["LOCALAZE_BASE_URL"]
        ?? "http://localhost:8787"

    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        try await serve("base")
        app = await XCUIApplication()
    }

    override func tearDown() async throws {
        try? await serve("base")
    }

    @MainActor
    func testUpdatesOverTheAirAndRefusesWhatWouldBreakTheBuild() throws {
        app.launchEnvironment["LOCALAZE_BASE_URL"] = baseUrl
        app.launch()

        // Every update fixture is Russian; Azerbaijani always serves the base.
        app.buttons["Русский"].tap()
        expect(rendered("authSignOut"), "Выход", "the bundled 1.0.0 wording")

        check(expecting: "Already up to date")

        // A wording fix: accepted, applied immediately (the demo's setting),
        // and the screen changes without the locale changing.
        offer("patch", explained: "1.0.1", expecting: "Applied 1.0.1")
        expect(rendered("authSignOut"), "Выйти", "the patch's wording")

        // A patch that retypes count. Policy accepts it; the signature refuses
        // it, and the wording stays the applied 1.0.1.
        offer("retyped", explained: "1.0.2", expecting: "Refused by signature")
        expect(rendered("authSignOut"), "Выйти", "unchanged by a refused catalog")

        // A major is refused under every policy.
        offer("major", explained: "2.0.0", expecting: "Refused by policy")
        expect(rendered("authSignOut"), "Выйти", "unchanged by a refused major")

        // Offline: the fetch fails, nothing throws, the screen still renders.
        offer("down", explained: "Every request fails", expecting: "Failed")
        expect(rendered("authSignOut"), "Выйти", "rendered while offline")

        // The plural rule compiled into Localaze.g.swift, on iOS: 11 is "many"
        // in Russian despite ending in 1.
        reveal(app.buttons["11"]).tap()
        expect(rendered("inboxUnread"), "У вас 11 сообщений", "Russian's many")
    }

    // MARK: - Steps

    /// Picks a scenario the way a person does, through the Server section, then
    /// presses Check for update and waits for the outcome.
    @MainActor
    private func offer(_ scenario: String, explained caption: String, expecting outcome: String) {
        reveal(app.buttons["scenario"]).tap()
        app.buttons[scenario].firstMatch.tap()
        // The app's own request to the stub; the caption follows it.
        let explanation = app.staticTexts["scenario.explanation"]
        waitUntil(explanation, "label BEGINSWITH %@", caption)
        check(expecting: outcome)
    }

    @MainActor
    private func check(expecting outcome: String) {
        reveal(app.buttons["checkForUpdate"]).tap()
        waitUntil(reveal(status), "label == %@", outcome)
    }

    /// A Label's identifier lands on its icon and its title; the title is the text.
    @MainActor
    private var status: XCUIElement {
        app.staticTexts.matching(identifier: "status").firstMatch
    }

    @MainActor
    private func rendered(_ accessor: String) -> XCUIElement {
        reveal(app.staticTexts["rendered.\(accessor)"])
    }

    @MainActor
    private func expect(_ element: XCUIElement, _ label: String, _ why: String) {
        waitUntil(element, "label == %@", label, why)
    }

    // MARK: - Helpers

    /// A Form is a lazy list: a row off screen may not exist yet. Scrolls
    /// down, then back up, until the element is on screen.
    @MainActor
    @discardableResult
    private func reveal(_ element: XCUIElement) -> XCUIElement {
        let list = app.collectionViews.firstMatch
        for direction in [true, false] {
            for _ in 0..<6 {
                if element.exists && element.isHittable { return element }
                direction ? list.swipeUp() : list.swipeDown()
            }
        }
        XCTAssertTrue(element.isHittable, "\(element) never came on screen")
        return element
    }

    @MainActor
    private func waitUntil(_ element: XCUIElement, _ format: String, _ value: String,
                           _ why: String = "", timeout: TimeInterval = 15) {
        let predicate = NSPredicate(format: format, value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter().wait(for: [expectation], timeout: timeout)
        XCTAssertEqual(result, .completed,
                       "\(why.isEmpty ? "" : why + ": ")expected \(format.replacingOccurrences(of: "%@", with: "'\(value)'")), "
                       + "found '\(element.exists ? element.label : "no element")'")
    }

    private func serve(_ scenario: String) async throws {
        let url = try XCTUnwrap(URL(string: "\(baseUrl)/control/serve/\(scenario)"))
        let (_, response) = try await URLSession.shared.data(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode
        XCTAssertEqual(code, 200, "The stub server at \(baseUrl) did not switch to \(scenario). Run this through scripts/e2e-ios.sh.")
    }
}
