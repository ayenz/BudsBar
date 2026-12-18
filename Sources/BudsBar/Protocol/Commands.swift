import Foundation

/// Command ids of the FreeBuds SE 4 ANC command set (see docs/PROTOCOL.md).
enum Cmd {
    static let connectPush = CommandID(0x01, 0x06)
    static let deviceInfo = CommandID(0x01, 0x07)
    static let battery = CommandID(0x01, 0x08)
    static let batteryPush = CommandID(0x01, 0x27)
    static let doubleTapRead = CommandID(0x01, 0x20)
    static let doubleTapWrite = CommandID(0x01, 0x1F)
    static let tripleTapRead = CommandID(0x01, 0x26)
    static let tripleTapWrite = CommandID(0x01, 0x25)
    static let legacyStatePush = CommandID(0x2B, 0x03)
    static let ancWrite = CommandID(0x2B, 0x04)
    static let longTapRead = CommandID(0x2B, 0x17)
    static let longTapWrite = CommandID(0x2B, 0x16)
    static let ancCycleRead = CommandID(0x2B, 0x19)
    static let ancCycleWrite = CommandID(0x2B, 0x18)
    static let ancRead = CommandID(0x2B, 0x2A)
    static let eqRead = CommandID(0x2B, 0x4A)
    static let eqWrite = CommandID(0x2B, 0x49)
    static let lowLatency = CommandID(0x2B, 0x6C)
    static let logPush = CommandID(0x0A, 0x0D)
}

// MARK: - Device info

struct DeviceInfo: Equatable, Sendable {
    var fields: [UInt8: String] = [:]

    var hardwareVersion: String? { fields[3] }
    var firmwareVersion: String? { fields[7] }
    var serialNumber: String? { fields[9] }
    var subModel: String? { fields[10] }
    var model: String? { fields[15] }

    static let request = Packet.read(Cmd.deviceInfo, Array(0...31))

    static func parse(_ p: Packet) -> DeviceInfo {
        var info = DeviceInfo()
        for tlv in p.params where !tlv.value.isEmpty {
            if let s = String(bytes: tlv.value, encoding: .utf8),
               !s.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                info.fields[tlv.type] = s
            } else {
                info.fields[tlv.type] = Hex.string(tlv.value)
            }
        }
        return info
    }
}

// MARK: - Battery

struct BatteryStatus: Equatable, Sendable {
    /// Level of the lowest connected bud, as reported by the device.
    var global: Int?
    /// Per-component levels; nil when the device reports 0 (= unknown).
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var leftCharging = false
    var rightCharging = false
    var caseCharging = false

    static let request = Packet.read(Cmd.battery, [1, 2, 3])

    /// Parses a `0108` reply or a `0127` push (same layout). Returns nil when
    /// the frame carries no usable battery data.
    static func parse(_ p: Packet) -> BatteryStatus? {
        var s = BatteryStatus()
        var any = false
        if let g = p.param(1), g.count == 1 {
            s.global = Int(g[0])
            any = true
        }
        if let l = p.param(2), l.count == 3 {
            s.left = l[0] > 0 ? Int(l[0]) : nil
            s.right = l[1] > 0 ? Int(l[1]) : nil
            s.caseLevel = l[2] > 0 ? Int(l[2]) : nil
            any = true
        }
        if let c = p.param(3) {
            if c.count == 3 {
                s.leftCharging = c[0] == 1
                s.rightCharging = c[1] == 1
                s.caseCharging = c[2] == 1
            } else if c.count == 1 {
                s.leftCharging = c[0] == 1
                s.rightCharging = c[0] == 1
            }
            any = any || !c.isEmpty
        }
        return any ? s : nil
    }

    /// Lowest known bud level, for the menu bar.
    var lowestBud: Int? {
        switch (left, right) {
        case let (l?, r?): min(l, r)
        case let (l?, nil): l
        case let (nil, r?): r
        default: global
        }
    }
}

// MARK: - ANC

enum ANCMode: UInt8, CaseIterable, Sendable, Identifiable {
    case off = 0
    case cancellation = 1
    case awareness = 2

    var id: UInt8 { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .cancellation: "ANC"
        case .awareness: "Awareness"
        }
    }
}

enum ANCLevel: UInt8, CaseIterable, Sendable, Identifiable {
    case comfort = 1
    case normal = 0
    case ultra = 2
    case dynamic = 3

    var id: UInt8 { rawValue }

    var title: String {
        switch self {
        case .comfort: "Comfort"
        case .normal: "General"
        case .ultra: "Ultra"
        case .dynamic: "Dynamic"
        }
    }
}

struct ANCState: Equatable, Sendable {
    /// Raw mode byte; `mode` is nil for values this app does not know.
    var rawMode: UInt8
    /// Raw level byte (only meaningful while noise cancellation is on).
    var rawLevel: UInt8

    var mode: ANCMode? { ANCMode(rawValue: rawMode) }
    /// Known cancellation level, or nil (e.g. models without levels report 4).
    var level: ANCLevel? { mode == .cancellation ? ANCLevel(rawValue: rawLevel) : nil }

    static let request = Packet.read(Cmd.ancRead, [1, 2])

    /// Parses `2B2A`: param 1 = `[level, mode]`.
    static func parse(_ p: Packet) -> ANCState? {
        guard let v = p.param(1), v.count == 2 else { return nil }
        return ANCState(rawMode: v[1], rawLevel: v[0])
    }

    /// `2B04` param 1 = `[mode, level]`; `FF` keeps the device's default level.
    static func setMode(_ mode: ANCMode) -> Packet {
        let value: [UInt8] = mode == .off ? [0x00, 0x00] : [mode.rawValue, 0xFF]
        return Packet(Cmd.ancWrite, [TLV(1, value)])
    }

    static func setLevel(_ level: ANCLevel) -> Packet {
        Packet(Cmd.ancWrite, [TLV(1, [ANCMode.cancellation.rawValue, level.rawValue])])
    }
}

// MARK: - Gestures

/// Tap / hold action codes (signed bytes).
enum GestureAction {
    static func title(_ code: Int8) -> String? {
        switch code {
        case -1: "Off"
        case 0: "Voice assistant"
        case 1: "Play / pause"
        case 2: "Next track"
        case 7: "Previous track"
        case 10: "Switch noise control"
        case 18: "Volume up"
        case 19: "Volume down"
        default: nil
        }
    }

    static func callTitle(_ code: Int8) -> String? {
        switch code {
        case -1: "Off"
        case 0: "Answer / end call"
        default: nil
        }
    }

    /// Long-tap actions OpenFreebuds exposes for the SE 4 (w_extra_options).
    static let longTapFallback: [Int8] = [-1, 10, 0, 18, 19]
    /// Double/triple tap actions when the device omits the supported list.
    static let tapFallback: [Int8] = [-1, 1, 2, 7, 0]
}

enum GestureKind: String, CaseIterable, Sendable {
    case doubleTap, tripleTap, longTap

    var readID: CommandID {
        switch self {
        case .doubleTap: Cmd.doubleTapRead
        case .tripleTap: Cmd.tripleTapRead
        case .longTap: Cmd.longTapRead
        }
    }

    var writeID: CommandID {
        switch self {
        case .doubleTap: Cmd.doubleTapWrite
        case .tripleTap: Cmd.tripleTapWrite
        case .longTap: Cmd.longTapWrite
        }
    }

    var title: String {
        switch self {
        case .doubleTap: "Double tap"
        case .tripleTap: "Triple tap"
        case .longTap: "Touch and hold"
        }
    }

    var fallbackOptions: [Int8] { self == .longTap ? GestureAction.longTapFallback : GestureAction.tapFallback }
}

enum GestureSlot: UInt8, Sendable {
    case left = 1
    case right = 2
    case inCall = 4
}

struct GestureSettings: Equatable, Sendable {
    var left: Int8?
    var right: Int8?
    /// Codes listed by the device in param 3 (may be empty).
    var supported: [Int8] = []
    var inCall: Int8?
    /// Codes listed by the device in param 6.
    var supportedInCall: [Int8] = []

    static func request(_ kind: GestureKind) -> Packet { Packet.read(kind.readID, [1, 2]) }

    static func parse(_ p: Packet) -> GestureSettings? {
        var s = GestureSettings()
        if let v = p.param(1), v.count == 1 { s.left = Int8(bitPattern: v[0]) }
        if let v = p.param(2), v.count == 1 { s.right = Int8(bitPattern: v[0]) }
        if let v = p.param(3) { s.supported = uniqued(v.map { Int8(bitPattern: $0) }) }
        if let v = p.param(4), v.count == 1 { s.inCall = Int8(bitPattern: v[0]) }
        if let v = p.param(6) { s.supportedInCall = uniqued(v.map { Int8(bitPattern: $0) }) }
        return s.left == nil && s.right == nil && s.inCall == nil ? nil : s
    }

    static func write(_ kind: GestureKind, _ slot: GestureSlot, _ code: Int8) -> Packet {
        Packet(kind.writeID, [TLV(slot.rawValue, int8: code)])
    }

    func value(_ slot: GestureSlot) -> Int8? {
        switch slot {
        case .left: left
        case .right: right
        case .inCall: inCall
        }
    }

    /// Options to offer for a slot: the device's supported list filtered to
    /// actions this app can name (falls back to the known SE 4 set if the
    /// device sends no list). The current value is always included.
    func options(for slot: GestureSlot, kind: GestureKind) -> [Int8] {
        var codes: [Int8]
        if slot == .inCall {
            codes = (supportedInCall.isEmpty ? [-1, 0] : supportedInCall).filter { GestureAction.callTitle($0) != nil }
        } else {
            let source = supported.isEmpty ? kind.fallbackOptions : supported
            codes = source.filter { GestureAction.title($0) != nil }
            if kind == .longTap, !supported.isEmpty {
                // The long-tap list also contains codes for other gestures; keep
                // only those the official app offers for touch and hold.
                codes = codes.filter { GestureAction.longTapFallback.contains($0) }
            }
        }
        if let current = value(slot), !codes.contains(current) { codes.append(current) }
        return codes
    }
}

private func uniqued<T: Hashable>(_ a: [T]) -> [T] {
    var seen = Set<T>()
    return a.filter { seen.insert($0).inserted }
}

// MARK: - Long-tap ANC cycle

enum ANCCycle {
    static func title(_ code: Int8) -> String? {
        switch code {
        case 1: "Off ↔ ANC"
        case 2: "Off → ANC → Awareness"
        case 3: "ANC ↔ Awareness"
        case 4: "Off ↔ Awareness"
        default: nil
        }
    }

    static let fallback: [Int8] = [1, 2, 3, 4]
}

struct ANCCycleSettings: Equatable, Sendable {
    var left: Int8?
    var right: Int8?
    var supported: [Int8] = []

    static let request = Packet.read(Cmd.ancCycleRead, [1, 2])

    static func parse(_ p: Packet) -> ANCCycleSettings? {
        var s = ANCCycleSettings()
        if let v = p.param(1), v.count == 1 { s.left = Int8(bitPattern: v[0]) }
        if let v = p.param(2), v.count == 1 { s.right = Int8(bitPattern: v[0]) }
        if let v = p.param(3) { s.supported = uniqued(v.map { Int8(bitPattern: $0) }) }
        return s.left == nil && s.right == nil ? nil : s
    }

    /// On the SE 4 the cycle is one setting shared by both buds: writing
    /// param 1 updates left and right, a param 2 write is ignored (verified
    /// on the device, firmware 1.9.0.199).
    static func write(_ code: Int8) -> Packet {
        Packet(Cmd.ancCycleWrite, [TLV(1, int8: code)])
    }

    var value: Int8? { left ?? right }

    var options: [Int8] {
        var codes = (supported.isEmpty ? ANCCycle.fallback : supported).filter { ANCCycle.title($0) != nil }
        if let value, !codes.contains(value) { codes.append(value) }
        return codes
    }
}

// MARK: - Equalizer

enum EQPreset {
    static func builtInTitle(_ id: UInt8) -> String {
        switch id {
        case 1: "Default"
        case 2: "Bass boost"
        case 3: "Treble boost"
        case 9: "Voices"
        default: "Preset \(id)"
        }
    }

    /// Built-in SE 4 presets (OpenFreebuds profile), used if the device sends no list.
    static let se4Fallback: [UInt8] = [1, 2, 3, 9]
}

/// A user preset stored on the buds (created in the phone app), listed in
/// `2B4A` param 8 as 36-byte records: id, band count, gains (signed dB
/// steps), UTF-8 name padded with NULs.
struct CustomEQ: Equatable, Sendable {
    static let recordSize = 36

    var id: UInt8
    var gains: [Int8]
    var name: String

    static func parseList(_ bytes: [UInt8]) -> [CustomEQ] {
        var out: [CustomEQ] = []
        var offset = 0
        while offset + recordSize <= bytes.count {
            let r = Array(bytes[offset..<(offset + recordSize)])
            let n = Int(r[1])
            if 2 + n <= r.count {
                let gains = r[2..<(2 + n)].map { Int8(bitPattern: $0) }
                let nameBytes = r[(2 + n)...].prefix { $0 != 0 }
                out.append(CustomEQ(id: r[0], gains: gains, name: String(decoding: nameBytes, as: UTF8.self)))
            }
            offset += recordSize
        }
        return out
    }
}

struct EQState: Equatable, Sendable {
    var current: UInt8?
    /// Built-in preset ids (param 3).
    var available: [UInt8] = []
    /// User presets stored on the device (param 8).
    var custom: [CustomEQ] = []

    static let request = Packet.read(Cmd.eqRead, Array(1...8))

    static func parse(_ p: Packet) -> EQState? {
        var s = EQState()
        if let v = p.param(2), v.count == 1 { s.current = v[0] }
        if let v = p.param(3) { s.available = uniqued(v) }
        if let v = p.param(8) { s.custom = CustomEQ.parseList(v) }
        return s.current == nil && s.available.isEmpty ? nil : s
    }

    /// Selects a built-in preset: `2B49` param 1 = id.
    static func set(_ id: UInt8) -> Packet { Packet(Cmd.eqWrite, [TLV(1, [id])]) }

    /// Selects a stored user preset. The device expects the full record with
    /// action 1 (save), exactly as the phone app and OpenFreebuds send it;
    /// sending the unchanged record re-saves it as is.
    static func select(_ preset: CustomEQ) -> Packet {
        Packet(Cmd.eqWrite, [
            TLV(1, [preset.id]),
            TLV(2, [UInt8(preset.gains.count)]),
            TLV(3, preset.gains.map { UInt8(bitPattern: $0) }),
            TLV(4, Array(preset.name.utf8)),
            TLV(5, [1]),
        ])
    }

    /// Write request for any listed preset id.
    func selectRequest(_ id: UInt8) -> Packet {
        if let preset = custom.first(where: { $0.id == id }) { return Self.select(preset) }
        return Self.set(id)
    }

    var options: [UInt8] {
        var ids = available.isEmpty ? EQPreset.se4Fallback : available
        ids += custom.map(\.id).filter { !ids.contains($0) }
        if let current, !ids.contains(current) { ids.append(current) }
        return ids
    }

    func title(_ id: UInt8) -> String {
        if let preset = custom.first(where: { $0.id == id }) { return preset.name.isEmpty ? "Custom \(id)" : preset.name }
        return EQPreset.builtInTitle(id)
    }
}

// MARK: - Low latency

enum LowLatency {
    static let request = Packet.read(Cmd.lowLatency, [2])

    static func parse(_ p: Packet) -> Bool? {
        guard let v = p.param(2), v.count == 1 else { return nil }
        return v[0] == 1
    }

    static func set(_ on: Bool) -> Packet { Packet(Cmd.lowLatency, [TLV(1, [on ? 1 : 0])]) }
}

// MARK: - Generic write status

enum WriteStatus {
    /// Param 127 = u32 100000 means success; other values are probably errors.
    static func isError(_ p: Packet) -> Bool {
        guard let v = p.param(0x7F), v.count == 4 else { return false }
        let code = v.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return code != 100_000
    }
}
