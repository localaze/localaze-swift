/// Conformance group: locale. Contract section 13.
///
/// Driven by the shared `locale-matching.json`, so every SDK asserts against
/// the identical rows. `locale.accept-language` binds server runtimes only and
/// is not implemented here.

import Foundation
import XCTest

import Localaze

private struct Row: Decodable {
    let preferred: [String]
    let expect: String
    let why: String
}

private struct Table: Decodable {
    let supported: [String]
    let fallback: String
    let rows: [Row]
    let map: [String: String]?
    let reportedOnce: [String]?
}

private struct Tables: Decodable {
    let matching: Table
    let aliases: Table
}

final class LocaleTests: XCTestCase {

    private let tables = try! JSONDecoder().decode(
        Tables.self, from: fixture("locale-matching.json").data(using: .utf8)!)

    func testMatching() {
        let table = tables.matching
        XCTAssertFalse(table.rows.isEmpty, "a dropped table would hollow out this test")

        for row in table.rows {
            XCTAssertEqual(
                matchLocale(row.preferred, supported: table.supported, fallback: table.fallback),
                row.expect,
                "\(row.preferred): \(row.why)")
        }
    }

    func testAliases() throws {
        let table = tables.aliases
        let match = makeLocaleMatcher(
            supported: table.supported, fallback: table.fallback, aliases: try XCTUnwrap(table.map))
        XCTAssertFalse(table.rows.isEmpty, "a dropped table would hollow out this test")

        for row in table.rows {
            XCTAssertEqual(match(row.preferred), row.expect, "\(row.preferred): \(row.why)")
            // The one-call form chooses the same.
            XCTAssertEqual(
                matchLocale(row.preferred, supported: table.supported, fallback: table.fallback,
                            aliases: try XCTUnwrap(table.map)),
                row.expect,
                "\(row.preferred): \(row.why)")
        }
    }

    func testAliasToNothingReported() throws {
        let table = tables.aliases
        let reportedOnce = try XCTUnwrap(table.reportedOnce)
        let reported = Reported()
        let match = makeLocaleMatcher(
            supported: table.supported, fallback: table.fallback,
            aliases: try XCTUnwrap(table.map), onDiagnostic: reported.callback)

        for _ in 0..<5 {
            XCTAssertEqual(match(["KLINGON", "ru"]), "ru")
        }

        // Reported when the matcher is made, not on every match.
        XCTAssertEqual(reported.messages.count, reportedOnce.count, "\(reported.messages)")
        for name in reportedOnce {
            XCTAssertTrue(reported.mentions(name), "\(name) not named in \(reported.messages)")
        }
    }

    func testNeverThrows() {
        // Swift has no counterpart to the other SDKs' throwing diagnostic:
        // `LocalazeDiagnostic` is not `throws`. What is left to prove is that no
        // input traps, and that each one passes to the fallback.
        let table = tables.matching
        let odd: [[String]] = [
            [], [""], ["   "], ["\t\n"], ["-"], ["_"], ["-ru"], ["ру"], ["🙂"], ["\u{0}"],
            ["e\u{301}"], ["İ"], [String(repeating: "x", count: 10_000)],
            [String(repeating: "-", count: 10_000)], [String(repeating: " ", count: 10_000)],
        ]

        for preferred in odd {
            XCTAssertEqual(
                matchLocale(preferred, supported: table.supported, fallback: table.fallback),
                table.fallback,
                "\(preferred.map { $0.prefix(20) })")
        }

        // A long tag still has a language, and a tag that matches nothing
        // passes to the next.
        XCTAssertEqual(
            matchLocale(["ru-" + String(repeating: "x", count: 10_000)],
                        supported: table.supported, fallback: table.fallback),
            "ru")
        XCTAssertEqual(
            matchLocale(["🙂", "   ", "ru"], supported: table.supported, fallback: table.fallback), "ru")

        // Nothing supported, and odd aliases, are not errors either.
        XCTAssertEqual(matchLocale(["ru"], supported: [], fallback: "az"), "az")
        let reported = Reported()
        let match = makeLocaleMatcher(
            supported: table.supported, fallback: table.fallback,
            aliases: ["": "", "🙂": "🙂", "KLINGON": "tlh", String(repeating: "x", count: 10_000): "ru"],
            onDiagnostic: reported.callback)
        XCTAssertEqual(match(["de"]), table.fallback)
        XCTAssertEqual(reported.messages.count, 3, "\(reported.messages)")
    }
}
