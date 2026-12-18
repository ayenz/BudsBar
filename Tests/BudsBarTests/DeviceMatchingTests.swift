import XCTest

final class DeviceMatchingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func device(
        _ address: String,
        _ name: String,
        connected: Bool = false,
        ago: TimeInterval? = nil,
        headphones: Bool = false,
        spp: Bool = false
    ) -> PairedDeviceInfo {
        PairedDeviceInfo(
            address: address,
            name: name,
            isConnected: connected,
            lastAccess: ago.map { now.addingTimeInterval(-$0) },
            isHeadphones: headphones,
            hasSerialPort: spp
        )
    }

    // MARK: Filtering

    func testNameRule() {
        for name in ["HUAWEI FreeBuds SE 4 ANC", "Someone’s FreeBuds SE 4", "freeclip", "HUAWEI FreeLace Pro", "HONOR Earbuds X5", "huawei"] {
            XCTAssertTrue(DeviceMatching.isCandidate(device("a", name)), name)
        }
        for name in ["AirPods Pro", "Magic Keyboard", "WH-1000XM5", ""] {
            XCTAssertFalse(DeviceMatching.isCandidate(device("a", name)), name)
        }
    }

    func testRenamedDeviceNeedsHeadphoneClassAndSerialPort() {
        XCTAssertTrue(DeviceMatching.isCandidate(device("a", "My buds", headphones: true, spp: true)))
        XCTAssertFalse(DeviceMatching.isCandidate(device("a", "My buds", headphones: true, spp: false)))
        XCTAssertFalse(DeviceMatching.isCandidate(device("a", "GPS receiver", headphones: false, spp: true)))
    }

    // MARK: Ranking

    func testConnectedFirstThenNameThenRecent() {
        let devices = [
            device("1", "AirPods", connected: true, ago: 1),                       // not a candidate
            device("2", "HUAWEI FreeBuds 5i", ago: 100),
            device("3", "Renamed", connected: false, ago: 10, headphones: true, spp: true),
            device("4", "HUAWEI FreeBuds Pro", ago: 50),
            device("5", "FreeClip", connected: true, ago: 1000),
            device("6", "HUAWEI FreeLace", ago: nil),
        ]
        let ranked = DeviceMatching.candidates(from: devices).map(\.address)
        XCTAssertEqual(ranked, ["5", "4", "2", "6", "3"])
    }

    func testConnectedSppOnlyBeatsDisconnectedNameMatch() {
        let ranked = DeviceMatching.candidates(from: [
            device("1", "HUAWEI FreeBuds", ago: 1),
            device("2", "Renamed", connected: true, ago: 500, headphones: true, spp: true),
        ]).map(\.address)
        XCTAssertEqual(ranked, ["2", "1"])
    }

    func testNoCandidates() {
        XCTAssertEqual(DeviceMatching.candidates(from: [device("1", "AirPods")]), [])
        XCTAssertNil(DeviceMatching.resolve(pinned: nil, current: "1", candidates: []))
    }

    // MARK: Selection

    func testResolvePrefersPinned() {
        let c = DeviceMatching.candidates(from: [device("aa", "FreeBuds A", connected: true), device("bb", "FreeBuds B")])
        XCTAssertEqual(DeviceMatching.resolve(pinned: "BB", current: "aa", candidates: c), "bb")
    }

    func testResolveIgnoresPinnedDeviceThatIsGone() {
        let c = DeviceMatching.candidates(from: [device("aa", "FreeBuds A", ago: 5)])
        XCTAssertEqual(DeviceMatching.resolve(pinned: "zz", current: nil, candidates: c), "aa")
    }

    func testResolveKeepsStoredDeviceWhileStillPaired() {
        let c = DeviceMatching.candidates(from: [device("aa", "FreeBuds A", ago: 5), device("bb", "FreeBuds B", ago: 50)])
        XCTAssertEqual(DeviceMatching.resolve(pinned: nil, current: "BB", candidates: c), "bb")
    }

    func testResolveSwitchesToConnectedWhenStoredIsAway() {
        let c = DeviceMatching.candidates(from: [device("aa", "FreeBuds A", connected: true), device("bb", "FreeBuds B")])
        XCTAssertEqual(DeviceMatching.resolve(pinned: nil, current: "bb", candidates: c), "aa")
    }

    func testResolveFallsBackToBestWhenStoredIsUnpaired() {
        let c = DeviceMatching.candidates(from: [device("aa", "FreeBuds A", ago: 50), device("bb", "FreeBuds B", ago: 5)])
        XCTAssertEqual(DeviceMatching.resolve(pinned: nil, current: "gone", candidates: c), "bb")
    }

    func testResolveAcceptsColonAddresses() {
        let c = [device("e0-00-00-00-00-01", "FreeBuds")]
        XCTAssertEqual(DeviceMatching.resolve(pinned: nil, current: "E0:00:00:00:00:01", candidates: c), "e0-00-00-00-00-01")
    }

    func testAdoptWhenNothingSelected() {
        let c = [device("aa", "FreeBuds A", connected: true)]
        XCTAssertTrue(DeviceMatching.shouldAdopt("AA", pinned: nil, current: nil, candidates: c))
    }

    func testAdoptWhenCurrentIsDisconnected() {
        let c = [device("aa", "FreeBuds A", connected: true), device("bb", "FreeBuds B")]
        XCTAssertTrue(DeviceMatching.shouldAdopt("aa", pinned: nil, current: "bb", candidates: c))
    }

    func testNoAdoptWhenCurrentIsConnected() {
        let c = [device("aa", "FreeBuds A", connected: true), device("bb", "FreeBuds B", connected: true)]
        XCTAssertFalse(DeviceMatching.shouldAdopt("aa", pinned: nil, current: "bb", candidates: c))
        XCTAssertFalse(DeviceMatching.shouldAdopt("bb", pinned: nil, current: "bb", candidates: c))
    }

    func testNoAdoptWhenPinnedOrNotCandidate() {
        let c = [device("aa", "FreeBuds A", connected: true), device("bb", "FreeBuds B")]
        XCTAssertFalse(DeviceMatching.shouldAdopt("aa", pinned: "bb", current: "bb", candidates: c))
        XCTAssertFalse(DeviceMatching.shouldAdopt("cc", pinned: nil, current: nil, candidates: c))
    }
}
