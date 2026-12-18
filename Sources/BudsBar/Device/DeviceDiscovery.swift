import Foundation
import IOBluetooth

/// Lists paired Huawei / Honor earbuds (see `DeviceMatching`) and reports
/// when one of them connects.
///
/// It only reads the paired-device list and cached properties (name, class,
/// cached SDP records); it never queries the device, opens, closes or
/// changes any connection. A connect event is handled only after macOS set
/// up the audio profiles (or a timeout), like the control channel (see
/// `ConnectGate`), so nothing BudsBar does runs alongside that setup.
@MainActor
final class DeviceDiscovery: ObservableObject {
    /// Candidate earbuds, best first.
    @Published private(set) var candidates: [PairedDeviceInfo] = []
    /// True once the first scan finished.
    @Published private(set) var hasScanned = false

    /// Called after a scan started by `rescan()` (also on start and when a
    /// candidate disconnects).
    var onScan: (() -> Void)?
    /// Called with the normalized address when a candidate connects (instead
    /// of `onScan`).
    var onCandidateConnected: ((String) -> Void)?

    /// Used to wait for the audio device of a connecting candidate.
    var audioWatcher: AudioDeviceWatcher?
    var audioTimeout: TimeInterval = 15
    var settleDelay: TimeInterval = 1.5

    private var connectNotification: IOBluetoothUserNotification?
    private var pendingConnects: [String: Task<Void, Never>] = [:]
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private lazy var observer = NotificationObserver(owner: self)

    func start() {
        guard connectNotification == nil else { return }
        rescan()
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: observer,
            selector: #selector(NotificationObserver.deviceDidConnect(_:device:))
        )
    }

    /// Re-reads the paired devices.
    func rescan() {
        scan()
        onScan?()
    }

    private func scan() {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let infos = paired.compactMap(Self.info(for:))
        candidates = DeviceMatching.candidates(from: infos)
        hasScanned = true
        Log.file("discovery", "paired: \(infos.count), candidates: \(candidates.map { "\($0.name) [\($0.address)] connected=\($0.isConnected)" })")
        watchDisconnects(of: paired)
    }

    /// Sample candidates for the UI preview; never touches Bluetooth.
    func loadPreview(_ candidates: [PairedDeviceInfo]) {
        self.candidates = candidates
        hasScanned = true
    }

    func candidate(_ address: String) -> PairedDeviceInfo? {
        let address = DeviceMatching.normalize(address)
        return candidates.first { $0.address == address }
    }

    static func info(for device: IOBluetoothDevice) -> PairedDeviceInfo? {
        guard let raw = device.addressString else { return nil }
        // Major class 0x04 = audio/video; minor 0x01 headset, 0x02 hands-free,
        // 0x06 headphones.
        let isHeadphones = device.deviceClassMajor == 0x04 && [0x01, 0x02, 0x06].contains(device.deviceClassMinor)
        return PairedDeviceInfo(
            address: DeviceMatching.normalize(raw),
            name: device.name ?? device.nameOrAddress ?? raw,
            isConnected: device.isConnected(),
            lastAccess: device.recentAccessDate(),
            isHeadphones: isHeadphones,
            hasSerialPort: device.getServiceRecord(for: RFCOMMTransport.sppUUID) != nil
        )
    }

    /// Keeps the connected state of the candidates current.
    private func watchDisconnects(of devices: [IOBluetoothDevice]) {
        for note in disconnectNotifications.values { note.unregister() }
        disconnectNotifications = [:]
        for device in devices {
            guard let raw = device.addressString, device.isConnected() else { continue }
            let address = DeviceMatching.normalize(raw)
            guard candidate(address) != nil else { continue }
            disconnectNotifications[address] = device.register(
                forDisconnectNotification: observer,
                selector: #selector(NotificationObserver.deviceDidDisconnect(_:device:))
            )
        }
    }

    fileprivate func handleConnected(_ address: String) {
        pendingConnects[address]?.cancel()
        pendingConnects[address] = Task { [weak self] in
            guard let self else { return }
            let started = Date()
            let audio = await self.audioWatcher?.waitForDevice(address, timeout: self.audioTimeout) ?? false
            guard !Task.isCancelled else { return }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Log.file("discovery", "\(address) connected: audio \(audio ? "appeared" : "not seen") after \(ms) ms")
            try? await Task.sleep(nanoseconds: UInt64(self.settleDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.pendingConnects[address] = nil
            self.connectSettled(address)
        }
    }

    private func connectSettled(_ address: String) {
        scan()
        if candidate(address) != nil {
            onCandidateConnected?(address)
        } else {
            onScan?()
        }
    }

    fileprivate func handleDisconnected() {
        // The device may still report itself as connected while the
        // notification is delivered.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.rescan() }
    }
}

/// Target object for IOBluetooth notifications (which need an NSObject).
private final class NotificationObserver: NSObject {
    nonisolated(unsafe) weak var owner: DeviceDiscovery?

    init(owner: DeviceDiscovery) {
        self.owner = owner
    }

    // IOBluetooth may post these notifications on a background queue.
    @objc nonisolated func deviceDidConnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let raw = device.addressString else { return }
        let address = DeviceMatching.normalize(raw)
        onMain { $0.handleConnected(address) }
    }

    @objc nonisolated func deviceDidDisconnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        onMain { $0.handleDisconnected() }
    }

    nonisolated private func onMain(_ body: @escaping @MainActor (DeviceDiscovery) -> Void) {
        nonisolated(unsafe) let observer = self
        if Thread.isMainThread {
            MainActor.assumeIsolated { if let owner = observer.owner { body(owner) } }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { if let owner = observer.owner { body(owner) } } }
        }
    }
}
