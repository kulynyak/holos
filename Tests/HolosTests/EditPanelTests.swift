import AppKit
import XCTest

@testable import Holos

final class EditPanelTests: XCTestCase {
    @MainActor
    func testFloatingEditorPreservesDraftAndSelectedRules() throws {
        let app = NSApplication.shared
        let editor = EditPanel()
        XCTAssertFalse(editor.focusEditor())
        var results: [EditPanel.Result?] = []
        editor.show("відкрий голос", replacements: { Replacements([]) }, completion: { results.append($0) })
        let panel = try XCTUnwrap(app.windows.first { $0.delegate === editor })
        defer { panel.performClose(nil) }
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.level, .floating)
        let field = try XCTUnwrap(panel.firstResponder as? NSTextView)
        field.string = "відкрий Holos"
        field.didChangeText()
        field.setSelectedRange(NSRange(location: 8, length: 5))
        let buttons = try XCTUnwrap(panel.contentView).subviews.compactMap { $0 as? NSButton }
        try XCTUnwrap(buttons.first { $0.title == "Вибрати все" }).performClick(nil)
        let other = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { other.orderOut(nil) }
        other.makeKeyAndOrderFront(nil)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(editor.focusEditor())
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertTrue(panel.firstResponder === field)
        XCTAssertEqual(field.selectedRange(), NSRange(location: 8, length: 5))
        XCTAssertTrue(results.isEmpty)
        try XCTUnwrap(buttons.first { $0.title == "Вставити" }).performClick(nil)
        XCTAssertEqual(results.count, 1)
        let result = try XCTUnwrap(results.first ?? nil)
        XCTAssertEqual(result.text, "відкрий Holos")
        XCTAssertEqual(result.rules.first?.from, "голос")
        XCTAssertEqual(result.rules.first?.to, "Holos")
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(editor.focusEditor())
    }

    @MainActor
    func testShortcutDoesNotTakeOverCorrectionReview() throws {
        let app = NSApplication.shared
        let editor = EditPanel()
        var cancelled = false
        editor.show("голос", corrected: "Holos", replacements: { Replacements([]) }, completion: { cancelled = $0 == nil })
        let panel = try XCTUnwrap(app.windows.first { $0.delegate === editor })
        XCTAssertFalse(editor.focusEditor())
        panel.performClose(nil)
        XCTAssertTrue(cancelled)
    }
}
