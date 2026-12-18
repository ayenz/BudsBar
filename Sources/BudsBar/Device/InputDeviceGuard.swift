import CoreAudio
import Foundation

/// Keeps the Mac's built-in microphone as the default input while the
/// earbuds are connected ("Use Mac microphone", see `MicrophonePolicy` for
/// why and for the exact rule).
///
/// Listens to CoreAudio's default-input and device-list properties. Only the
/// default *input* device is ever changed; the output and Bluetooth are not
/// touched.
@MainActor
final class InputDeviceGuard {
    /// Bluetooth address of the selected earbuds (normalized); nil = none.
    var address: String? {
        didSet {
            guard address != oldValue else { return }
            earbudsInputPresent = earbudsInputID() != nil
            userChoseEarbuds = false
        }
    }

    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var earbudsInputPresent = false
    private var userChoseEarbuds = false
    private var lastSystemEvent: TimeInterval?
    private var lastAutoSwitch: TimeInterval?
    private var switchesSinceEvent = 0
    /// The last decision that was logged, so repeated events do not spam the log.
    private var lastLogged: MicrophonePolicy.Action?

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var enabled: Bool { AppSettings.bool(AppSettings.useMacMicrophone) }

    func start() {
        guard listeners.isEmpty else { return }
        listen(kAudioHardwarePropertyDefaultInputDevice) { [weak self] in self?.defaultInputChanged() }
        listen(kAudioHardwarePropertyDevices) { [weak self] in self?.devicesChanged() }
        earbudsInputPresent = earbudsInputID() != nil
        // App launch: whoever selected the earbuds did so before BudsBar ran,
        // most likely macOS on connect.
        systemEvent("launch")
    }

    /// "Use Mac microphone" was turned on or off in Settings. Turning it on
    /// counts as a request to use the Mac microphone now.
    func optionChanged() {
        userChoseEarbuds = false
        if enabled { systemEvent("option turned on") }
    }

    /// Debug (`--simulate-earbuds-input`): acts as if the earbuds had just
    /// reconnected and macOS made their microphone the default input.
    func simulateEarbudsInput() {
        guard let id = earbudsInputID() else {
            log("simulate: no earbuds input device")
            return
        }
        reconnected()
        systemEvent("simulated connect", check: false)
        log("simulate: setting default input to \(Self.name(of: id))")
        Self.setDefaultInput(id)
    }

    // MARK: Events

    private func listen(_ selector: AudioObjectPropertySelector, _ handler: @escaping @MainActor () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            // Delivered on the main queue (see below).
            MainActor.assumeIsolated { handler() }
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        if status == noErr {
            listeners.append((address, block))
        } else {
            log("listener for \(selector) failed: \(status)")
        }
    }

    private func devicesChanged() {
        let present = earbudsInputID() != nil
        if present, !earbudsInputPresent { reconnected() }
        earbudsInputPresent = present
        systemEvent("device list changed")
    }

    private func defaultInputChanged() { check() }

    /// The earbuds' input device appeared: a manual choice from the previous
    /// connection no longer applies.
    private func reconnected() {
        if userChoseEarbuds { log("earbuds reconnected; forgetting the manual microphone choice") }
        userChoseEarbuds = false
    }

    private func systemEvent(_ reason: String, check shouldCheck: Bool = true) {
        lastSystemEvent = Self.now
        switchesSinceEvent = 0
        if shouldCheck { check() }
    }

    // MARK: Decision

    private func check() {
        guard address != nil else { return }
        let current = Self.defaultInput()
        let earbuds = earbudsInputID()
        let builtIn = Self.builtInMicrophone()
        let input = MicrophonePolicy.Input(
            enabled: enabled,
            inputIsEarbuds: current != nil && current == earbuds,
            builtInAvailable: builtIn != nil,
            userChoseEarbuds: userChoseEarbuds,
            lastSystemEvent: lastSystemEvent,
            lastAutoSwitch: lastAutoSwitch,
            switchesSinceEvent: switchesSinceEvent,
            now: Self.now
        )
        let action = MicrophonePolicy.decide(input)
        defer { lastLogged = action }
        switch action {
        case .none:
            break
        case .switchToBuiltIn:
            guard let current, let builtIn else { return }
            let status = Self.setDefaultInput(builtIn)
            if status == noErr {
                lastAutoSwitch = Self.now
                switchesSinceEvent += 1
                log("default input switched from \(Self.name(of: current)) to \(Self.name(of: builtIn))")
            } else {
                log("switching the default input to \(Self.name(of: builtIn)) failed: \(status)")
            }
        case .respectUserChoice:
            userChoseEarbuds = true
            if let current { log("user chose \(Self.name(of: current)); leaving it") }
        case .noBuiltInMicrophone:
            if lastLogged != action { log("no built-in microphone; leaving the earbuds' microphone as input") }
        case .gaveUp:
            if lastLogged != action { log("default input keeps returning to the earbuds; giving up until the next device change") }
        }
    }

    private func log(_ message: String) {
        Log.model.info("[mic] \(message, privacy: .public)")
        Log.file("mic", message)
    }

    // MARK: CoreAudio

    /// The input device of the selected earbuds (UID `<address>:input`).
    private func earbudsInputID() -> AudioObjectID? {
        guard let address else { return nil }
        return Self.devices().first { id in
            Self.isBluetooth(id) && Self.hasInput(id) && (Self.uid(of: id).map { DeviceMatching.audioUID($0, matches: address) } ?? false)
        }
    }

    private static func builtInMicrophone() -> AudioObjectID? {
        devices().first { transportType(of: $0) == kAudioDeviceTransportTypeBuiltIn && hasInput($0) }
    }

    private static func defaultInputAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultInput() -> AudioObjectID? {
        var address = defaultInputAddress()
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    @discardableResult
    private static func setDefaultInput(_ id: AudioObjectID) -> OSStatus {
        var address = defaultInputAddress()
        var value = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value)
    }

    private static func devices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func hasInput(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func isBluetooth(_ id: AudioObjectID) -> Bool {
        let t = transportType(of: id)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func transportType(of id: AudioObjectID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func uid(of id: AudioObjectID) -> String? {
        string(id, kAudioDevicePropertyDeviceUID)
    }

    private static func name(of id: AudioObjectID) -> String {
        string(id, kAudioObjectPropertyName) ?? "device \(id)"
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
