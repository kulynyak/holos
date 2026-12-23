import AppKit
import XCTest

@testable import Holos

final class HistoryPanelTests: XCTestCase {
    @MainActor
    func testHistoryTakesKeyboardFocusWithoutActivatingApplication() throws {
        let app = NSApplication.shared
        guard let original = NSWorkspace.shared.frontmostApplication,
              original != NSRunningApplication.current else {
            throw XCTSkip("Потрібна інша активна програма на робочому столі.")
        }
        let history = HistoryPanel()
        var closed = false
        history.show(["Тест"]) { text, insert in
            XCTAssertNil(text)
            XCTAssertFalse(insert)
            closed = true
        }
        defer { history.close(nil) }
        let panel = try XCTUnwrap(app.windows.first { $0.delegate === history })
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.hidesOnDeactivate)
        let deadline = Date().addingTimeInterval(1)
        while (!panel.isKeyWindow || !(panel.firstResponder is NSTextView)) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertTrue(panel.firstResponder is NSTextView)
        // Даємо системі час повідомити про можливу зміну активної програми.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication, original)
        panel.performClose(nil)
        XCTAssertTrue(closed)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication, original)
    }
}
