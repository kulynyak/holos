import XCTest

@testable import Holos

final class ReplacementFileTests: XCTestCase {
    func testExchangePreservesOrderAndRemovalWithoutInternalIDs() throws {
        let rules = [ReplacementRule(from: "слово*", to: "Word"), ReplacementRule(from: "ну", to: "")]
        let data = try ReplacementFile.encode(rules)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"id\""))
        let restored = try ReplacementFile.decode(data)
        XCTAssertEqual(restored.map(\.from), rules.map(\.from))
        XCTAssertEqual(restored.map(\.to), rules.map(\.to))
        XCTAssertNotEqual(restored.first?.id, rules.first?.id)
    }

    func testAppendPreservesLocalRulesAndFirstNewSpelling() throws {
        let current = [ReplacementRule(from: "Голос", to: "Holos")]
        let data = Data(#"[{"from":" голос ","to":"Other"},{"from":"тест","to":"Test"},{"from":"ТЕСТ","to":"Repeat"}]"#.utf8)
        let incoming = try ReplacementFile.decode(data)
        let merged = current + ReplacementFile.additions(incoming, to: current)
        XCTAssertEqual(merged.map(\.to), ["Holos", "Test"])
        XCTAssertEqual(merged.first?.id, current.first?.id)
        XCTAssertTrue(ReplacementFile.additions(incoming, to: merged).isEmpty)
    }

    func testRejectsInvalidOrEmptyFileAsAWhole() {
        XCTAssertThrowsError(try ReplacementFile.encode([]))
        XCTAssertThrowsError(try ReplacementFile.encode([ReplacementRule(from: "", to: "draft")]))
        for value in [
            "{", "[]", "[{}]", #"[{"from":"a","to":"b"},{"from":"*","to":""}]"#,
            #"[{"from":"  ","to":"x"}]"#, #"[{"from":"a","to":1}]"#, #"[{"from":"a","to":"","extra":1}]"#,
        ] {
            XCTAssertThrowsError(try ReplacementFile.decode(Data(value.utf8)), value)
        }
    }
}
