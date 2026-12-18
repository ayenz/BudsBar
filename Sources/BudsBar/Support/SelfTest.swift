import AppKit
import Foundation

/// On-device write/restore test (debug only, enabled by `--self-test`).
///
/// For each setting: record the original, write a different supported value,
/// confirm it by re-reading, write the original back and confirm again. At
/// the end everything is re-read and compared with the snapshot taken first.
@MainActor
final class SelfTest {
    private let model: BudsModel
    private var passed = 0
    private var failed: [String] = []

    init(model: BudsModel) {
        self.model = model
    }

    static func runIfRequested(model: BudsModel) {
        let options = DebugOptions.current
        guard options.isActive else { return }
        Task { @MainActor in
            // Wait for the first full read (up to 2 minutes).
            for _ in 0..<240 where !model.initialReadDone {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard model.initialReadDone else {
                say("Initial read did not finish; connection = \(model.connection.title)")
                if options.quitAfter { NSApp.terminate(nil) }
                return
            }
            say("READ SNAPSHOT:\(model.snapshotDescription)")
            if options.selfTest { await SelfTest(model: model).run() }
            if options.quitAfter {
                model.client.transport.disconnect()
                try? await Task.sleep(nanoseconds: 300_000_000)
                NSApp.terminate(nil)
            }
        }
    }

    private static func say(_ s: String) {
        Log.selfTest.notice("\(s, privacy: .public)")
        Log.file("selftest", s)
    }

    private func say(_ s: String) { Self.say(s) }

    private func check(_ name: String, _ ok: Bool, _ detail: String) {
        if ok { passed += 1 } else { failed.append(name) }
        say("\(ok ? "PASS" : "FAIL") \(name): \(detail)")
    }

    private struct Settings: Equatable {
        var anc: ANCState?
        var gestures: [GestureKind: GestureSettings]
        var ancCycle: ANCCycleSettings?
        var eq: EQState?
        var lowLatency: Bool?
    }

    private var settings: Settings {
        Settings(anc: model.anc, gestures: model.gestures, ancCycle: model.ancCycle, eq: model.eq, lowLatency: model.lowLatency)
    }

    func run() async {
        let original = settings
        say("SELF TEST start. Original settings:\(model.snapshotDescription)")

        await testANC(original.anc)
        for kind in GestureKind.allCases { await testGesture(kind, original.gestures[kind]) }
        await testANCCycle(original.ancCycle)
        await testEQ(original.eq)
        await testLowLatency(original.lowLatency)

        // Final verification from fresh reads.
        await model.refreshANC()
        for kind in GestureKind.allCases { await model.refreshGesture(kind) }
        await model.refreshANCCycle()
        await model.refreshEQ()
        await model.refreshLowLatency()
        let final = settings
        check("all settings restored", final == original, "final state:\(model.snapshotDescription)")
        say("SELF TEST done: \(passed) passed, \(failed.count) failed \(failed)")
    }

    // MARK: Cases

    private func testANC(_ orig: ANCState?) async {
        guard let orig, let origMode = orig.mode else { return say("SKIP ANC (unsupported/unknown)") }
        let target: ANCMode = origMode == .cancellation ? .awareness : .cancellation
        await model.setANCMode(target)
        check("ANC -> \(target.title)", model.anc?.mode == target, "read back mode=\(model.anc?.rawMode ?? 255) level=\(model.anc?.rawLevel ?? 255)")

        await model.setANCMode(origMode)
        check("ANC restore mode \(origMode.title)", model.anc?.mode == origMode, "read back mode=\(model.anc?.rawMode ?? 255) level=\(model.anc?.rawLevel ?? 255)")

        // Level round trip, then restore the original level.
        if origMode == .cancellation, model.supportsANCLevels, let origLevel = orig.level {
            let other = ANCLevel.allCases.first { $0 != origLevel && $0.rawValue != model.anc?.rawLevel }!
            await model.setANCLevel(other)
            check("ANC level -> \(other.title)", model.anc?.level == other, "read back level=\(model.anc?.rawLevel ?? 255)")
            await model.setANCLevel(origLevel)
        }
        check("ANC restore \(origMode.title)", model.anc == orig, "read back mode=\(model.anc?.rawMode ?? 255) level=\(model.anc?.rawLevel ?? 255)")
    }

    private func testGesture(_ kind: GestureKind, _ orig: GestureSettings?) async {
        guard let orig else { return say("SKIP \(kind.title) (unsupported)") }
        for slot in [GestureSlot.left, .right, .inCall] {
            guard let value = orig.value(slot) else { continue }
            guard let other = orig.options(for: slot, kind: kind).first(where: { $0 != value }) else {
                say("SKIP \(kind.title) \(slot): no alternative option")
                continue
            }
            await model.setGesture(kind, slot, other)
            check("\(kind.title) \(slot) -> \(other)", model.gestures[kind]?.value(slot) == other,
                  "read back \(model.gestures[kind]?.value(slot).map(String.init) ?? "nil")")
            await model.setGesture(kind, slot, value)
            check("\(kind.title) \(slot) restore \(value)", model.gestures[kind]?.value(slot) == value,
                  "read back \(model.gestures[kind]?.value(slot).map(String.init) ?? "nil")")
        }
    }

    private func testANCCycle(_ orig: ANCCycleSettings?) async {
        guard let orig, let value = orig.value else { return say("SKIP ANC cycle (unsupported)") }
        guard let other = orig.options.first(where: { $0 != value }) else { return say("SKIP ANC cycle: single option") }
        await model.setANCCycle(other)
        check("ANC cycle -> \(other)", model.ancCycle?.left == other && model.ancCycle?.right == other,
              "read back L=\(model.ancCycle?.left.map(String.init) ?? "nil") R=\(model.ancCycle?.right.map(String.init) ?? "nil")")
        await model.setANCCycle(value)
        check("ANC cycle restore \(value)", model.ancCycle == orig,
              "read back L=\(model.ancCycle?.left.map(String.init) ?? "nil") R=\(model.ancCycle?.right.map(String.init) ?? "nil")")
    }

    private func testEQ(_ orig: EQState?) async {
        guard let orig, let cur = orig.current else { return say("SKIP EQ (unsupported)") }
        guard let other = orig.options.first(where: { $0 != cur }) else { return say("SKIP EQ: single preset") }
        await model.setEQ(other)
        check("EQ -> \(other)", model.eq?.current == other, "read back \(model.eq?.current.map(String.init) ?? "nil")")
        await model.setEQ(cur)
        check("EQ restore \(cur)", model.eq?.current == cur, "read back \(model.eq?.current.map(String.init) ?? "nil")")
    }

    private func testLowLatency(_ orig: Bool?) async {
        guard let orig else { return say("SKIP low latency (unsupported)") }
        await model.setLowLatency(!orig)
        check("low latency -> \(!orig)", model.lowLatency == !orig, "read back \(model.lowLatency.map(String.init) ?? "nil")")
        await model.setLowLatency(orig)
        check("low latency restore \(orig)", model.lowLatency == orig, "read back \(model.lowLatency.map(String.init) ?? "nil")")
    }
}
