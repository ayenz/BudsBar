// BudsBar probe: lists SDP records of the earbuds, opens an RFCOMM channel to
// the Huawei control service and sends a battery request, dumping raw replies.
//
// Usage: probe [address] [channel]
// Without an address it lists the paired Huawei / Honor earbuds and picks the
// best one (same rules as the app: name match, or a headphone with an SPP
// record; connected first, then most recently used).
// It never disconnects the baseband link; only the RFCOMM channel it opened is closed.

import Foundation
import IOBluetooth

setvbuf(stdout, nil, _IOLBF, 0)

let args = CommandLine.arguments
let requestedAddress: String? = args.count > 1 && !args[1].isEmpty ? args[1] : nil
let forcedChannel: UInt8? = args.count > 2 ? UInt8(args[2]) : nil

func log(_ s: String) {
    let ts = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    print("[\(ts)] \(s)")
}

func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

func crc16xmodem(_ data: [UInt8]) -> UInt16 {
    var crc: UInt16 = 0
    for b in data {
        crc ^= UInt16(b) << 8
        for _ in 0..<8 { crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
    }
    return crc
}

func buildFrame(service: UInt8, command: UInt8, tlv: [(UInt8, [UInt8])]) -> [UInt8] {
    var body: [UInt8] = [service, command]
    for (t, v) in tlv { body += [t, UInt8(v.count)] + v }
    let len = UInt16(body.count + 1)
    var frame: [UInt8] = [0x5A, UInt8(len >> 8), UInt8(len & 0xFF), 0x00] + body
    let crc = crc16xmodem(frame)
    frame += [UInt8(crc >> 8), UInt8(crc & 0xFF)]
    return frame
}

final class Probe: NSObject, IOBluetoothRFCOMMChannelDelegate {
    let device: IOBluetoothDevice
    var channel: IOBluetoothRFCOMMChannel?
    var sdpDone = false

    init(device: IOBluetoothDevice) { self.device = device }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        log("SDP query complete, status=\(status)")
        sdpDone = true
    }

    func dumpServices() -> [(name: String, uuids: [String], channel: UInt8)] {
        var out: [(String, [String], UInt8)] = []
        guard let services = device.services as? [IOBluetoothSDPServiceRecord] else {
            log("No SDP records")
            return out
        }
        log("SDP records: \(services.count)")
        for rec in services {
            let name = rec.getServiceName() ?? "<no name>"
            var uuids: [String] = []
            if let attr = rec.getAttributeDataElement(BluetoothSDPServiceAttributeID(kBluetoothSDPAttributeIdentifierServiceClassIDList.rawValue)) {
                collectUUIDs(attr, into: &uuids)
            }
            var ch: BluetoothRFCOMMChannelID = 0
            let hasRFCOMM = rec.getRFCOMMChannelID(&ch) == kIOReturnSuccess
            var psm: BluetoothL2CAPPSM = 0
            let hasPSM = rec.getL2CAPPSM(&psm) == kIOReturnSuccess
            log("  - \"\(name)\" classes=\(uuids) rfcomm=\(hasRFCOMM ? String(ch) : "-") l2cap_psm=\(hasPSM ? String(format: "0x%04X", psm) : "-")")
            if hasRFCOMM { out.append((name, uuids, ch)) }
        }
        return out
    }

    func collectUUIDs(_ el: IOBluetoothSDPDataElement, into out: inout [String]) {
        if let u = el.getUUIDValue() {
            let full = u.getWithLength(16) ?? u
            out.append(uuidString(full))
        } else if let arr = el.getArrayValue() as? [IOBluetoothSDPDataElement] {
            for e in arr { collectUUIDs(e, into: &out) }
        }
    }

    func uuidString(_ u: IOBluetoothSDPUUID) -> String {
        let n = u.length
        var b = [UInt8](repeating: 0, count: n)
        b.withUnsafeMutableBytes { _ = memcpy($0.baseAddress!, u.bytes, n) }
        if n == 16 {
            let h = hex(b).replacingOccurrences(of: " ", with: "")
            let i = h.startIndex
            func s(_ a: Int, _ l: Int) -> Substring { h[h.index(i, offsetBy: a)..<h.index(i, offsetBy: a + l)] }
            return "\(s(0,8))-\(s(8,4))-\(s(12,4))-\(s(16,4))-\(s(20,12))"
        }
        return hex(b).replacingOccurrences(of: " ", with: "")
    }

    // MARK: RFCOMM delegate
    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        let bytes = [UInt8](UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        log("RX \(dataLength)B: \(hex(bytes))")
    }
    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        log("RFCOMM open complete status=\(error) (0x\(String(UInt32(bitPattern: error), radix: 16)))")
    }
    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) { log("RFCOMM channel closed") }
    func rfcommChannelWriteComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn) {
        log("write complete status=\(error)")
    }
}

func spin(_ seconds: Double, until: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end && !until() {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
}

/// Paired Huawei / Honor earbuds, best first (simplified copy of the app's
/// DeviceMatching rules).
func candidateDevices() -> [IOBluetoothDevice] {
    let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    let pattern = try! NSRegularExpression(pattern: "huawei|freebuds|freeclip|freelace|honor", options: [.caseInsensitive])
    let spp = IOBluetoothSDPUUID(uuid16: 0x1101)!
    func nameMatches(_ d: IOBluetoothDevice) -> Bool {
        let name = d.name ?? ""
        return pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
    func isCandidate(_ d: IOBluetoothDevice) -> Bool {
        let headphones = d.deviceClassMajor == 0x04 && [0x01, 0x02, 0x06].contains(d.deviceClassMinor)
        return nameMatches(d) || (headphones && d.getServiceRecord(for: spp) != nil)
    }
    return paired.filter(isCandidate).sorted { a, b in
        if a.isConnected() != b.isConnected() { return a.isConnected() }
        if nameMatches(a) != nameMatches(b) { return nameMatches(a) }
        return (a.recentAccessDate() ?? .distantPast) > (b.recentAccessDate() ?? .distantPast)
    }
}

func runProbe() -> Int32 {
    log("Bluetooth authorization: \(IOBluetoothHostController.default()?.powerState.rawValue ?? 999) (power)")
    let address: String
    if let requestedAddress {
        address = requestedAddress
    } else {
        let candidates = candidateDevices()
        log("Candidate earbuds: \(candidates.count)")
        for d in candidates {
            log("  - \(d.name ?? "?") \(d.addressString ?? "?") connected=\(d.isConnected()) lastAccess=\(d.recentAccessDate().map { "\($0)" } ?? "-")")
        }
        guard let best = candidates.first?.addressString else {
            log("No paired Huawei earbuds found; pass an address"); return 1
        }
        address = best
        log("Using \(address)")
    }
    guard let device = IOBluetoothDevice(addressString: address) else {
        log("Device \(address) not found"); return 1
    }
    log("Device: \(device.name ?? "?") \(device.addressString ?? "?") connected=\(device.isConnected()) paired=\(device.isPaired())")
    let probe = Probe(device: device)

    let r = device.performSDPQuery(probe)
    log("performSDPQuery returned \(r)")
    spin(15) { probe.sdpDone }
    let rfcommServices = probe.dumpServices()

    var target: UInt8? = forcedChannel
    if target == nil {
        // Prefer the SPP UUID, then any vendor (128-bit non-base) UUID with RFCOMM.
        let spp = "00001101-0000-1000-8000-00805F9B34FB"
        if let s = rfcommServices.first(where: { $0.uuids.contains(spp) }) { target = s.channel }
        else if let s = rfcommServices.first(where: { $0.uuids.contains { !$0.hasSuffix("-0000-1000-8000-00805F9B34FB") } }) { target = s.channel }
    }
    guard let ch = target else { log("No candidate RFCOMM channel"); return 2 }
    log("Opening RFCOMM channel \(ch)")

    var channel: IOBluetoothRFCOMMChannel?
    let openRes = device.openRFCOMMChannelSync(&channel, withChannelID: ch, delegate: probe)
    log("openRFCOMMChannelSync -> \(openRes) (0x\(String(UInt32(bitPattern: openRes), radix: 16))) open=\(channel?.isOpen() ?? false) mtu=\(channel?.getMTU() ?? 0)")
    guard openRes == kIOReturnSuccess, let channel else { return 3 }
    probe.channel = channel

    spin(0.5)
    let frame = buildFrame(service: 0x01, command: 0x08, tlv: [(1, []), (2, []), (3, [])])
    log("TX \(frame.count)B: \(hex(frame))")
    var buf = frame
    let w = channel.writeSync(&buf, length: UInt16(buf.count))
    log("writeSync -> \(w)")
    spin(5)

    log("Closing RFCOMM channel (device link left untouched)")
    channel.setDelegate(nil)
    channel.close()
    spin(0.5)
    log("Device still connected=\(device.isConnected())")
    return 0
}

exit(runProbe())
