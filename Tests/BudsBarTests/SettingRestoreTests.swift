import XCTest

final class SettingRestoreTests: XCTestCase {
    func testNoRememberedValueDoesNothing() {
        XCTAssertEqual(SettingRestore.action(remembered: nil, device: false, enabled: true), .none)
        XCTAssertEqual(SettingRestore.action(remembered: nil, device: true, enabled: true), .none)
    }

    func testMatchingValueDoesNothing() {
        XCTAssertEqual(SettingRestore.action(remembered: true, device: true, enabled: true), .none)
        XCTAssertEqual(SettingRestore.action(remembered: false, device: false, enabled: true), .none)
    }

    func testDifferentValueIsWritten() {
        XCTAssertEqual(SettingRestore.action(remembered: true, device: false, enabled: true), .write(true))
        XCTAssertEqual(SettingRestore.action(remembered: false, device: true, enabled: true), .write(false))
    }

    func testDisabledDoesNothing() {
        XCTAssertEqual(SettingRestore.action(remembered: true, device: false, enabled: false), .none)
    }

    func testUnsupportedDeviceDoesNothing() {
        XCTAssertEqual(SettingRestore.action(remembered: true, device: nil as Bool?, enabled: true), .none)
    }

    func testStoreIsPerDevice() throws {
        let suite = "budsbar.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RememberedSettingsStore(defaults: defaults)
        XCTAssertNil(store.bool(.lowLatency, address: "aa-bb-cc-dd-ee-ff"))
        store.set(true, .lowLatency, address: "AA-BB-CC-DD-EE-FF")
        XCTAssertEqual(store.bool(.lowLatency, address: "aa-bb-cc-dd-ee-ff"), true)
        XCTAssertNil(store.bool(.lowLatency, address: "11-22-33-44-55-66"))
    }
}
