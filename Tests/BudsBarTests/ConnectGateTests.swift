import XCTest

final class ConnectGateTests: XCTestCase {
    private func gate() -> ConnectGate {
        var g = ConnectGate()
        g.settleDelay = 1.5
        g.audioTimeout = 15
        return g
    }

    func testStartsClosed() {
        let g = gate()
        XCTAssertEqual(g.phase, .linkDown)
        XCTAssertFalse(g.isOpen)
        XCTAssertNil(g.nextDeadline)
    }

    func testAlreadyUpWithAudioOpensImmediately() {
        var g = gate()
        g.linkUp(at: 100, audioPresent: true, isEvent: false)
        XCTAssertTrue(g.isOpen)
        XCTAssertEqual(g.openReason, .alreadyUp)
        XCTAssertNil(g.nextDeadline)
    }

    func testAlreadyUpWithoutAudioWaits() {
        var g = gate()
        g.linkUp(at: 100, audioPresent: false, isEvent: false)
        XCTAssertFalse(g.isOpen)
        XCTAssertTrue(g.isWaitingForAudio)
        XCTAssertEqual(g.nextDeadline, 115)
    }

    func testConnectEventWaitsForAudioThenSettles() {
        var g = gate()
        g.linkUp(at: 100, audioPresent: false, isEvent: true)
        XCTAssertEqual(g.phase, .waitingForAudio(since: 100))
        XCTAssertFalse(g.advance(to: 104))
        XCTAssertFalse(g.isOpen)

        XCTAssertTrue(g.audioAppeared(at: 104.2))
        XCTAssertEqual(g.phase, .settling(until: 105.7))
        XCTAssertEqual(g.nextDeadline, 105.7)
        XCTAssertFalse(g.advance(to: 105.6))
        XCTAssertFalse(g.isOpen)

        XCTAssertTrue(g.advance(to: 105.7))
        XCTAssertTrue(g.isOpen)
        XCTAssertEqual(g.openReason, .audioSettled)
        XCTAssertEqual(g.elapsedMilliseconds(at: 105.7), 5700)
    }

    func testConnectEventWithAudioAlreadyPresentStillSettles() {
        var g = gate()
        g.linkUp(at: 100, audioPresent: true, isEvent: true)
        XCTAssertEqual(g.phase, .settling(until: 101.5))
        XCTAssertFalse(g.isOpen)
        XCTAssertTrue(g.advance(to: 101.5))
        XCTAssertEqual(g.openReason, .audioSettled)
    }

    func testAudioTimeoutOpensAnyway() {
        var g = gate()
        g.linkUp(at: 100, audioPresent: false, isEvent: true)
        XCTAssertFalse(g.advance(to: 114.9))
        XCTAssertTrue(g.advance(to: 115))
        XCTAssertTrue(g.isOpen)
        XCTAssertEqual(g.openReason, .audioTimeout)
    }

    func testAudioAppearingTwiceDoesNotRestartSettle() {
        var g = gate()
        g.linkUp(at: 100, audioPresent: false, isEvent: true)
        XCTAssertTrue(g.audioAppeared(at: 102))
        XCTAssertFalse(g.audioAppeared(at: 103))
        XCTAssertEqual(g.phase, .settling(until: 103.5))
    }

    func testAudioIgnoredWhileLinkDownOrOpen() {
        var g = gate()
        XCTAssertFalse(g.audioAppeared(at: 1))
        XCTAssertEqual(g.phase, .linkDown)
        g.linkUp(at: 10, audioPresent: true, isEvent: false)
        XCTAssertFalse(g.audioAppeared(at: 11))
        XCTAssertTrue(g.isOpen)
    }

    func testLinkDownClosesAndCancelsTimers() {
        var g = gate()
        g.linkUp(at: 100, audioPresent: false, isEvent: true)
        g.linkDown()
        XCTAssertEqual(g.phase, .linkDown)
        XCTAssertNil(g.nextDeadline)
        XCTAssertFalse(g.advance(to: 200))
        XCTAssertFalse(g.isOpen)
        XCTAssertNil(g.openReason)
    }

    func testReconnectAfterOpenWaitsAgain() {
        var g = gate()
        g.linkUp(at: 0, audioPresent: true, isEvent: false)
        XCTAssertTrue(g.isOpen)
        g.linkDown()
        g.linkUp(at: 50, audioPresent: false, isEvent: true)
        XCTAssertFalse(g.isOpen)
        XCTAssertNil(g.openReason)
        XCTAssertEqual(g.nextDeadline, 65)
    }

    // MARK: CoreAudio UID matching

    func testAudioUIDMatching() {
        let address = "12-34-56-78-9a-bc"
        XCTAssertTrue(DeviceMatching.audioUID("12-34-56-78-9A-BC:output", matches: address))
        XCTAssertTrue(DeviceMatching.audioUID("12-34-56-78-9A-BC:input", matches: address))
        XCTAssertTrue(DeviceMatching.audioUID("12:34:56:78:9a:bc", matches: "12:34:56:78:9A:BC"))
        XCTAssertFalse(DeviceMatching.audioUID("12-34-56-78-9A-BD:output", matches: address))
        XCTAssertFalse(DeviceMatching.audioUID("BuiltInSpeakerDevice", matches: address))
        XCTAssertFalse(DeviceMatching.audioUID("anything", matches: "not-an-address"))
    }
}
