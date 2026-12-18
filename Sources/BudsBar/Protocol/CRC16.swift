/// CRC-16/XMODEM: polynomial 0x1021, init 0x0000, no reflection, no final XOR.
/// Check value for ASCII "123456789" is 0x31C3.
enum CRC16 {
    private static let table: [UInt16] = (0..<256).map { byte in
        var crc = UInt16(byte) << 8
        for _ in 0..<8 { crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        return crc
    }

    static func xmodem<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0
        for b in bytes {
            crc = (crc << 8) ^ table[Int(UInt8(crc >> 8) ^ b)]
        }
        return crc
    }
}
