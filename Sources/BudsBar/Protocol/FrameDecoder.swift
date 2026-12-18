/// Reassembles frames from an RFCOMM byte stream.
///
/// Chunks are not frame-aligned: one chunk may hold a partial frame or several
/// frames. Junk bytes and frames with a bad header or CRC are skipped by
/// dropping one byte and searching for the next magic byte.
struct FrameDecoder {
    /// Frames larger than this are treated as garbage (TLV lengths are u8).
    static let maxFrameLength = 4096

    private(set) var buffer: [UInt8] = []
    private(set) var droppedBytes = 0

    mutating func feed<S: Sequence>(_ bytes: S) -> [Packet] where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        var packets: [Packet] = []
        while true {
            // Skip to the next magic byte.
            if let start = buffer.firstIndex(of: Packet.magic) {
                if start > 0 { drop(start) }
            } else {
                drop(buffer.count)
                return packets
            }
            guard buffer.count >= 4 else { return packets }
            let length = Int(buffer[1]) << 8 | Int(buffer[2])
            let total = length + 5
            guard buffer[3] == 0x00, length >= 3, total <= Self.maxFrameLength else {
                drop(1)
                continue
            }
            guard buffer.count >= total else {
                // A fake header (junk that happens to look valid) would block
                // until `total` bytes arrive. If a complete valid frame already
                // starts later in the buffer, the header is fake: skip it.
                if let next = laterValidFrameStart() {
                    drop(next)
                    continue
                }
                return packets
            }
            if let packet = try? Packet.decode(Array(buffer[0..<total])) {
                packets.append(packet)
                buffer.removeFirst(total)
            } else {
                drop(1)
            }
        }
    }

    private func laterValidFrameStart() -> Int? {
        var i = 1
        while i + 4 <= buffer.count {
            if buffer[i] == Packet.magic, buffer[i + 3] == 0x00 {
                let total = (Int(buffer[i + 1]) << 8 | Int(buffer[i + 2])) + 5
                if total >= 8, i + total <= buffer.count,
                   (try? Packet.decode(Array(buffer[i..<(i + total)]))) != nil {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    mutating func reset() {
        buffer.removeAll()
    }

    private mutating func drop(_ n: Int) {
        buffer.removeFirst(n)
        droppedBytes += n
    }
}
