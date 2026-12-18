import XCTest

final class MicrophonePolicyTests: XCTestCase {
    /// Earbuds just became the input 1 s after a connect; everything else default.
    private func input(_ change: (inout MicrophonePolicy.Input) -> Void = { _ in }) -> MicrophonePolicy.Action {
        var i = MicrophonePolicy.Input(
            enabled: true, inputIsEarbuds: true, builtInAvailable: true, userChoseEarbuds: false,
            lastSystemEvent: 100, lastAutoSwitch: nil, switchesSinceEvent: 0, now: 101
        )
        change(&i)
        return MicrophonePolicy.decide(i)
    }

    func testSwitchesRightAfterConnect() {
        XCTAssertEqual(input(), .switchToBuiltIn)
    }

    func testOptionOffDoesNothing() {
        XCTAssertEqual(input { $0.enabled = false }, .none)
    }

    func testOtherInputDoesNothing() {
        XCTAssertEqual(input { $0.inputIsEarbuds = false }, .none)
        XCTAssertEqual(input { $0.inputIsEarbuds = false; $0.now = 500 }, .none)
    }

    func testNoBuiltInMicrophone() {
        XCTAssertEqual(input { $0.builtInAvailable = false }, .noBuiltInMicrophone)
    }

    func testLateChangeIsManualChoice() {
        XCTAssertEqual(input { $0.now = 106 }, .respectUserChoice)
        XCTAssertEqual(input { $0.lastSystemEvent = nil }, .respectUserChoice)
        // Even without a built-in mic the user's choice is recorded.
        XCTAssertEqual(input { $0.now = 200; $0.builtInAvailable = false }, .respectUserChoice)
    }

    func testWindowEdge() {
        XCTAssertEqual(input { $0.now = 100 + MicrophonePolicy.systemWindow }, .switchToBuiltIn)
    }

    func testManualChoiceIsKept() {
        XCTAssertEqual(input { $0.userChoseEarbuds = true }, .none)
        XCTAssertEqual(input { $0.userChoseEarbuds = true; $0.now = 300 }, .none)
    }

    func testRevertRightAfterOwnSwitchIsSwitchedAgain() {
        XCTAssertEqual(input { $0.lastSystemEvent = 90; $0.lastAutoSwitch = 99; $0.switchesSinceEvent = 1 }, .switchToBuiltIn)
    }

    func testGivesUpAfterTooManySwitches() {
        XCTAssertEqual(input { $0.switchesSinceEvent = MicrophonePolicy.maxSwitchesInWindow }, .gaveUp)
        XCTAssertEqual(input { $0.switchesSinceEvent = MicrophonePolicy.maxSwitchesInWindow - 1 }, .switchToBuiltIn)
    }
}
