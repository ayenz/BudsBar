import Foundation
import IOBluetooth

/// Watches the Bluetooth link of one device (the audio connection made by
/// macOS), independent of BudsBar's own RFCOMM control channel.
///
/// It only listens: it never opens, closes or changes any connection.
@MainActor
final class DeviceLinkMonitor: NSObject {
    /// Called with the new link state. `isEvent` is false for the initial
    /// state reported by `start()`, true for a real connect or disconnect.
    var onChange: ((_ isUp: Bool, _ isEvent: Bool) -> Void)?

    private(set) var isUp = false
    private var normalizedAddress: String?
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotification: IOBluetoothUserNotification?

    init(address: String?) {
        normalizedAddress = address.map(Self.normalize)
        super.init()
    }

    func start() {
        guard connectNotification == nil else { return }
        readInitialState()
        // IOBluetooth also reports devices that are already connected right
        // after registering; `handleConnected` ignores those because `isUp`
        // is already true.
        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceDidConnect(_:device:)))
    }

    /// Follows another device. Reports its current state as a non-event.
    func setAddress(_ address: String?) {
        let normalized = address.map(Self.normalize)
        guard normalized != normalizedAddress else { return }
        normalizedAddress = normalized
        disconnectNotification?.unregister()
        disconnectNotification = nil
        readInitialState()
    }

    private func readInitialState() {
        let device = normalizedAddress.flatMap { IOBluetoothDevice(addressString: $0) }
        isUp = device?.isConnected() ?? false
        if isUp, let device { watchDisconnect(of: device) }
        onChange?(isUp, false)
    }

    private func watchDisconnect(of device: IOBluetoothDevice) {
        disconnectNotification?.unregister()
        disconnectNotification = device.register(forDisconnectNotification: self, selector: #selector(deviceDidDisconnect(_:device:)))
    }

    private func handleConnected(_ device: IOBluetoothDevice) {
        guard let normalizedAddress, Self.normalize(device.addressString ?? "") == normalizedAddress, !isUp else { return }
        isUp = true
        watchDisconnect(of: device)
        onChange?(true, true)
    }

    private func handleDisconnected() {
        disconnectNotification?.unregister()
        disconnectNotification = nil
        guard isUp else { return }
        isUp = false
        onChange?(false, true)
    }

    nonisolated private static func normalize(_ address: String) -> String {
        DeviceMatching.normalize(address)
    }

    // IOBluetooth may post these notifications on a background queue.
    @objc nonisolated private func deviceDidConnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        nonisolated(unsafe) let device = device
        Self.onMain(self) { $0.handleConnected(device) }
    }

    @objc nonisolated private func deviceDidDisconnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = Self.normalize(device.addressString ?? "")
        Self.onMain(self) { monitor in
            // Ignore a late notification for a device that is no longer followed.
            guard address == monitor.normalizedAddress else { return }
            monitor.handleDisconnected()
        }
    }

    nonisolated private static func onMain(_ monitor: DeviceLinkMonitor, _ body: @escaping @MainActor (DeviceLinkMonitor) -> Void) {
        nonisolated(unsafe) let monitor = monitor
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(monitor) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { body(monitor) } }
        }
    }
}
