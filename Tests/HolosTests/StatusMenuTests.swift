import AppKit
import XCTest

@testable import Holos

final class StatusMenuTests: XCTestCase {
    @MainActor
    func testDirectAccessWithoutDictations() {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        let menu = delegate.makeStatusMenu()
        for (title, action) in [("Історія…", "searchHistory"), ("Заміни…", "openReplacements")] {
            let item = menu.item(withTitle: title)
            XCTAssertTrue(item?.target === delegate)
            XCTAssertEqual(item?.action, NSSelectorFromString(action))
            XCTAssertTrue(delegate.responds(to: NSSelectorFromString(action)))
            XCTAssertNil(item?.submenu)
        }
        XCTAssertNotNil(menu.item(withTitle: "Записи")?.submenu)
    }
}
