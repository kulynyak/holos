import AppKit
import XCTest

@testable import Holos

final class SettingsWindowTests: XCTestCase {
    @MainActor
    func testSettingsCanResizeInBothDirections() throws {
        _ = NSApplication.shared
        let controller = SettingsWindowController()
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertLessThan(window.contentMinSize.width, 520)
        XCTAssertLessThan(window.contentMinSize.height, 500)
    }

    @MainActor
    func testBoundsIncludeToolbarAndRespectSecondaryDisplay() {
        let area = NSRect(x: -1280, y: 24, width: 1280, height: 670)
        let frame = NSRect(x: -1500, y: -40, width: 700, height: 900)
        XCTAssertEqual(
            SettingsWindowController.bounded(frame, in: area),
            NSRect(x: -1280, y: 24, width: 700, height: 670))
        let wide = NSRect(x: 3000, y: 50, width: 2000, height: 450)
        XCTAssertEqual(
            SettingsWindowController.bounded(wide, in: area),
            NSRect(x: -1280, y: 50, width: 1280, height: 450))
    }

    @MainActor
    func testRestoresManualFrameWhenRecreated() throws {
        _ = NSApplication.shared
        let suite = "HolosTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = SettingsWindowController(defaults: defaults)
        first.restoreFrame()
        let window = try XCTUnwrap(first.window)
        guard let area = window.screen?.visibleFrame else { throw XCTSkip("Потрібен екран.") }
        let frame = NSRect(x: area.minX + 25, y: area.minY + 20, width: 610, height: 510)
        window.delegate?.windowWillStartLiveResize?(Notification(name: NSWindow.willStartLiveResizeNotification))
        var wider = window.frame
        wider.size.width += 20
        window.setFrame(wider, display: false)
        first.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
        XCTAssertNil(defaults.object(forKey: "settingsWindowPreferredHeight"))
        window.delegate?.windowWillStartLiveResize?(Notification(name: NSWindow.willStartLiveResizeNotification))
        window.setFrame(frame, display: false)
        first.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
        let second = SettingsWindowController(defaults: defaults)
        second.restoreFrame()
        XCTAssertEqual(second.window?.frame, frame)
    }
}
