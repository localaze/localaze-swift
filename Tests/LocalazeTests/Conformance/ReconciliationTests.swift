/// Whether this suite still covers every case in `contract/conformance.json`.
///
/// The test names here describe behaviour rather than carry case ids, so
/// nothing ties a case to its test. A case the contract adds would pass
/// unnoticed: this package's CI ran green for a whole contract section, the
/// locale group, that nothing here implemented. This test is what notices.

import Foundation
import XCTest

final class ReconciliationTests: XCTestCase {

    /// The cases per group this suite was last reconciled against: each has a
    /// test in `Conformance/`, or for the generator group in
    /// `LocalazeGeneratorTests` and `LocalazeGoldenTests`.
    ///
    /// `failure.throwing-diagnostic-caught` is counted but has no test of its
    /// own: `LocalazeDiagnostic` is not `throws`, so a throwing diagnostic
    /// cannot be written in Swift (see `Diagnostics.swift`).
    private let reconciled = [
        "rendering": 3,
        "policy": 10,
        "signature": 6,
        "fetch": 9,
        "resolution": 7,
        "failure": 11,
        "config": 4,
        "purity": 4,
        "locale": 4,
        "generator": 21,
    ]

    func testEveryContractCaseIsReconciled() throws {
        // conformance.json sits beside fixtures/, at the contract's root.
        let raw = fixture("../conformance.json").data(using: .utf8)!
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let cases = try XCTUnwrap(decoded["cases"] as? [[String: Any]])

        // "server" cases bind server runtimes only (contract section 14). A
        // device runtime, which this is, implements every other case.
        var counts: [String: Int] = [:]
        for entry in cases where entry["applies"] as? String != "server" {
            counts[entry["group"] as? String ?? "?", default: 0] += 1
        }

        XCTAssertEqual(
            counts, reconciled,
            "contract/conformance.json has changed since this suite was reconciled with it. "
                + "A case added since means implementing it here, with a test, then updating the "
                + "count in `reconciled`.")
    }
}
