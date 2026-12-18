import Foundation

/// A paired Bluetooth device as seen by device discovery, reduced to the
/// facts the matching rules need. Plain data, so the rules can be tested
/// without Bluetooth.
struct PairedDeviceInfo: Equatable, Identifiable {
    /// Normalized address (`aa-bb-cc-dd-ee-ff`, see `DeviceMatching.normalize`).
    var address: String
    var name: String
    var isConnected: Bool
    /// Last time macOS talked to the device (`recentAccessDate`).
    var lastAccess: Date?
    /// Major class audio/video with a headphone-like minor class.
    var isHeadphones: Bool
    /// The cached SDP records include a Serial Port Profile (0x1101) service.
    var hasSerialPort: Bool

    var id: String { address }
}

/// Rules that pick Huawei / Honor earbuds out of the paired devices.
enum DeviceMatching {
    /// Factory names of Huawei and Honor earbuds contain one of these words.
    static let namePattern = try! NSRegularExpression(pattern: "huawei|freebuds|freeclip|freelace|honor", options: [.caseInsensitive])

    static func nameMatches(_ name: String) -> Bool {
        namePattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// A device qualifies by name, or (for devices renamed by the user) as a
    /// headphone that offers the Serial Port Profile Huawei earbuds use for
    /// their control protocol.
    static func isCandidate(_ device: PairedDeviceInfo) -> Bool {
        nameMatches(device.name) || (device.isHeadphones && device.hasSerialPort)
    }

    /// Candidates, best first: connected devices, then devices matched by
    /// name (more likely Huawei than an SPP-only match), then the most
    /// recently used.
    static func candidates(from devices: [PairedDeviceInfo]) -> [PairedDeviceInfo] {
        devices.filter(isCandidate).sorted { a, b in
            if a.isConnected != b.isConnected { return a.isConnected }
            let an = nameMatches(a.name), bn = nameMatches(b.name)
            if an != bn { return an }
            switch (a.lastAccess, b.lastAccess) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.address < b.address
            }
        }
    }

    /// The device to use.
    ///
    /// - `pinned`: chosen by the user in Settings (nil = automatic). Used
    ///   while it is still a candidate.
    /// - `current`: the device in use (or remembered from the last run).
    ///   Kept while it is a candidate, unless it is not connected and
    ///   another candidate is.
    /// - Otherwise the best candidate; nil when there is none.
    static func resolve(pinned: String?, current: String?, candidates: [PairedDeviceInfo]) -> String? {
        if let pinned = pinned.map(normalize), candidates.contains(where: { $0.address == pinned }) {
            return pinned
        }
        let best = candidates.first
        if let current = current.map(normalize), let device = candidates.first(where: { $0.address == current }) {
            if !device.isConnected, let best, best.isConnected { return best.address }
            return current
        }
        return best?.address
    }

    /// Whether to switch to `connected` (a device that just connected) in
    /// automatic mode: only if it is a candidate, and nothing usable is
    /// selected (no current device, or the current one is not connected).
    static func shouldAdopt(_ connected: String, pinned: String?, current: String?, candidates: [PairedDeviceInfo]) -> Bool {
        let connected = normalize(connected)
        if let pinned = pinned.map(normalize), candidates.contains(where: { $0.address == pinned }) { return false }
        guard candidates.contains(where: { $0.address == connected }) else { return false }
        guard let current = current.map(normalize), current != connected else { return current == nil }
        return candidates.first(where: { $0.address == current })?.isConnected != true
    }

    /// Lower case with `-` separators, the form IOBluetooth reports.
    static func normalize(_ address: String) -> String {
        address.lowercased().replacingOccurrences(of: ":", with: "-")
    }

    /// True if a CoreAudio device UID belongs to the Bluetooth device with
    /// `address`. macOS names Bluetooth audio devices after the address,
    /// e.g. `12-34-56-78-9A-BC:output` and `12-34-56-78-9A-BC:input`; the
    /// comparison ignores case and separators.
    static func audioUID(_ uid: String, matches address: String) -> Bool {
        let wanted = hexDigits(address)
        guard wanted.count == 12 else { return false }
        return hexDigits(uid).contains(wanted)
    }

    private static func hexDigits(_ s: String) -> String {
        String(s.lowercased().filter(\.isHexDigit))
    }
}
