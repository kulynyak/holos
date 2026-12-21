import XCTest

@testable import Holos

final class OverlayTests: XCTestCase {
    func testQuietAndTimer() {
        let model = OverlayModel()
        model.set(.recording, at: 10)
        XCTAssertFalse(model.quiet(at: 12))
        XCTAssertTrue(model.quiet(at: 13))
        model.push(rms: 0.03, at: 14)
        model.set(.handsFree, at: 15)
        XCTAssertFalse(model.quiet(at: 16))
        XCTAssertEqual(model.seconds(at: 16), 6)
        model.set(.transcribing, at: 17)
        XCTAssertEqual(model.seconds(at: 30), 7)
    }

    func testPlacementAcrossDisplays() {
        let size = CGSize(width: 328, height: 86)
        for area in [CGRect(x: 0, y: 60, width: 1280, height: 720), CGRect(x: -1440, y: -300, width: 1440, height: 900)] {
            for x in [area.minX, area.midX, area.maxX] {
                for y in [area.minY, area.midY, area.maxY - 20] {
                    let caret = CGRect(x: x, y: y, width: 0, height: 20)
                    let origin = OverlayController.origin(near: caret, size: size, in: area)
                    let frame = CGRect(origin: origin, size: size)
                    XCTAssertTrue(area.contains(frame))
                    XCTAssertTrue(frame.maxY < caret.minY || frame.minY > caret.maxY)
                    XCTAssertLessThanOrEqual(min(abs(frame.maxY - caret.minY), abs(frame.minY - caret.maxY)), 12)
                }
            }
        }
    }
}
