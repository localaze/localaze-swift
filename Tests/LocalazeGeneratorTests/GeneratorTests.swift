/// The generator against the shared fixture project.
///
/// See `contract/generator-contract.md` §9 and the `generator` group of
/// `contract/conformance.json`.

import Foundation
@testable import LocalazeGenerator
import XCTest

let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // LocalazeGeneratorTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // the package root

let fixtures = packageRoot.appendingPathComponent("contract/fixtures")
let goldenPath = packageRoot.appendingPathComponent("Tests/LocalazeGoldenTests/Localaze.g.swift")

func fixture(_ path: String) -> String {
    try! String(contentsOf: fixtures.appendingPathComponent(path), encoding: .utf8)
}

func json(_ text: String) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
}

func text(_ object: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

func catalogs() -> [String: String] {
    ["az": fixture("catalogs/az.json"), "ru": fixture("catalogs/ru.json")]
}

func planFixture(manifest: [String: Any]? = nil, catalogs given: [String: String]? = nil,
         allowGaps: Bool = false) -> PlanResult {
    plan(manifest: text(manifest ?? json(fixture("manifest.json"))),
         catalogs: given ?? catalogs(), allowGaps: allowGaps)
}

/// The fixture manifest with one more key.
func withKey(_ entry: [String: Any]) -> [String: Any] {
    var manifest = json(fixture("manifest.json"))
    manifest["keys"] = (manifest["keys"] as! [Any]) + [entry]
    return manifest
}

/// A catalog with `key` added to its messages.
func catalog(_ language: String, adding key: String, _ message: [String: Any]) -> String {
    var catalog = json(fixture("catalogs/\(language).json"))
    var messages = catalog["messages"] as! [String: Any]
    messages[key] = message
    catalog["messages"] = messages
    return text(catalog)
}

let simple: [String: Any] = [
    "selectors": [String](), "params": [Any](), "variants": ["*": [["text": "x"]]],
]

final class GeneratorTests: XCTestCase {
    func testGolden() throws {
        let result = planFixture()
        XCTAssertEqual(result.problems, [])
        let source = emitSwift(try XCTUnwrap(result.plan))

        // UPDATE_GOLDEN=1 rewrites the file. The diff is then reviewed like
        // any other change, which is the point of a golden.
        if ProcessInfo.processInfo.environment["UPDATE_GOLDEN"] == "1" {
            try source.write(to: goldenPath, atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(source, try String(contentsOf: goldenPath, encoding: .utf8))
    }

    func testSameInputSameOutput() {
        XCTAssertEqual(emitSwift(planFixture().plan!), emitSwift(planFixture().plan!))
    }

    func testCatalogsAreCarriedByteForByte() {
        let planned = planFixture().plan!
        XCTAssertEqual(planned.catalogs, catalogs())
        XCTAssertEqual(planned.languages, ["az", "ru"])
    }

    func testMissingCatalog() {
        let result = planFixture(catalogs: ["az": fixture("catalogs/az.json")])
        XCTAssertNil(result.plan)
        XCTAssertTrue(result.problems.contains("No catalog for language \"ru\"."))
    }

    func testMissingKeyFails() {
        var ru = json(fixture("catalogs/ru.json"))
        var messages = ru["messages"] as! [String: Any]
        messages["auth.sign_out"] = nil
        ru["messages"] = messages
        let result = planFixture(catalogs: ["az": fixture("catalogs/az.json"), "ru": text(ru)])

        XCTAssertNil(result.plan)
        XCTAssertTrue(result.problems.contains("auth.sign_out is missing in ru."))
    }

    func testAllowGapsWarns() {
        var ru = json(fixture("catalogs/ru.json"))
        var messages = ru["messages"] as! [String: Any]
        messages["auth.sign_out"] = nil
        ru["messages"] = messages
        let result = planFixture(catalogs: ["az": fixture("catalogs/az.json"), "ru": text(ru)], allowGaps: true)

        XCTAssertNotNil(result.plan)
        XCTAssertEqual(result.warnings, ["auth.sign_out is missing in ru."])
    }

    func testVersionMismatch() {
        var ru = json(fixture("catalogs/ru.json"))
        ru["version"] = "1.0.1"
        let result = planFixture(catalogs: ["az": fixture("catalogs/az.json"), "ru": text(ru)])

        XCTAssertNil(result.plan)
        XCTAssertTrue(result.problems.contains(
            "The \"ru\" catalog is version 1.0.1, but the manifest is 1.0.0."))
    }

    func testUnsupportedOperand() {
        var manifest = json(fixture("manifest.json"))
        var rules = manifest["pluralRules"] as! [String: Any]
        rules["ru"] = ["one": "f == 1"]
        manifest["pluralRules"] = rules
        let result = planFixture(manifest: manifest)

        XCTAssertNil(result.plan)
        XCTAssertEqual(result.problems.count, 1)
        XCTAssertTrue(result.problems[0].contains("uses f"))
    }

    func testUnrecognisedRule() {
        var manifest = json(fixture("manifest.json"))
        var rules = manifest["pluralRules"] as! [String: Any]
        rules["ru"] = ["one": "n == 1; exit(0)"]
        manifest["pluralRules"] = rules
        let result = planFixture(manifest: manifest)

        XCTAssertNil(result.plan)
        XCTAssertTrue(result.problems[0].contains("exit"))
    }

    func testAccessorCollision() {
        var manifest = json(fixture("manifest.json"))
        manifest["keys"] = [
            ["key": "a.b_c", "params": [Any](), "selects": false],
            ["key": "a_b.c", "params": [Any](), "selects": false],
        ]
        let result = planFixture(manifest: manifest, catalogs: [
            "az": catalog("az", adding: "a_b.c", simple),
            "ru": catalog("ru", adding: "a_b.c", simple),
        ], allowGaps: true)

        XCTAssertNil(result.plan)
        XCTAssertTrue(result.problems.contains(
            "Keys \"a.b_c\" and \"a_b.c\" both generate the accessor \"aBC\"."))
    }

    func testReservedMember() {
        let result = planFixture(
            manifest: withKey(["key": "runtime", "params": [Any](), "selects": false]),
            catalogs: [
                "az": catalog("az", adding: "runtime", simple),
                "ru": catalog("ru", adding: "runtime", simple),
            ])

        XCTAssertNil(result.plan)
        XCTAssertTrue(result.problems[0].contains("\"runtime\", which is reserved"))
    }

    func testNonNumberSelector() {
        let message: [String: Any] = [
            "selectors": ["who"], "params": [["name": "who", "type": "STRING"]],
            "variants": ["*": [["var": "who", "type": "STRING"]]],
        ]
        let result = planFixture(
            manifest: withKey(["key": "greeting", "params": [["name": "who", "type": "STRING"]], "selects": true]),
            catalogs: [
                "az": catalog("az", adding: "greeting", message),
                "ru": catalog("ru", adding: "greeting", message),
            ])

        XCTAssertNil(result.plan)
        XCTAssertTrue(result.problems[0].contains("selects on $who, a STRING"))
    }

    func testAllProblemsReported() {
        var manifest = json(fixture("manifest.json"))
        var rules = manifest["pluralRules"] as! [String: Any]
        rules["ru"] = ["one": "t == 1"]
        manifest["pluralRules"] = rules
        let result = planFixture(manifest: manifest, catalogs: ["az": fixture("catalogs/az.json")])

        XCTAssertEqual(result.problems.count, 2)
    }

    func testReservedSwiftWordIsBackticked() {
        let message: [String: Any] = [
            "selectors": [String](), "params": [["name": "in", "type": "STRING"]],
            "variants": ["*": [["var": "in", "type": "STRING"]]],
        ]
        let result = planFixture(
            manifest: withKey(["key": "default", "params": [["name": "in", "type": "STRING"]], "selects": false]),
            catalogs: [
                "az": catalog("az", adding: "default", message),
                "ru": catalog("ru", adding: "default", message),
            ])

        let source = emitSwift(result.plan!)
        XCTAssertTrue(source.contains("public func `default`(`in`: String) -> String {"))
        XCTAssertTrue(source.contains("args: [\"in\": `in`]"))
    }

    func testFloatingPointModuloIsRewritten() {
        XCTAssertEqual(swiftCondition("(n % 10) == 1 && (n % 100) != 11"),
                       "n.truncatingRemainder(dividingBy: 10) == 1 && n.truncatingRemainder(dividingBy: 100) != 11")
        XCTAssertEqual(swiftCondition("(i % 10) == 1"), "(i % 10) == 1")
    }

    // MARK: - Security: what a hostile or intercepted server could send

    func testALanguageThatIsAPathFails() {
        var manifest = json(fixture("manifest.json"))
        manifest["languages"] = ["az", "ru", "../../Package"]
        var given = catalogs()
        given["../../Package"] = fixture("catalogs/ru.json")
        let result = planFixture(manifest: manifest, catalogs: given)
        XCTAssertNil(result.plan)
        XCTAssertEqual(result.problems.count, 1, "\(result.problems)")
        XCTAssertTrue(result.problems[0].hasPrefix("Language \"../../Package\" does not match"), result.problems[0])
    }

    func testBadLanguage() {
        for bad in ["pt_BR", "EN"] {
            var manifest = json(fixture("manifest.json"))
            manifest["languages"] = ["az", "ru", bad]
            var given = catalogs()
            given[bad] = fixture("catalogs/ru.json")
            let result = planFixture(manifest: manifest, catalogs: given)
            XCTAssertNil(result.plan)
            XCTAssertEqual(result.problems.count, 1, "\(result.problems)")
            XCTAssertTrue(
                result.problems[0].hasPrefix("Language \"\(bad)\" does not match ^[a-z]{2}(-[A-Za-z0-9]{2,8})*$"),
                result.problems[0])
        }

        for good in ["az", "ru", "pt-BR", "zh-Hant-TW", "sr-Latn"] {
            XCTAssertTrue(isLanguageTag(good), good)
        }
        for bad in ["", "a", "AZ", "eng", "az_AZ", "az-", "az-x", "../az", "az/..", "az.json",
                    "az\n", "az-\u{202E}ru", "az-ä1", "az-123456789"] {
            XCTAssertFalse(isLanguageTag(bad), bad)
        }
    }

    func testSourceLanguageMissing() {
        var manifest = json(fixture("manifest.json"))
        manifest["sourceLanguage"] = "en"
        let result = planFixture(manifest: manifest)
        XCTAssertNil(result.plan)
        XCTAssertEqual(result.problems, ["The source language \"en\" is not one of the manifest's languages."])
    }

    func testACatalogPathOutsideTheAssetsIsRefused() {
        XCTAssertEqual(catalogPath(assets: "/tmp/app/localaze", language: "az"), "/tmp/app/localaze/az.json")
        XCTAssertEqual(catalogPath(assets: "/tmp/app/./localaze/", language: "ru"), "/tmp/app/localaze/ru.json")
        XCTAssertNil(catalogPath(assets: "/tmp/app/localaze", language: "../escaped"))
        XCTAssertNil(catalogPath(assets: "/tmp/app/localaze", language: "nested/az"))
        XCTAssertNil(catalogPath(assets: "/tmp/app/localaze", language: "../../../etc/passwd"))
    }

    func testResolverNamesKeepOnlyLettersAndDigits() {
        XCTAssertEqual(resolverName("pt-BR"), "_pluralPtBr")
        XCTAssertEqual(resolverName("sr-Latn-RS"), "_pluralSrLatnRs")
        XCTAssertEqual(resolverName("a$b-c\"d"), "_pluralAbCd")
    }

    func testBidiEscaped() throws {
        let hidden = "x\u{202E}y\u{2066}z\u{200B}w\u{200F}"
        XCTAssertEqual(literal(hidden), "\"x\\u{202e}y\\u{2066}z\\u{200b}w\\u{200f}\"")
        XCTAssertEqual(comment(hidden), "xyzw")
        for value in Array(0x202A...0x202E) + Array(0x2066...0x2069) + Array(0x200B...0x200F) {
            XCTAssertTrue(isInvisible(Unicode.Scalar(UInt32(value))!), String(value, radix: 16))
        }
        XCTAssertFalse(isInvisible("\u{200A}"))
        XCTAssertFalse(isInvisible("\u{2070}"))

        let message: [String: Any] = [
            "selectors": [String](), "params": [Any](), "variants": ["*": [["text": hidden]]],
        ]
        let result = planFixture(
            manifest: withKey(["key": "bidi.trap", "params": [Any](), "selects": false]),
            catalogs: ["az": catalog("az", adding: "bidi.trap", message),
                       "ru": catalog("ru", adding: "bidi.trap", message)])
        let source = emitSwift(try XCTUnwrap(result.plan))
        XCTAssertFalse(source.unicodeScalars.contains(where: isInvisible), "no invisible character reaches the source")
        XCTAssertTrue(source.contains("    /// `xyzw`"), source)
    }

    func testTheKeyOptionWinsOverTheEnvironment() {
        XCTAssertEqual(resolveKey(option: "option", environment: "environment"), "option")
        XCTAssertEqual(resolveKey(option: nil, environment: "environment"), "environment")
        XCTAssertEqual(resolveKey(option: "", environment: "environment"), "environment")
        XCTAssertNil(resolveKey(option: nil, environment: ""))
        XCTAssertNil(resolveKey(option: nil, environment: nil))
    }

    func testTheBaseUrlRuleMatchesTheRuntimes() {
        for good in ["https://localaze.com", "http://localhost:8787", "http://127.0.0.1:9",
                     "http://[::1]", "http://10.0.2.2:8787"] {
            XCTAssertNil(baseUrlProblem(good), good)
        }
        for bad in ["http://localaze.com", "http://10.0.2.3", "ftp://localaze.com", "localaze.com", ""] {
            XCTAssertNotNil(baseUrlProblem(bad), bad)
        }
    }
}
