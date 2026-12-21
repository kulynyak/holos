import XCTest

@testable import Holos

final class DictationTests: XCTestCase {
    func testTriggerOptionDoesNotRequestEditing() {
        let monitor = HotkeyMonitor()
        XCTAssertTrue(monitor.editModifierHeld(.init(rawValue: 0x80060)))
        XCTAssertFalse(monitor.editModifierHeld(.init(rawValue: 0x80040)))
        monitor.key = .rightCommand
        XCTAssertTrue(monitor.editModifierHeld(.init(rawValue: 0x80040)))
        XCTAssertFalse(monitor.editModifierHeld([]))
    }

    func testUnmatchedDeletionPreservesCaseAndSpacing() {
        let rules = Replacements(Replacements.parse("ну >\nмак > macOS"))
        XCTAssertEqual(rules.apply(to: "Мак  працює"), "macOS  працює")
        XCTAssertEqual(rules.apply(to: "Ну, відкрий, ну, файл."), "Відкрий, файл.")
    }

    func testApostropheInsideWord() {
        let rules = Replacements(Replacements.parse("ять > X\nп > Y"))
        for word in ["п'ять", "п’ять", "пʼять"] {
            XCTAssertEqual(rules.apply(to: word), word)
        }
        XCTAssertEqual(rules.apply(to: "«ять»"), "«X»")
    }

    func testEmptyReplacementDoesNotInsertSpaces() {
        let removed = Replacements(Replacements.parse("ну >")).apply(to: "Ну.")
        XCTAssertEqual(TextInserter.prepared(removed, around: nil), "")
        XCTAssertEqual(TextInserter.prepared(removed, around: .init(before: "а", after: "б")), "")
    }

    func testClearingHistoryAlsoForgetsOriginal() {
        var history = DictationHistory()
        for i in 1...31 { history.recognized("оригінал", text: String(i)) }
        XCTAssertEqual(history.items, (2...31).reversed().map(String.init))
        history.clear()
        history.correct("запізніле виправлення")
        XCTAssertNil(history.raw)
        XCTAssertTrue(history.items.isEmpty)
    }

    func testRecoveringFilteredPhraseKeepsPreviousRecord() {
        var history = DictationHistory()
        history.recognized("перший", text: "перший")
        history.recognized("ну", text: "")
        history.correct("другий")
        history.correct("уточнений")
        XCTAssertEqual(history.items, ["уточнений", "перший"])
    }

    func testJournalChangesRevokePendingAudioAndCorrections() {
        var session = Journal.Session()
        session.configure(enabled: true, path: "/a")
        session.beginRecording()
        XCTAssertNotNil(session.entryID(at: Date(), hasText: true))
        XCTAssertNotNil(session.lastID)
        session.configure(enabled: false, path: "/a")
        session.configure(enabled: true, path: "/a")
        XCTAssertNil(session.recordingDirectory)
        XCTAssertNil(session.lastID)
        session.beginRecording()
        XCTAssertEqual(session.recordingDirectory?.path, "/a")
        session.configure(enabled: true, path: "/b")
        XCTAssertNil(session.entryID(at: Date(), hasText: true))
        XCTAssertNil(session.lastID)
        XCTAssertNil(session.recordingDirectory)
    }
}
