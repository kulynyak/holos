import XCTest

@testable import Holos

final class BilingualTests: XCTestCase {
    func testPinnedModeAndAlphabet() throws {
        XCTAssertEqual(DictationLanguage.pinned.filter { $0.code == "uk-en" }.count, 1)
        let bias = try XCTUnwrap(LanguageBias(language: "uk-en"))
        for piece in ["▁Ґанок", "обʼєкт", "GitHub", "C++", "2026", "—"] {
            XCTAssertNotNil(bias.score(piece, logit: 0), piece)
        }
        for piece in ["ы", "Ё", "ъ", "Э", "č", "ł", "ż", "їшä", "汉", "α"] {
            XCTAssertNil(bias.score(piece, logit: 0), piece)
        }
        XCTAssertNotNil(LanguageBias(language: "uk")?.score("ł", logit: 0))
    }

    func testMixedSpeechAndRetry() {
        let policy = Bilingual(prompt: "GitHub, Ronin, PhpStorm")
        for phrase in [
            "Зроби commit і перевір pull request", "GitHub Ronin PhpStorm", "Please run the tests",
            "Перевір останні зміни у програмі.", "OpenAI", "",
        ] {
            XCTAssertEqual(
                policy.resolve(phrase) {
                    XCTFail(phrase)
                    return ""
                }, phrase)
        }
        for phrase in [
            "Dzień dobry", "Dziein dobry, jak sie dzisiaj masz?", "добрый день", "Příliš", "можно", "как у вас дела сегодня",
            "prosze bardzo jak sie dzisiaj masz", "z\u{307}",
        ] {
            XCTAssertTrue(policy.needsReview(phrase), phrase)
            XCTAssertEqual(policy.resolve(phrase) { "Можна" }, "Можна")
            XCTAssertEqual(policy.resolve(phrase) { "" }, phrase)
            XCTAssertEqual(policy.resolve(phrase) { "ещё" }, phrase)
        }
    }
}
