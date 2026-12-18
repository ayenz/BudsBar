import CoreAudio
import Foundation

/// Watches the CoreAudio device list for the audio device macOS creates when
/// the A2DP / HFP profiles of a Bluetooth headset come up.
///
/// It only reads CoreAudio properties; it never touches Bluetooth.
@MainActor
final class AudioDeviceWatcher {
    /// Called on the main thread when the device list changes.
    var onChange: (() -> Void)?

    private var listener: AudioObjectPropertyListenerBlock?
    private var waiters: [Int: (address: String, cont: CheckedContinuation<Bool, Never>)] = [:]
    private var nextWaiterID = 0

    private static var devicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    func start() {
        guard listener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Delivered on the main queue (see below).
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
        var address = Self.devicesAddress
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        if status == noErr {
            listener = block
        } else {
            Log.model.error("CoreAudio device listener failed: \(status)")
            Log.file("audio", "device listener failed: \(status)")
        }
    }

    private func devicesChanged() {
        for (id, waiter) in waiters where Self.hasDevice(for: waiter.address) {
            resumeWaiter(id, with: true)
        }
        onChange?()
    }

    /// Waits until an audio device for `address` exists. Returns false when
    /// `timeout` passes first (or the task is cancelled).
    func waitForDevice(_ address: String, timeout: TimeInterval) async -> Bool {
        if Self.hasDevice(for: address) { return true }
        nextWaiterID += 1
        let id = nextWaiterID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                waiters[id] = (address, cont)
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    MainActor.assumeIsolated { self?.resumeWaiter(id, with: false) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resumeWaiter(id, with: false) }
        }
    }

    private func resumeWaiter(_ id: Int, with value: Bool) {
        waiters.removeValue(forKey: id)?.cont.resume(returning: value)
    }

    // MARK: CoreAudio queries

    /// True if CoreAudio has a Bluetooth audio device (input or output) for
    /// the Bluetooth device with `address`.
    static func hasDevice(for address: String) -> Bool {
        deviceUIDs(bluetoothOnly: true).contains { DeviceMatching.audioUID($0, matches: address) }
    }

    /// UIDs of the current audio devices.
    static func deviceUIDs(bluetoothOnly: Bool) -> [String] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = devicesAddress
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            if bluetoothOnly {
                let transport = transportType(of: id)
                guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else { return nil }
            }
            return uid(of: id)
        }
    }

    private static func transportType(of id: AudioObjectID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func uid(of id: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
