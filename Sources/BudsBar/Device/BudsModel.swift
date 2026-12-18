import Foundation
import IOBluetooth

/// App state for one pair of earbuds. All values are nil until read from the
/// device; a nil value after a full read means the feature is unsupported and
/// its UI is hidden.
@MainActor
final class BudsModel: ObservableObject {
    enum Connection: Equatable {
        case idle
        case waitingForDevice
        case connecting
        case connected
        case failed(String)
        /// No Huawei earbuds are paired with this Mac.
        case noDevice

        var title: String {
            switch self {
            case .idle: "Not connected"
            case .noDevice: "No earbuds paired"
            case .waitingForDevice: "Earbuds not connected"
            case .connecting: "Connecting…"
            case .connected: "Connected"
            case .failed(let why): "Error: \(why)"
            }
        }
    }

    @Published private(set) var connection: Connection = .idle
    @Published private(set) var deviceName = "Earbuds"
    /// Bluetooth address of the selected earbuds (normalized); nil while no
    /// earbuds are paired.
    @Published private(set) var address: String?
    @Published private(set) var info: DeviceInfo?
    @Published private(set) var battery: BatteryStatus?
    @Published private(set) var anc: ANCState?
    @Published private(set) var gestures: [GestureKind: GestureSettings] = [:]
    @Published private(set) var ancCycle: ANCCycleSettings?
    @Published private(set) var eq: EQState?
    @Published private(set) var lowLatency: Bool?
    /// True while a write + confirming re-read is running.
    @Published private(set) var isWriting = false
    @Published private(set) var lastError: String?
    /// Set when a full read finished (used by the self test).
    @Published private(set) var initialReadDone = false

    /// ANC levels are shown only if the device reports a known level while
    /// noise cancellation is on.
    @Published private(set) var supportsANCLevels = false

    /// True while the earbuds' Bluetooth link to the Mac is up (audio
    /// connection), whether or not the control channel is open.
    @Published private(set) var isLinkUp = false
    /// Called when the Bluetooth link comes up while the app is running (not
    /// for a link that was already up at launch).
    var onLinkConnected: (() -> Void)?
    private var linkMonitor: DeviceLinkMonitor?
    /// Holds the control channel back while macOS sets up the audio
    /// profiles of freshly connected earbuds.
    private var gate = ConnectGate()
    private var gateTimer: Task<Void, Never>?
    private let audioWatcher = AudioDeviceWatcher()
    /// Keeps the Mac microphone as default input ("Use Mac microphone").
    private let inputGuard = InputDeviceGuard()

    let client: BudsClient
    /// Paired Huawei earbuds; the model follows one of them.
    let discovery = DeviceDiscovery()
    /// True for a model filled with sample data (UI previews and screenshots).
    /// Such a model never opens the Bluetooth channel or writes anything.
    private(set) var isPreview = false
    private var batteryTimer: Timer?
    private var readAllTask: Task<Void, Never>?
    /// User EQ presets seen so far, so one can be re-selected by id.
    private var customEQCache: [UInt8: CustomEQ] = [:]

    /// Does not touch Bluetooth; `start()` picks the device.
    init() {
        let transport = RFCOMMTransport(address: nil)
        client = BudsClient(transport: transport)

        transport.onStateChange = { [weak self] state in self?.transportStateChanged(state) }
        transport.isAudioReady = { [weak self] in
            guard let address = self?.address else { return false }
            return AudioDeviceWatcher.hasDevice(for: address)
        }
        client.onNotification = { [weak self] packet in self?.handleNotification(packet) }
    }

    // MARK: Connection

    func start() {
        guard !isPreview else { return }
        audioWatcher.onChange = { [weak self] in self?.audioDevicesChanged() }
        audioWatcher.start()
        inputGuard.start()
        let monitor = DeviceLinkMonitor(address: nil)
        monitor.onChange = { [weak self] isUp, isEvent in
            guard let self else { return }
            self.isLinkUp = isUp
            self.linkChanged(isUp: isUp, isEvent: isEvent)
            if isUp, isEvent { self.onLinkConnected?() }
        }
        linkMonitor = monitor
        monitor.start()
        discovery.audioWatcher = audioWatcher
        discovery.onScan = { [weak self] in self?.applySelection() }
        discovery.onCandidateConnected = { [weak self] address in self?.candidateConnected(address) }
        discovery.start()
    }

    // MARK: Device selection

    /// Address chosen in Settings; nil means automatic.
    private var pinnedAddress: String? {
        let value = UserDefaults.standard.string(forKey: AppSettings.pinnedDevice) ?? ""
        return value.isEmpty ? nil : value
    }

    /// Re-reads the paired devices and picks the earbuds again.
    func rescanDevices() {
        guard !isPreview else { return }
        discovery.rescan()
    }

    /// Picks the device from the Settings choice, the device in use (or the
    /// one remembered from the last run) and the paired candidates.
    func applySelection() {
        guard !isPreview else { return }
        let current = address ?? UserDefaults.standard.string(forKey: AppSettings.deviceAddress)
        let chosen = DeviceMatching.resolve(pinned: pinnedAddress, current: current, candidates: discovery.candidates)
        select(chosen)
    }

    private func candidateConnected(_ connected: String) {
        if DeviceMatching.shouldAdopt(connected, pinned: pinnedAddress, current: address, candidates: discovery.candidates) {
            Log.file("model", "adopting connected device \(connected)")
            select(connected)
            // The link monitor reports a newly followed device as its
            // initial state, so announce the connect here.
            if isLinkUp { onLinkConnected?() }
        } else {
            applySelection()
        }
    }

    /// Switches to `newAddress`. Only the RFCOMM control channel of the old
    /// device is closed; its Bluetooth (audio) link is never touched.
    private func select(_ newAddress: String?) {
        let normalized = newAddress.map(DeviceMatching.normalize)
        if let normalized, let candidate = discovery.candidate(normalized) { deviceName = candidate.name }
        guard normalized != address else {
            if normalized == nil { connection = .noDevice }
            return
        }
        Log.model.info("Selected device: \(normalized ?? "none", privacy: .public)")
        Log.file("model", "selected device \(normalized ?? "none") (was \(address ?? "none"))")
        client.transport.setAddress(normalized)
        client.reset()
        clearDeviceState()
        address = normalized
        inputGuard.address = normalized
        if let normalized { UserDefaults.standard.set(normalized, forKey: AppSettings.deviceAddress) }
        linkMonitor?.setAddress(normalized)
        if normalized == nil {
            deviceName = "Earbuds"
            connection = .noDevice
        } else {
            connect()
        }
    }

    private func clearDeviceState() {
        readAllTask?.cancel()
        readAllTask = nil
        batteryTimer?.invalidate()
        batteryTimer = nil
        info = nil
        battery = nil
        anc = nil
        gestures = [:]
        ancCycle = nil
        eq = nil
        lowLatency = nil
        supportsANCLevels = false
        lastError = nil
        customEQCache = [:]
        initialReadDone = false
    }

    /// "Use Mac microphone" was changed in Settings.
    func microphoneOptionChanged() {
        guard !isPreview else { return }
        inputGuard.optionChanged()
    }

    /// Debug (`--simulate-earbuds-input`): acts as if the earbuds had just
    /// reconnected and macOS made their microphone the default input.
    func simulateEarbudsInput() {
        guard !isPreview else { return }
        inputGuard.simulateEarbudsInput()
    }

    /// Debug (`--simulate-channel-drop`): treats the control channel as dead,
    /// so it is closed and reopened through the normal reconnect path.
    func simulateChannelDrop() {
        guard !isPreview else { return }
        client.transport.simulateChannelDrop()
    }

    /// Debug: behaves as if the earbuds had just connected (`--simulate-connect`).
    func simulateLinkConnect() {
        onLinkConnected?()
    }

    /// Asks the transport to open the control channel. It opens once the
    /// gate allows it and retries failures by itself (with backoff, only
    /// while the gate is open).
    func connect() {
        guard !isPreview else { return }
        guard address != nil else {
            connection = .noDevice
            return
        }
        Task {
            do {
                try await client.transport.connect()
            } catch RFCOMMTransport.TransportError.deviceNotConnected, RFCOMMTransport.TransportError.waitingForAudio {
                // Opens when the link and its audio come up (see the gate).
            } catch RFCOMMTransport.TransportError.superseded, RFCOMMTransport.TransportError.noDevice {
                // Another device was selected meanwhile.
            } catch {
                Log.model.error("Connect failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Connect gate

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func linkChanged(isUp: Bool, isEvent: Bool) {
        guard isUp, let address else {
            if gate.phase != .linkDown {
                Log.model.info("Link down")
                Log.file("gate", "link down")
            }
            gate.linkDown()
            applyGate()
            // Drop our channel even if IOBluetooth did not report it closed.
            client.transport.linkWentDown()
            return
        }
        let audio = AudioDeviceWatcher.hasDevice(for: address)
        gate.linkUp(at: Self.now, audioPresent: audio, isEvent: isEvent)
        let kind = isEvent ? "connect event" : "already up"
        Log.model.info("Link up (\(kind, privacy: .public)), audio device present: \(audio), gate: \(String(describing: self.gate.phase), privacy: .public)")
        Log.file("gate", "link up (\(kind)), audio device present: \(audio), gate: \(gate.phase)")
        applyGate()
    }

    private func audioDevicesChanged() {
        guard gate.isWaitingForAudio, let address, AudioDeviceWatcher.hasDevice(for: address) else { return }
        let now = Self.now
        let ms = gate.elapsedMilliseconds(at: now)
        gate.audioAppeared(at: now)
        Log.model.info("Audio device appeared \(ms) ms after link up")
        Log.file("gate", "audio device appeared \(ms) ms after link up; settling \(gate.settleDelay) s")
        applyGate()
    }

    /// Passes the gate state to the transport and arms the next gate timer.
    private func applyGate() {
        gateTimer?.cancel()
        gateTimer = nil
        if gate.isOpen, !client.transport.openAllowed {
            let reason = gate.openReason.map { String(describing: $0) } ?? "-"
            let ms = gate.elapsedMilliseconds(at: Self.now)
            Log.model.info("Gate open (\(reason, privacy: .public), \(ms) ms after link up)")
            Log.file("gate", "open (\(reason), \(ms) ms after link up)")
            if gate.openReason == .audioTimeout {
                Log.model.error("No audio device for the earbuds within \(self.gate.audioTimeout) s; opening the control channel anyway")
            }
        }
        client.transport.setOpenAllowed(gate.isOpen)
        guard let deadline = gate.nextDeadline else { return }
        gateTimer = Task { [weak self] in
            let wait = max(0, deadline - Self.now)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.gate.advance(to: Self.now)
            self.applyGate()
        }
    }

    /// Reopens only the RFCOMM control channel; the audio link is untouched.
    func reconnect() {
        client.transport.disconnect()
        connect()
    }

    private func transportStateChanged(_ state: RFCOMMTransport.State) {
        Log.model.info("Transport: \(String(describing: state), privacy: .public)")
        Log.file("model", "transport state \(state)")
        switch state {
        case .idle: connection = address == nil ? .noDevice : .idle
        case .connecting: connection = .connecting
        case .waitingForDevice: connection = .waitingForDevice
        case .waitingForAudio: connection = .connecting
        case .failed(let why): connection = .failed(why)
        case .connected:
            connection = .connected
            isLinkUp = true
            // Errors from a previous (dead) channel no longer apply.
            lastError = nil
            if let address, let name = IOBluetoothDevice(addressString: address)?.name { deviceName = name }
            client.reset()
            readAllTask?.cancel()
            readAllTask = Task { await self.readAll() }
            startBatteryTimer()
        }
        if case .connected = state { return }
        batteryTimer?.invalidate()
        batteryTimer = nil
    }

    private func startBatteryTimer() {
        batteryTimer?.invalidate()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshBattery() }
        }
    }

    // MARK: Reading

    /// Reads every feature once. Features that do not answer stay nil (hidden).
    func readAll() async {
        info = await readParsed(DeviceInfo.request, DeviceInfo.parse)
        await refreshBattery()
        await refreshANC()
        for kind in GestureKind.allCases { await refreshGesture(kind) }
        await refreshANCCycle()
        await refreshEQ()
        await refreshLowLatency()
        guard !Task.isCancelled else { return }
        initialReadDone = true
        client.armHealthCheck()
        Log.model.info("Initial read done")
        Log.file("model", "initial read done: \(snapshotDescription)")
        await restoreRememberedSettings()
    }

    /// Writes back settings the earbuds forget on reconnect (see
    /// `RememberedSetting`). Runs once per connection, after the initial
    /// read; a failed write is logged and not retried.
    private func restoreRememberedSettings() async {
        guard let address, !Task.isCancelled else { return }
        let store = RememberedSettingsStore()
        let enabled = AppSettings.bool(AppSettings.restoreSettingsOnConnect)
        let action = SettingRestore.action(remembered: store.bool(.lowLatency, address: address), device: lowLatency, enabled: enabled)
        if case .write(let on) = action {
            await setLowLatency(on)
            guard !Task.isCancelled else { return }
            let result = lowLatency == on ? "confirmed" : "failed"
            Log.model.info("Re-applied low latency: \(on ? "on" : "off", privacy: .public) (\(result, privacy: .public))")
            Log.file("model", "re-applied low latency: \(on ? "on" : "off") (\(result))")
        }
    }

    func refreshBattery() async {
        if let b = await readParsed(BatteryStatus.request, BatteryStatus.parse) { battery = b }
    }

    func refreshANC() async {
        if let a = await readParsed(ANCState.request, ANCState.parse) { applyANC(a) }
    }

    func refreshGesture(_ kind: GestureKind) async {
        if let g = await readParsed(GestureSettings.request(kind), GestureSettings.parse) { gestures[kind] = g }
    }

    func refreshANCCycle() async {
        if let c = await readParsed(ANCCycleSettings.request, ANCCycleSettings.parse) { ancCycle = c }
    }

    func refreshEQ() async {
        if let e = await readParsed(EQState.request, EQState.parse) {
            eq = e
            for preset in e.custom { customEQCache[preset.id] = preset }
        }
    }

    func refreshLowLatency() async {
        if let l = await readParsed(LowLatency.request, LowLatency.parse) { lowLatency = l }
    }

    private func readParsed<T>(_ request: Packet, _ parse: (Packet) -> T?) async -> T? {
        guard client.transport.isConnected, !Task.isCancelled else { return nil }
        do {
            let reply = try await client.read(request)
            let value = parse(reply)
            if value == nil {
                Log.model.info("\(request.id.description, privacy: .public): reply without usable data")
                Log.file("model", "\(request.id): reply without usable data")
            }
            return value
        } catch {
            Log.model.info("\(request.id.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
            // Only the initial read concludes "unsupported"; later failures
            // keep the last value (callers ignore nil).
            let outcome = initialReadDone ? "keeping the last value" : "treated as unsupported"
            Log.file("model", "\(request.id): \(error.localizedDescription) (\(outcome))")
            return nil
        }
    }

    private func applyANC(_ a: ANCState) {
        anc = a
        if a.level != nil { supportsANCLevels = true }
    }

    // MARK: Notifications

    private func handleNotification(_ p: Packet) {
        switch p.id {
        case Cmd.batteryPush, Cmd.battery:
            if let b = BatteryStatus.parse(p) { battery = b }
        case Cmd.ancRead:
            if let a = ANCState.parse(p) { applyANC(a) }
        case Cmd.legacyStatePush:
            if let v = p.param(1), v.count == 1, v[0] <= 2 {
                Task { await refreshANC() }
            }
        case Cmd.logPush, Cmd.connectPush:
            break
        default:
            Log.proto.debug("Unhandled \(p.description, privacy: .public)")
        }
    }

    // MARK: Writing (each write is confirmed by a re-read)

    func setANCMode(_ mode: ANCMode) async {
        await perform("ANC mode") {
            try await client.write(ANCState.setMode(mode))
            await refreshANC()
        }
    }

    func setANCLevel(_ level: ANCLevel) async {
        await perform("ANC level") {
            try await client.write(ANCState.setLevel(level))
            await refreshANC()
        }
    }

    func setGesture(_ kind: GestureKind, _ slot: GestureSlot, _ code: Int8) async {
        await perform("\(kind.title)") {
            try await client.write(GestureSettings.write(kind, slot, code))
            await refreshGesture(kind)
        }
    }

    func setANCCycle(_ code: Int8) async {
        await perform("ANC cycle") {
            try await client.write(ANCCycleSettings.write(code))
            await refreshANCCycle()
        }
    }

    func setEQ(_ id: UInt8) async {
        await perform("Equalizer") {
            try await client.write(customEQCache[id].map(EQState.select) ?? EQState.set(id))
            await refreshEQ()
        }
    }

    /// Changes low latency on behalf of the user and remembers the choice so
    /// it can be restored after a reconnect.
    func userSetLowLatency(_ on: Bool) async {
        if !isPreview, let address { RememberedSettingsStore().set(on, .lowLatency, address: address) }
        await setLowLatency(on)
    }

    func setLowLatency(_ on: Bool) async {
        await perform("Low latency") {
            try await client.write(LowLatency.set(on))
            // The device applies this asynchronously.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await refreshLowLatency()
        }
    }

    private func perform(_ what: String, _ body: () async throws -> Void) async {
        guard !isPreview else { return }
        isWriting = true
        defer { isWriting = false }
        do {
            try await body()
            lastError = nil
        } catch {
            lastError = "\(what): \(error.localizedDescription)"
            Log.model.error("\(what, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            Log.file("model", "\(what) failed: \(error.localizedDescription)")
        }
    }

    // MARK: Debug

    var snapshotDescription: String {
        func g(_ k: GestureKind) -> String {
            guard let s = gestures[k] else { return "unsupported" }
            return "L=\(s.left.map(String.init) ?? "-") R=\(s.right.map(String.init) ?? "-") call=\(s.inCall.map(String.init) ?? "-") supported=\(s.supported) callSupported=\(s.supportedInCall)"
        }
        var lines: [String] = []
        lines.append("info: \(info?.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") ?? "unsupported")")
        if let b = battery {
            lines.append("battery: global=\(b.global.map(String.init) ?? "-") L=\(b.left.map(String.init) ?? "-") R=\(b.right.map(String.init) ?? "-") case=\(b.caseLevel.map(String.init) ?? "-") charging L/R/C=\(b.leftCharging)/\(b.rightCharging)/\(b.caseCharging)")
        } else { lines.append("battery: unsupported") }
        lines.append("anc: \(anc.map { "mode=\($0.rawMode) level=\($0.rawLevel)" } ?? "unsupported") levels=\(supportsANCLevels)")
        for k in GestureKind.allCases { lines.append("\(k.rawValue): \(g(k))") }
        lines.append("ancCycle: \(ancCycle.map { "L=\($0.left.map(String.init) ?? "-") R=\($0.right.map(String.init) ?? "-") supported=\($0.supported)" } ?? "unsupported")")
        lines.append("eq: \(eq.map { "current=\($0.current.map(String.init) ?? "-") available=\($0.available) custom=\($0.custom.map { "\($0.id):\($0.name) \($0.gains)" })" } ?? "unsupported")")
        lines.append("lowLatency: \(lowLatency.map(String.init) ?? "unsupported")")
        return "\n  " + lines.joined(separator: "\n  ")
    }
}

// MARK: - Preview data

extension BudsModel {
    enum PreviewScenario: Equatable {
        /// Connected, values as read from a real FreeBuds SE 4 ANC.
        case connected(ancMode: ANCMode)
        /// The earbuds are not connected to the Mac.
        case disconnected
        /// No Huawei earbuds are paired with the Mac.
        case noDevice
    }

    /// Fills the model with sample data and detaches it from Bluetooth.
    func loadPreview(_ scenario: PreviewScenario) {
        isPreview = true
        deviceName = "HUAWEI FreeBuds SE 4 ANC"
        let sampleDevices = [
            PairedDeviceInfo(address: "aa-bb-cc-00-00-01", name: "HUAWEI FreeBuds SE 4 ANC", isConnected: scenario != .disconnected,
                             lastAccess: Date(), isHeadphones: true, hasSerialPort: true),
            PairedDeviceInfo(address: "aa-bb-cc-00-00-02", name: "HUAWEI FreeBuds 5i", isConnected: false,
                             lastAccess: Date(timeIntervalSinceNow: -86_400 * 3), isHeadphones: true, hasSerialPort: true),
        ]
        discovery.loadPreview(scenario == .noDevice ? [] : sampleDevices)
        address = scenario == .noDevice ? nil : sampleDevices[0].address
        switch scenario {
        case .disconnected, .noDevice:
            if scenario == .noDevice { deviceName = "Earbuds" }
            connection = scenario == .noDevice ? .noDevice : .waitingForDevice
            isLinkUp = false
            info = nil
            battery = nil
            anc = nil
            gestures = [:]
            ancCycle = nil
            eq = nil
            lowLatency = nil
            supportsANCLevels = false
        case .connected(let mode):
            connection = .connected
            isLinkUp = true
            info = DeviceInfo(fields: [7: "1.9.0.199", 9: "0000000000000000", 15: "BTFT0026"])
            battery = BatteryStatus(global: 97, left: 97, right: 100, caseLevel: 84, caseCharging: true)
            anc = ANCState(rawMode: mode.rawValue, rawLevel: mode == .cancellation ? ANCLevel.dynamic.rawValue : 0)
            supportsANCLevels = true
            gestures = [
                .doubleTap: GestureSettings(left: 1, right: 1, supported: [0, 1, 2, 7], inCall: 0),
                .tripleTap: GestureSettings(left: 7, right: 2, supported: [2, 7, -1]),
                .longTap: GestureSettings(left: 10, right: 10, supported: [0, 10, 18, 19, -1], inCall: -1, supportedInCall: [0, -1]),
            ]
            ancCycle = ANCCycleSettings(left: 3, right: 3, supported: Array(1...10))
            let custom = CustomEQ(id: 100, gains: [-20, -25, 20, 20, -20, -40, -25, -25, -15, -25], name: "My sound effect 1")
            eq = EQState(current: 100, available: [1, 2, 3, 9], custom: [custom])
            customEQCache[custom.id] = custom
            lowLatency = false
        }
        initialReadDone = true
    }
}
