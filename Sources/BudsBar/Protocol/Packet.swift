import Foundation

/// Two-byte command identifier: service id (high byte) + command id (low byte).
struct CommandID: Hashable, Sendable, CustomStringConvertible {
    let service: UInt8
    let command: UInt8

    init(_ service: UInt8, _ command: UInt8) {
        self.service = service
        self.command = command
    }

    init(_ raw: UInt16) {
        self.init(UInt8(raw >> 8), UInt8(raw & 0xFF))
    }

    var raw: UInt16 { UInt16(service) << 8 | UInt16(command) }
    var description: String { String(format: "%02X%02X", service, command) }
}

/// One type-length-value parameter.
struct TLV: Equatable, Sendable {
    let type: UInt8
    let value: [UInt8]

    init(_ type: UInt8, _ value: [UInt8] = []) {
        self.type = type
        self.value = value
    }

    /// One signed byte (action codes use -1 for "off").
    init(_ type: UInt8, int8 value: Int8) {
        self.init(type, [UInt8(bitPattern: value)])
    }
}

/// A Huawei SPP ("MBB") control frame:
/// `5A | len u16 BE | 00 | service | command | TLVs | CRC16/XMODEM BE`
/// where `len = 3 + TLV bytes` and the CRC covers everything before it.
struct Packet: Equatable, Sendable, CustomStringConvertible {
    static let magic: UInt8 = 0x5A
    /// magic + length (2) + zero byte + service + command + CRC (2), without TLVs.
    static let overhead = 8

    enum DecodeError: Error, Equatable {
        case tooShort
        case badMagic
        case badReservedByte
        case lengthMismatch
        case badChecksum(expected: UInt16, actual: UInt16)
        case truncatedTLV
    }

    let id: CommandID
    let params: [TLV]

    init(_ id: CommandID, _ params: [TLV] = []) {
        self.id = id
        self.params = params
    }

    /// Read request: every wanted param type is sent with an empty value.
    static func read(_ id: CommandID, _ types: [UInt8]) -> Packet {
        Packet(id, types.map { TLV($0) })
    }

    /// Value of the first param with the given type, if present.
    func param(_ type: UInt8) -> [UInt8]? {
        params.first { $0.type == type }?.value
    }

    // MARK: Encoding

    func encoded() -> [UInt8] {
        var body: [UInt8] = [0x00, id.service, id.command]
        for p in params {
            precondition(p.value.count <= 0xFF, "TLV value too long")
            body.append(p.type)
            body.append(UInt8(p.value.count))
            body.append(contentsOf: p.value)
        }
        let length = UInt16(body.count)
        var frame: [UInt8] = [Self.magic, UInt8(length >> 8), UInt8(length & 0xFF)] + body
        let crc = CRC16.xmodem(frame)
        frame.append(UInt8(crc >> 8))
        frame.append(UInt8(crc & 0xFF))
        return frame
    }

    var data: Data { Data(encoded()) }

    // MARK: Decoding

    /// Decodes exactly one complete frame.
    static func decode(_ frame: [UInt8]) throws -> Packet {
        guard frame.count >= 6 else { throw DecodeError.tooShort }
        guard frame[0] == magic else { throw DecodeError.badMagic }
        let length = Int(frame[1]) << 8 | Int(frame[2])
        guard frame[3] == 0x00 else { throw DecodeError.badReservedByte }
        guard length >= 3, frame.count == length + 5 else { throw DecodeError.lengthMismatch }
        let expected = UInt16(frame[frame.count - 2]) << 8 | UInt16(frame[frame.count - 1])
        let actual = CRC16.xmodem(frame[0..<(frame.count - 2)])
        guard expected == actual else { throw DecodeError.badChecksum(expected: expected, actual: actual) }

        let id = CommandID(frame[4], frame[5])
        var params: [TLV] = []
        var i = 6
        let end = frame.count - 2
        while i < end {
            guard i + 2 <= end else { throw DecodeError.truncatedTLV }
            let type = frame[i]
            let len = Int(frame[i + 1])
            guard i + 2 + len <= end else { throw DecodeError.truncatedTLV }
            params.append(TLV(type, Array(frame[(i + 2)..<(i + 2 + len)])))
            i += 2 + len
        }
        return Packet(id, params)
    }

    var description: String {
        let ps = params.map { "\($0.type)=[\(Hex.string($0.value))]" }.joined(separator: " ")
        return "\(id) \(ps)"
    }
}

enum Hex {
    static func string<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// Parses "5A 00 09", "5a0009" etc. Returns nil on invalid input.
    static func bytes(_ text: String) -> [UInt8]? {
        let clean = text.filter { !$0.isWhitespace }
        guard clean.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let b = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return out
    }
}
