import Foundation
import IOBluetooth

/// Byte-level RFCOMM transport to a paired Bluetooth Classic device.
///
/// - Finds the RFCOMM channel of a service (default: Serial Port Profile, which
///   Huawei earbuds use for their control protocol) via SDP.
/// - Delivers received bytes through `onData` and the `received` stream.
/// - Opens the channel only while `setOpenAllowed(true)` is in effect. The
///   owner (`BudsModel` with `ConnectGate`) allows it once macOS finished
///   setting up the audio profiles of a freshly connected device; opening
///   RFCOMM (or querying SDP) during that setup can leave the earbuds
///   connected without audio.
/// - Reconnects with backoff when the channel drops or an open fails while
///   opening is allowed.
///
/// It never touches the baseband/audio link: only the RFCOMM channel opened
/// here is ever closed. IOBluetooth calls delegates on the main run loop, so
/// the whole type is main-actor bound.
@MainActor
final class RFCOMMTransport: NSObject {
    enum State: Equatable {
        case idle
        case connecting
        case connected(channelID: UInt8)
        case waitingForDevice
        /// The device is connected, but its audio profiles are still coming
        /// up (see `setOpenAllowed`).
        case waitingForAudio
        case failed(String)
    }

    enum TransportError: Error, LocalizedError {
        case noDevice
        case deviceNotFound(String)
        case deviceNotConnected
        case serviceNotFound
        case sdpFailed(IOReturn)
        case openFailed(IOReturn)
        case notConnected
        case writeFailed(IOReturn)
        case superseded
        case waitingForAudio

        var errorDescription: String? {
            switch self {
            case .noDevice: "No earbuds selected"
            case .deviceNotFound(let a): "Device \(a) is not paired"
            case .deviceNotConnected: "Device is not connected"
            case .serviceNotFound: "Control service not found in SDP records"
            case .sdpFailed(let r): "SDP query failed (\(Self.hex(r)))"
            case .openFailed(let r): "RFCOMM open failed (\(Self.hex(r)))"
            case .notConnected: "RFCOMM channel is not open"
            case .writeFailed(let r): "RFCOMM write failed (\(Self.hex(r)))"
            case .superseded: "Another device was selected"
            case .waitingForAudio: "Waiting for the audio connection"
            }
        }

        private static func hex(_ r: IOReturn) -> String {
            "0x" + String(UInt32(bitPattern: r), radix: 16)
        }
    }

    /// Serial Port Profile service class.
    static let sppUUID = IOBluetoothSDPUUID(uuid16: 0x1101)!

    /// Address of the device to talk to; nil when no device is selected.
    private(set) var address: String?
    private let serviceUUID: IOBluetoothSDPUUID
    /// Used when SDP does not reveal the service (observed: SPP on channel 1).
    private let fallbackChannelID: UInt8?

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    var onStateChange: ((State) -> Void)?
    var onData: ((Data) -> Void)?

    /// Stream of received byte chunks (not frame-aligned).
    let received: AsyncStream<Data>
    private let receivedContinuation: AsyncStream<Data>.Continuation

    var autoReconnect = true
    /// Reports whether macOS has an audio device for the earbuds. An SDP
    /// query is only made when it does (and no record is cached).
    var isAudioReady: (() -> Bool)?
    /// Set by the owner's `ConnectGate`; while false nothing is opened.
    private(set) var openAllowed = false
    private var wantsConnection = false
    private var isOpening = false
    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var sdpContinuation: CheckedContinuation<IOReturn, Never>?
    private var disconnectNotification: IOBluetoothUserNotification?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    /// Bumped when the address changes, so a connect still running for the
    /// old device does not report its result.
    private var generation = 0

    init(address: String?, serviceUUID: IOBluetoothSDPUUID = RFCOMMTransport.sppUUID, fallbackChannelID: UInt8? = 1) {
        self.address = address
        self.serviceUUID = serviceUUID
        self.fallbackChannelID = fallbackChannelID
        (received, receivedContinuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(256))
        super.init()
    }

    // MARK: - Public API

    /// Opens the RFCOMM channel and keeps it open (reconnecting) until `disconnect()`.
    /// While opening is not allowed it returns (throwing `waitingForAudio`)
    /// and the channel opens as soon as `setOpenAllowed(true)` is called.
    /// Failures that can be retried are retried with backoff.
    func connect() async throws {
        wantsConnection = true
        do {
            try await openChannel()
        } catch {
            if Self.isRetryable(error) { scheduleReconnect() }
            throw error
        }
    }

    /// Allows or forbids opening the channel. Allowing it opens the channel
    /// right away if a connection is wanted. Forbidding it stops pending
    /// reconnects; an open channel is left alone (it closes with the link).
    func setOpenAllowed(_ allowed: Bool) {
        guard allowed != openAllowed else { return }
        openAllowed = allowed
        Log.transport.info("Open allowed: \(allowed)")
        Log.file("transport", "open allowed: \(allowed)")
        guard wantsConnection, !isConnected else { return }
        if allowed {
            reconnectAttempt = 0
            scheduleReconnect(delay: 0)
        } else {
            reconnectTask?.cancel()
            reconnectTask = nil
            let linked = address.flatMap { IOBluetoothDevice(addressString: $0) }?.isConnected() ?? false
            state = linked ? .waitingForAudio : .waitingForDevice
        }
    }

    /// Closes only our RFCOMM channel. The audio link stays up.
    func disconnect() {
        wantsConnection = false
        reconnectTask?.cancel()
        reconnectTask = nil
        closeChannel()
        state = .idle
    }

    var isConnected: Bool { channel?.isOpen() ?? false }

    /// Points the transport at another device. Closes only our RFCOMM
    /// channel to the old device (its Bluetooth link is left alone); call
    /// `connect()` afterwards to open the new one.
    func setAddress(_ newAddress: String?) {
        let normalized = newAddress.map { $0.lowercased().replacingOccurrences(of: ":", with: "-") }
        guard normalized != normalizedAddress else { return }
        disconnect()
        failPendingWrites()
        // Fail a connect still in flight for the old device.
        generation += 1
        if let cont = openContinuation {
            openContinuation = nil
            cont.resume(throwing: TransportError.superseded)
        }
        handleSDPComplete(kIOReturnAborted)
        device = nil
        address = newAddress
        // The owner re-evaluates its gate for the new device.
        openAllowed = false
    }

    /// Writes bytes, split into MTU-sized chunks; resumes when every chunk is
    /// written. A failed write means the channel is dead (e.g. after the
    /// earbuds were re-paired): it is closed and reopened.
    func send(_ data: Data) async throws {
        guard let channel, channel.isOpen() else { throw TransportError.notConnected }
        let mtu = max(Int(channel.getMTU()), 1)
        var offset = 0
        while offset < data.count {
            let chunk = data.subdata(in: offset..<min(offset + mtu, data.count))
            do {
                try await write(chunk, on: channel)
            } catch {
                // Only if the failed write went to the channel still in use
                // (not one we closed meanwhile).
                if channel === self.channel { channelDead(reason: error.localizedDescription) }
                throw error
            }
            offset += chunk.count
        }
    }

    /// The open channel no longer works (write failed, reads keep timing
    /// out): closes our RFCOMM channel and reopens it through the normal
    /// gated reconnect with backoff. The device's Bluetooth link is never
    /// touched. The device object is looked up again on reopen, since
    /// re-pairing creates a new pairing record.
    func channelDead(reason: String) {
        guard channel != nil else { return }
        Log.transport.error("Control channel dead (\(reason, privacy: .public)); reopening")
        Log.file("transport", "control channel dead (\(reason)); reopening")
        closeChannel()
        failPendingWrites()
        device = nil
        guard wantsConnection else {
            state = .idle
            return
        }
        let linked = address.flatMap { IOBluetoothDevice(addressString: $0) }?.isConnected() ?? false
        guard linked else {
            state = .waitingForDevice
            return
        }
        state = openAllowed ? .connecting : .waitingForAudio
        scheduleReconnect()
    }

    /// The owner saw the Bluetooth link go down. Drops our channel in case
    /// IOBluetooth did not report it closed (it can stay "open" across an
    /// unpair / re-pair), so the next link-up opens a fresh one.
    func linkWentDown() {
        handleDeviceDisconnected()
    }

    /// Debug (`--simulate-channel-drop`): treats the open channel as dead.
    func simulateChannelDrop() {
        channelDead(reason: "simulated drop")
    }

    // MARK: - Connection

    private func openChannel() async throws {
        guard let address else {
            state = .idle
            throw TransportError.noDevice
        }
        guard let device = IOBluetoothDevice(addressString: address), device.isPaired() else {
            state = .failed("not paired")
            throw TransportError.deviceNotFound(address)
        }
        self.device = device
        guard device.isConnected() else {
            state = .waitingForDevice
            throw TransportError.deviceNotConnected
        }
        if isConnected { return }
        guard openAllowed else {
            state = .waitingForAudio
            throw TransportError.waitingForAudio
        }
        // Another open is already running; it reports the result.
        guard !isOpening else { return }

        isOpening = true
        defer { isOpening = false }
        state = .connecting
        let attempt = generation
        let started = Date()
        do {
            let channelID = try await resolveChannelID(on: device)
            guard attempt == generation else { throw TransportError.superseded }
            Log.transport.info("RFCOMM open start (channel \(channelID))")
            Log.file("transport", "RFCOMM open start (channel \(channelID))")
            try await open(channelID: channelID, on: device)
            guard attempt == generation else { throw TransportError.superseded }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Log.transport.info("RFCOMM open finished: ok (\(ms) ms)")
            Log.file("transport", "RFCOMM open finished: ok (\(ms) ms)")
            // `reconnectAttempt` is reset when data arrives, so a channel
            // that opens but is dead right away still backs off.
            state = .connected(channelID: channelID)
            registerDisconnectNotification(for: device)
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Log.transport.info("RFCOMM open finished: \(error.localizedDescription, privacy: .public) (\(ms) ms)")
            Log.file("transport", "RFCOMM open finished: \(error.localizedDescription) (\(ms) ms)")
            // A superseded attempt belongs to the previous device: leave the
            // state to the new one.
            if attempt == generation { state = .failed(error.localizedDescription) }
            throw error
        }
    }

    /// Uses the SDP record macOS cached at pairing time. A live SDP query is
    /// made only when there is no cached record and the audio profiles are
    /// already up, so it cannot interfere with their setup; otherwise the
    /// fallback channel is used.
    private func resolveChannelID(on device: IOBluetoothDevice) async throws -> UInt8 {
        if let id = channelID(in: device) {
            Log.file("transport", "channel \(id) from cached SDP record")
            return id
        }
        guard isAudioReady?() == true else {
            if let fallbackChannelID {
                Log.file("transport", "no cached SDP record, audio not ready: fallback channel \(fallbackChannelID)")
                return fallbackChannelID
            }
            throw TransportError.serviceNotFound
        }
        Log.file("transport", "no cached SDP record: querying SDP")
        let status = await withCheckedContinuation { cont in
            sdpContinuation = cont
            let r = device.performSDPQuery(self, uuids: [serviceUUID])
            if r != kIOReturnSuccess {
                sdpContinuation = nil
                cont.resume(returning: r)
            }
        }
        if let id = channelID(in: device) { return id }
        if let fallbackChannelID { return fallbackChannelID }
        if status != kIOReturnSuccess { throw TransportError.sdpFailed(status) }
        throw TransportError.serviceNotFound
    }

    private func channelID(in device: IOBluetoothDevice) -> UInt8? {
        guard let record = device.getServiceRecord(for: serviceUUID) else { return nil }
        var id: BluetoothRFCOMMChannelID = 0
        return record.getRFCOMMChannelID(&id) == kIOReturnSuccess ? id : nil
    }

    private func open(channelID: UInt8, on device: IOBluetoothDevice) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            openContinuation = cont
            var newChannel: IOBluetoothRFCOMMChannel?
            let r = device.openRFCOMMChannelAsync(&newChannel, withChannelID: channelID, delegate: self)
            if r == kIOReturnSuccess {
                channel = newChannel
            } else {
                openContinuation = nil
                cont.resume(throwing: TransportError.openFailed(r))
            }
        }
    }

    private func closeChannel() {
        guard let channel else { return }
        self.channel = nil
        channel.setDelegate(nil)
        channel.close()
        disconnectNotification?.unregister()
        disconnectNotification = nil
    }

    // MARK: - Writing

    private var pendingWrites: [Int: CheckedContinuation<Void, Error>] = [:]
    private var pendingBuffers: [Int: UnsafeMutableRawPointer] = [:]
    private var nextWriteID = 1

    private func write(_ chunk: Data, on channel: IOBluetoothRFCOMMChannel) async throws {
        // writeAsync needs the buffer to stay valid until the completion callback.
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk.count, alignment: 1)
        chunk.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: chunk.count)
        let id = nextWriteID
        nextWriteID += 1
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pendingWrites[id] = cont
            pendingBuffers[id] = buffer
            let r = channel.writeAsync(buffer, length: UInt16(chunk.count), refcon: UnsafeMutableRawPointer(bitPattern: id))
            if r != kIOReturnSuccess {
                finishWrite(id: id, status: r)
            }
        }
    }

    private func finishWrite(id: Int, status: IOReturn) {
        pendingBuffers.removeValue(forKey: id)?.deallocate()
        guard let cont = pendingWrites.removeValue(forKey: id) else { return }
        if status == kIOReturnSuccess { cont.resume() } else { cont.resume(throwing: TransportError.writeFailed(status)) }
    }

    private func failPendingWrites() {
        for id in Array(pendingWrites.keys) { finishWrite(id: id, status: kIOReturnNotOpen) }
    }

    // MARK: - Reconnect

    private func registerDisconnectNotification(for device: IOBluetoothDevice) {
        disconnectNotification?.unregister()
        disconnectNotification = device.register(forDisconnectNotification: self, selector: #selector(deviceDidDisconnect(_:device:)))
    }

    // IOBluetooth may post this notification on a background queue.
    @objc nonisolated private func deviceDidDisconnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        Self.onMain({ $0.handleDeviceDisconnected() }, with: self)
    }

    private func handleDeviceDisconnected() {
        reconnectTask?.cancel()
        device = nil
        closeChannel()
        failPendingWrites()
        if wantsConnection { state = .waitingForDevice }
    }

    private var normalizedAddress: String? {
        address.map { $0.lowercased().replacingOccurrences(of: ":", with: "-") }
    }

    /// Errors worth another attempt while the device stays connected. The
    /// others resolve through `setOpenAllowed` (link and audio up again) or a
    /// new `connect()`.
    private static func isRetryable(_ error: Error) -> Bool {
        switch error as? TransportError {
        case .deviceNotConnected, .waitingForAudio, .superseded, .noDevice: false
        default: true
        }
    }

    /// Retries with backoff (2, 4, 8, 16, 30 s). Never runs while opening is
    /// not allowed: `setOpenAllowed(true)` starts the next attempt.
    private func scheduleReconnect(delay: Double? = nil) {
        guard wantsConnection, autoReconnect, openAllowed else { return }
        reconnectTask?.cancel()
        let wait = delay ?? min(30, 2 * pow(2, Double(reconnectAttempt)))
        reconnectAttempt += 1
        Log.file("transport", "reconnect in \(wait) s (attempt \(reconnectAttempt))")
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled, self.wantsConnection, self.openAllowed, !self.isConnected else { return }
            do {
                try await self.openChannel()
            } catch {
                if Self.isRetryable(error) { self.scheduleReconnect() }
            }
        }
    }

    // MARK: - Channel events (called on the main run loop)

    fileprivate func handleData(_ data: Data) {
        reconnectAttempt = 0
        onData?(data)
        receivedContinuation.yield(data)
    }

    fileprivate func handleOpenComplete(_ status: IOReturn) {
        guard let cont = openContinuation else { return }
        openContinuation = nil
        if status == kIOReturnSuccess {
            cont.resume()
        } else {
            channel = nil
            cont.resume(throwing: TransportError.openFailed(status))
        }
    }

    fileprivate func handleClosed(_ closed: IOBluetoothRFCOMMChannel) {
        guard closed === channel else { return }
        channel = nil
        failPendingWrites()
        handleOpenComplete(kIOReturnNotOpen)
        guard wantsConnection else { return }
        if device?.isConnected() == true {
            state = openAllowed ? .connecting : .waitingForAudio
            scheduleReconnect()
        } else {
            state = .waitingForDevice
        }
    }

    fileprivate func handleSDPComplete(_ status: IOReturn) {
        sdpContinuation?.resume(returning: status)
        sdpContinuation = nil
    }
}

// MARK: - IOBluetooth delegates

extension RFCOMMTransport {
    /// Runs `body` on the main actor: inline when already on the main thread
    /// (keeps callback order), otherwise via the main queue.
    nonisolated fileprivate static func onMain(_ body: @escaping @MainActor (RFCOMMTransport) -> Void, with transport: RFCOMMTransport) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(transport) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { body(transport) } }
        }
    }
}

extension RFCOMMTransport: IOBluetoothRFCOMMChannelDelegate {
    nonisolated func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        let data = Data(bytes: dataPointer, count: dataLength)
        Self.onMain({ $0.handleData(data) }, with: self)
    }

    nonisolated func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        Self.onMain({ $0.handleOpenComplete(error) }, with: self)
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        nonisolated(unsafe) let closed = rfcommChannel!
        Self.onMain({ $0.handleClosed(closed) }, with: self)
    }

    nonisolated func rfcommChannelWriteComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn) {
        let id = Int(bitPattern: refcon)
        Self.onMain({ $0.finishWrite(id: id, status: error) }, with: self)
    }

    // Informal IOBluetoothDeviceAsyncCallbacks method used by performSDPQuery.
    @objc nonisolated func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        Self.onMain({ $0.handleSDPComplete(status) }, with: self)
    }
}
