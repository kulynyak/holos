import XCTest

@testable import Holos

final class OptionsTests: XCTestCase {
    func testSearch() {
        let items = ["Відкрийте файл", "Новий запис", "Файл"]
        XCTAssertEqual(DictationHistory.matches(items, query: " ФАЙЛ "), [items[0], items[2]])
        XCTAssertEqual(DictationHistory.matches(items, query: "  "), items)
        XCTAssertTrue(DictationHistory.matches(items, query: "немає").isEmpty)
    }

    func testCommands() {
        XCTAssertEqual(
            VoiceCommands.process("Ми перевіряємо диктування українською мовою, голос, новий абзац. Сьогодні гарна погода."),
            "Ми перевіряємо диктування українською мовою.\n\nСьогодні гарна погода.")
        XCTAssertEqual(VoiceCommands.process("Перший. Голос, новий абзац. Другий."), "Перший.\n\nДругий.")
        XCTAssertEqual(VoiceCommands.process("Два три голос видали останнє слово чотири"), "Два чотири")
        XCTAssertEqual(VoiceCommands.process("Помилка. Голос, скасувати!"), "")
        XCTAssertEqual(VoiceCommands.process("Голос видали останнє слово"), "")
        XCTAssertEqual(VoiceCommands.process("Скажи новий абзац або скасувати"), "Скажи новий абзац або скасувати")
    }

    func testSpanTracksLengthWithoutReadingWholeDocument() throws {
        let span = try XCTUnwrap(InsertionSpan(count: 15, location: 4, length: 3))
        XCTAssertEqual(span.correctedLength(count: 20), 8)
        XCTAssertNil(span.correctedLength(count: 8))
        XCTAssertNil(span.correctedLength(count: 9000))
        XCTAssertNil(InsertionSpan(count: 8, location: -1, length: 1))
        XCTAssertNil(InsertionSpan(count: 8, location: 3, length: Int.max))
    }

    func testLearningCapitalizationAndPhrase() {
        let changes = EditPanel.wordChanges(from: "використовую github та пі ейч пі", to: "використовую GitHub та PHP")
        XCTAssertEqual(changes.map(\.from), ["github", "пі ейч пі"])
        XCTAssertEqual(changes.map(\.to), ["GitHub", "PHP"])
        XCTAssertTrue(EditPanel.wordChanges(from: "так", to: "так!").isEmpty)
    }

    func testRepeatedEdits() {
        var memory = CorrectionMemory()
        let changes = EditPanel.wordChanges(from: "відкрити страйп", to: "відкрити Stripe")
        XCTAssertFalse(memory.repeated("страйп", "Stripe"))
        memory.remember(changes)
        XCTAssertTrue(memory.repeated("страйп", "Stripe"))
        XCTAssertFalse(memory.repeated("страйп", "Skype"))
    }

    func testFormatting() {
        let profile = AppProfile(removeFinalPeriod: true)
        XCTAssertEqual(profile.format("Готово."), "Готово")
        XCTAssertEqual(profile.format("Що?"), "Що?")
        XCTAssertEqual(profile.format("Так..."), "Так...")
    }
}
