/// Findings of the security scan of 2026-12-01 that are Swift's own.
///
/// The ones the contract took up are conformance cases now, in `Conformance/`,
/// each in a test named after its id.

import XCTest

@testable import Localaze

final class HardeningTests: XCTestCase {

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
