import XCTest

final class CRCTests: XCTestCase {
    func testCheckValue() {
        XCTAssertEqual(CRC16.xmodem(Array("123456789".utf8)), 0x31C3)
    }

    func testBatteryRequestCRC() {
        XCTAssertEqual(CRC16.xmodem(hex("5A 00 09 00 01 08 01 00 02 00 03 00")), 0xFBB9)
    }
}

final class PacketEncodeTests: XCTestCase {
    func testBatteryRequest() {
        XCTAssertEqual(BatteryStatus.request.encoded(), hex("5A 00 09 00 01 08 01 00 02 00 03 00 FB B9"))
    }

    func testDocExamples() {
        XCTAssertEqual(ANCState.request.encoded(), hex("5a 00 07 00 2b 2a 01 00 02 00 1d 33"))
        XCTAssertEqual(ANCState.setMode(.cancellation).encoded(), hex("5A 00 07 00 2B 04 01 02 01 FF FF EC"))
        XCTAssertEqual(ANCState.setMode(.off).encoded(), hex("5a 00 07 00 2b 04 01 02 00 00 d2 2d"))
        XCTAssertEqual(ANCState.setMode(.awareness).encoded(), hex("5a 00 07 00 2b 04 01 02 02 ff aa bf"))
        XCTAssertEqual(ANCState.setLevel(.dynamic).encoded(), hex("5a 00 07 00 2b 04 01 02 01 03 d1 7f"))
        XCTAssertEqual(GestureSettings.request(.doubleTap).encoded(), hex("5a 00 07 00 01 20 01 00 02 00 e8 97"))
        XCTAssertEqual(GestureSettings.request(.tripleTap).encoded(), hex("5a 00 07 00 01 26 01 00 02 00 25 12"))
        XCTAssertEqual(GestureSettings.request(.longTap).encoded(), hex("5a 00 07 00 2b 17 01 00 02 00 30 a7"))
        XCTAssertEqual(ANCCycleSettings.request.encoded(), hex("5a 00 07 00 2b 19 01 00 02 00 ff 0f"))
        XCTAssertEqual(EQState.request.encoded(),
                       hex("5a 00 13 00 2b 4a 01 00 02 00 03 00 04 00 05 00 06 00 07 00 08 00 e9 0c"))
        XCTAssertEqual(EQState.set(2).encoded(), hex("5a 00 06 00 2b 49 01 01 02 1f 79"))
        XCTAssertEqual(LowLatency.request.encoded(), hex("5a 00 05 00 2b 6c 02 00 b8 20"))
        XCTAssertEqual(LowLatency.set(true).encoded(), hex("5a 00 06 00 2b 6c 01 01 01 a4 11"))
        XCTAssertEqual(GestureSettings.write(.longTap, .left, -1).encoded(), hex("5a 00 06 00 2b 16 01 01 ff 80 1e"))
        let info = DeviceInfo.request.encoded()
        XCTAssertEqual(Array(info.prefix(6)), hex("5a 00 43 00 01 07"))
        XCTAssertEqual(Array(info.suffix(2)), hex("8b e9"))
    }

    func testRoundTrip() throws {
        let p = Packet(CommandID(0x2B, 0x16), [TLV(1, int8: -1), TLV(2, [10]), TLV(3)])
        XCTAssertEqual(try Packet.decode(p.encoded()), p)
    }
}

final class PacketDecodeTests: XCTestCase {
    func testBatteryPushDocExample() throws {
        let p = try Packet.decode(hex("5A 00 10 00 01 27 01 01 5A 02 03 5A 64 0F 03 03 00 00 01 BE D9"))
        XCTAssertEqual(p.id, Cmd.batteryPush)
        let b = try XCTUnwrap(BatteryStatus.parse(p))
        XCTAssertEqual(b.global, 90)
        XCTAssertEqual(b.left, 90)
        XCTAssertEqual(b.right, 100)
        XCTAssertEqual(b.caseLevel, 15)
        XCTAssertFalse(b.leftCharging)
        XCTAssertFalse(b.rightCharging)
        XCTAssertTrue(b.caseCharging)
        XCTAssertEqual(b.lowestBud, 90)
    }

    func testRealDeviceBatteryReply() throws {
        let p = try Packet.decode(RealFrames.batteryReply)
        XCTAssertEqual(p.id, Cmd.battery)
        let b = try XCTUnwrap(BatteryStatus.parse(p))
        XCTAssertEqual(b.global, 100)
        XCTAssertEqual(b.left, 100)
        XCTAssertEqual(b.right, 100)
        XCTAssertEqual(b.caseLevel, 84)
        XCTAssertFalse(b.leftCharging || b.rightCharging || b.caseCharging)
    }

    func testBadChecksum() {
        var f = hex("5A 00 10 00 01 27 01 01 5A 02 03 5A 64 0F 03 03 00 00 01 BE D9")
        f[f.count - 1] ^= 0xFF
        XCTAssertThrowsError(try Packet.decode(f))
    }

    func testTruncatedTLV() {
        // Valid CRC, but TLV claims 5 bytes with only 1 present.
        var f: [UInt8] = [0x5A, 0x00, 0x06, 0x00, 0x01, 0x08, 0x01, 0x05, 0x01]
        let crc = CRC16.xmodem(f)
        f += [UInt8(crc >> 8), UInt8(crc & 0xFF)]
        XCTAssertEqual(f.count, 11)
        XCTAssertThrowsError(try Packet.decode(f)) { XCTAssertEqual($0 as? Packet.DecodeError, .truncatedTLV) }
    }

    func testDoubleTapDocExample() throws {
        let p = Packet(Cmd.doubleTapRead, [
            TLV(1, [0x01]), TLV(2, [0x02]), TLV(3, hex("01 07 02 00 FF")), TLV(4, [0xFF]), TLV(6, hex("00 FF")),
        ])
        let s = try XCTUnwrap(GestureSettings.parse(try Packet.decode(p.encoded())))
        XCTAssertEqual(s.left, 1)
        XCTAssertEqual(s.right, 2)
        XCTAssertEqual(s.supported, [1, 7, 2, 0, -1])
        XCTAssertEqual(s.inCall, -1)
        XCTAssertEqual(s.supportedInCall, [0, -1])
        XCTAssertEqual(s.options(for: .left, kind: .doubleTap), [1, 7, 2, 0, -1])
        XCTAssertEqual(s.options(for: .inCall, kind: .doubleTap), [0, -1])
    }

    func testLongTapOptionsFiltered() throws {
        let p = Packet(Cmd.longTapRead, [
            TLV(1, [0x0A]), TLV(2, [0x0A]), TLV(3, hex("00 01 02 07 0A 0E 0F 12 13 FF")), TLV(4, [0x00]), TLV(6, hex("00 FF")),
        ])
        let s = try XCTUnwrap(GestureSettings.parse(p))
        XCTAssertEqual(s.left, 10)
        XCTAssertEqual(s.options(for: .left, kind: .longTap), [0, 10, 18, 19, -1])
    }

    func testANCParse() throws {
        let on = try XCTUnwrap(ANCState.parse(Packet(Cmd.ancRead, [TLV(1, [0x03, 0x01])])))
        XCTAssertEqual(on.mode, .cancellation)
        XCTAssertEqual(on.level, .dynamic)
        let noLevels = try XCTUnwrap(ANCState.parse(Packet(Cmd.ancRead, [TLV(1, [0x04, 0x01])])))
        XCTAssertEqual(noLevels.mode, .cancellation)
        XCTAssertNil(noLevels.level)
        let aw = try XCTUnwrap(ANCState.parse(Packet(Cmd.ancRead, [TLV(1, [0x00, 0x02])])))
        XCTAssertEqual(aw.mode, .awareness)
        XCTAssertNil(aw.level)
        XCTAssertNil(ANCState.parse(Packet(Cmd.ancRead, [TLV(1, [0x01])])))
    }

    func testEQAndLowLatency() throws {
        let eq = try XCTUnwrap(EQState.parse(Packet(Cmd.eqRead, [TLV(2, [0x09]), TLV(3, hex("01 02 03 09"))])))
        XCTAssertEqual(eq.current, 9)
        XCTAssertEqual(eq.options, [1, 2, 3, 9])
        XCTAssertEqual(LowLatency.parse(Packet(Cmd.lowLatency, [TLV(2, [0x01])])), true)
        XCTAssertNil(LowLatency.parse(Packet(Cmd.lowLatency, [TLV(0x7F, hex("00 01 86 A0"))])))
    }

    func testWriteStatus() {
        XCTAssertFalse(WriteStatus.isError(Packet(Cmd.lowLatency, [TLV(0x7F, hex("00 01 86 A0"))])))
        XCTAssertTrue(WriteStatus.isError(Packet(Cmd.lowLatency, [TLV(0x7F, hex("00 01 86 A1"))])))
        XCTAssertFalse(WriteStatus.isError(Packet(Cmd.doubleTapWrite, [TLV(3, [0])])))
    }

    func testDeviceInfo() {
        let info = DeviceInfo.parse(Packet(Cmd.deviceInfo, [TLV(7, Array("1.0.0.123".utf8)), TLV(15, Array("T0016".utf8)), TLV(2)]))
        XCTAssertEqual(info.firmwareVersion, "1.0.0.123")
        XCTAssertEqual(info.model, "T0016")
        XCTAssertNil(info.fields[2])
    }
}

final class RealDeviceTests: XCTestCase {
    func testConnectPushes() throws {
        XCTAssertEqual(try Packet.decode(RealFrames.connectPushRaw), Packet(Cmd.connectPush))
        let b = try XCTUnwrap(BatteryStatus.parse(try Packet.decode(RealFrames.batteryPushOnConnect)))
        XCTAssertEqual(b.caseLevel, 84)
    }

    func testANC() throws {
        let a = try XCTUnwrap(ANCState.parse(try Packet.decode(RealFrames.ancReply)))
        XCTAssertEqual(a.mode, .cancellation)
        XCTAssertEqual(a.level, .dynamic)
    }

    func testGestures() throws {
        let d = try XCTUnwrap(GestureSettings.parse(try Packet.decode(RealFrames.doubleTapReply)))
        XCTAssertEqual([d.left, d.right, d.inCall], [1, 1, 0])
        XCTAssertEqual(d.supported, [0, 1, 2, 7])
        XCTAssertEqual(d.options(for: .left, kind: .doubleTap), [0, 1, 2, 7])
        XCTAssertEqual(d.options(for: .inCall, kind: .doubleTap), [-1, 0])

        let t = try XCTUnwrap(GestureSettings.parse(try Packet.decode(RealFrames.tripleTapReply)))
        XCTAssertEqual([t.left, t.right], [7, 2])
        XCTAssertNil(t.inCall)
        XCTAssertEqual(t.options(for: .right, kind: .tripleTap), [2, 7, -1])

        let l = try XCTUnwrap(GestureSettings.parse(try Packet.decode(RealFrames.longTapReply)))
        XCTAssertEqual([l.left, l.right, l.inCall], [10, 10, -1])
        XCTAssertEqual(l.options(for: .left, kind: .longTap), [0, 10, 18, 19, -1])
        XCTAssertEqual(l.options(for: .inCall, kind: .longTap), [0, -1])

        let c = try XCTUnwrap(ANCCycleSettings.parse(try Packet.decode(RealFrames.ancCycleReply)))
        XCTAssertEqual([c.left, c.right], [3, 3])
        XCTAssertEqual(c.value, 3)
        XCTAssertEqual(c.options, [1, 2, 3, 4])
        XCTAssertEqual(ANCCycleSettings.write(1).encoded(), hex("5A 00 06 00 2B 18 01 01 01 2C 95"))
    }

    func testEqualizerWithCustomPreset() throws {
        let e = try XCTUnwrap(EQState.parse(try Packet.decode(RealFrames.eqReply)))
        XCTAssertEqual(e.current, 100)
        XCTAssertEqual(e.available, [1, 2, 3, 9])
        XCTAssertEqual(e.custom.count, 1)
        let custom = try XCTUnwrap(e.custom.first)
        XCTAssertEqual(custom.id, 100)
        XCTAssertEqual(custom.name, "My sound effect 1")
        XCTAssertEqual(custom.gains, [-20, -25, 20, 20, -20, -40, -25, -25, -15, -25])
        XCTAssertEqual(e.options, [1, 2, 3, 9, 100])
        XCTAssertEqual(e.title(100), "My sound effect 1")
        XCTAssertEqual(e.title(2), "Bass boost")
        XCTAssertEqual(e.selectRequest(2), EQState.set(2))
        let select = e.selectRequest(100)
        XCTAssertEqual(select.id, Cmd.eqWrite)
        XCTAssertEqual(select.param(1), [100])
        XCTAssertEqual(select.param(2), [10])
        XCTAssertEqual(select.param(3), hex("EC E7 14 14 EC D8 E7 E7 F1 E7"))
        XCTAssertEqual(select.param(4), Array("My sound effect 1".utf8))
        XCTAssertEqual(select.param(5), [1])
    }

    func testLowLatency() throws {
        XCTAssertEqual(LowLatency.parse(try Packet.decode(RealFrames.lowLatencyReply)), false)
    }
}

final class FrameDecoderTests: XCTestCase {
    private let push = hex("5A 00 10 00 01 27 01 01 5A 02 03 5A 64 0F 03 03 00 00 01 BE D9")
    private let ancAck = hex("5A 00 07 00 2B 04 01 02 01 FF FF EC")

    func testByteByByte() {
        var d = FrameDecoder()
        var out: [Packet] = []
        for b in RealFrames.batteryReply { out += d.feed([b]) }
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.id, Cmd.battery)
        XCTAssertTrue(d.buffer.isEmpty)
    }

    func testMultipleFramesInOneChunk() {
        var d = FrameDecoder()
        let out = d.feed(RealFrames.connectPush + push + ancAck)
        XCTAssertEqual(out.map(\.id), [Cmd.connectPush, Cmd.batteryPush, Cmd.ancWrite])
    }

    func testSplitAcrossChunks() {
        var d = FrameDecoder()
        let all = push + RealFrames.batteryReply
        XCTAssertEqual(d.feed(all[0..<7]).count, 0)
        XCTAssertEqual(d.feed(all[7..<30]).map(\.id), [Cmd.batteryPush])
        XCTAssertEqual(d.feed(all[30...]).map(\.id), [Cmd.battery])
    }

    func testResyncOnJunkAndBadCRC() {
        var d = FrameDecoder()
        var corrupt = push
        corrupt[10] ^= 0x01
        let junk: [UInt8] = [0x00, 0x13, 0x5A, 0x5A, 0x01]
        let out = d.feed(junk + corrupt + ancAck + [0xFF] + push)
        XCTAssertEqual(out.map(\.id), [Cmd.ancWrite, Cmd.batteryPush])
        XCTAssertGreaterThan(d.droppedBytes, 0)
    }

    func testFalseHeaderWithHugeLengthDoesNotStall() {
        var d = FrameDecoder()
        // 5A FF FF 00 claims a 65 KB frame: rejected as too long, then resync.
        let out = d.feed([0x5A, 0xFF, 0xFF, 0x00] + ancAck)
        XCTAssertEqual(out.map(\.id), [Cmd.ancWrite])
    }
}

/// Frames captured from the real FreeBuds SE 4 ANC.
enum RealFrames {
    static let batteryReply = hex(
        "5A 00 1B 00 01 08 01 01 64 02 03 64 64 54 03 03 00 00 00 04 02 14 0A 05 02 00 00 06 01 0A A8 E1"
    )
    static let batteryPushOnConnect = hex(
        "5A 00 1B 00 01 27 01 01 64 02 03 64 64 54 03 03 00 00 00 04 02 14 0A 05 02 00 00 06 01 0A 5A A6"
    )
    static let connectPushRaw = hex("5A 00 03 00 01 06 3E BD")
    static let ancReply = hex("5A 00 07 00 2B 2A 01 02 03 01 50 43")
    static let doubleTapReply = hex("5A 00 15 00 01 20 01 01 01 02 01 01 03 04 00 01 02 07 04 01 00 05 01 00 D3 D3")
    static let tripleTapReply = hex("5A 00 0E 00 01 26 01 01 07 02 01 02 03 03 02 07 FF 37 2B")
    static let longTapReply = hex(
        "5A 00 1A 00 2B 17 01 01 0A 02 01 0A 03 05 00 0A 12 13 FF 04 01 FF 05 01 FF 06 02 00 FF F9 B1"
    )
    static let ancCycleReply = hex("5A 00 15 00 2B 19 01 01 03 02 01 03 03 0A 01 02 03 04 05 06 07 08 09 0A 90 02")
    static let eqReply = hex(
        "5A 00 61 00 2B 4A 01 01 01 02 01 64 03 04 01 02 03 09 04 01 01 05 01 0A 06 0A EC E7 14 14 EC D8 E7 E7 F1 E7 "
            + "07 18 4D 79 20 73 6F 75 6E 64 20 65 66 66 65 63 74 20 31 00 00 00 00 00 00 00 "
            + "08 24 64 0A EC E7 14 14 EC D8 E7 E7 F1 E7 4D 79 20 73 6F 75 6E 64 20 65 66 66 65 63 74 20 31 00 00 00 00 00 00 00 6E E3"
    )
    static let lowLatencyReply = hex("5A 00 06 00 2B 6C 02 01 00 ED 60")
    static let connectPush = Packet(Cmd.connectPush).encoded()
}

func hex(_ s: String) -> [UInt8] {
    guard let b = Hex.bytes(s) else { fatalError("bad hex: \(s)") }
    return b
}
