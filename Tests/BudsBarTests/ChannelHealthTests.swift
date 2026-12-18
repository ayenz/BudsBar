import XCTest

final class ChannelHealthTests: XCTestCase {
    func testTimeoutsDuringInitialReadDoNotCount() {
        var h = ChannelHealth()
        for _ in 0..<10 { XCTAssertFalse(h.readTimedOut()) }
        XCTAssertEqual(h.consecutiveTimeouts, 0)
    }

    func testConsecutiveTimeoutsAfterInitialReadMeanDead() {
        var h = ChannelHealth()
        h.arm()
        for _ in 1..<ChannelHealth.maxConsecutiveTimeouts { XCTAssertFalse(h.readTimedOut()) }
        XCTAssertTrue(h.readTimedOut())
        // Starts over after reporting.
        XCTAssertEqual(h.consecutiveTimeouts, 0)
    }

    func testFrameResetsTheCount() {
        var h = ChannelHealth()
        h.arm()
        XCTAssertFalse(h.readTimedOut())
        XCTAssertFalse(h.readTimedOut())
        h.frameReceived()
        XCTAssertFalse(h.readTimedOut())
        XCTAssertFalse(h.readTimedOut())
        XCTAssertTrue(h.readTimedOut())
    }

    func testResetDisarms() {
        var h = ChannelHealth()
        h.arm()
        XCTAssertFalse(h.readTimedOut())
        h.reset()
        XCTAssertFalse(h.armed)
        for _ in 0..<5 { XCTAssertFalse(h.readTimedOut()) }
    }
}
