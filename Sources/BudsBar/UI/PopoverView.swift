import SwiftUI

/// Content of the menu bar window: quick controls only. Gestures and app
/// options live in the Settings window.
struct PopoverView: View {
    @EnvironmentObject private var model: BudsModel
    /// Set by the screenshot renderer, which cannot open windows.
    var onOpenSettings: (() -> Void)?

    private var connected: Bool { model.connection == .connected }

    var body: some View {
        VStack(alignment: .leading, spacing: PopoverMetrics.spacing) {
            header
                .padding(.bottom, 2)
            if connected {
                if let battery = model.battery { batteryCard(battery) }
                if model.anc?.mode != nil { noiseControlCard }
                tiles
                if let error = model.lastError { errorLine(error) }
            } else if model.connection == .noDevice {
                NoDeviceCard()
            } else {
                DisconnectedCard()
            }
            footer
        }
        .padding(PopoverMetrics.padding)
        .frame(width: PopoverMetrics.width)
        .disabled(model.isWriting)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            DeviceBadge(active: connected)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.deviceName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    StatusDot(connection: model.connection)
                    Text(model.connection.shortTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if model.isWriting {
                ProgressView().controlSize(.small)
            }
        }
    }

    // MARK: Battery

    private func batteryCard(_ battery: BatteryStatus) -> some View {
        BatteryRow(battery: battery)
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
            .background(CardSurface())
    }

    // MARK: Noise control

    private var noiseControlCard: some View {
        let mode = model.anc?.mode
        let showLevels = model.supportsANCLevels && mode == .cancellation
        return Card(title: "Noise control") {
            HStack(spacing: 0) {
                ForEach(ANCMode.allCases) { option in
                    CircleToggle(symbol: option.symbol, title: option.label, isOn: mode == option) {
                        guard mode != option else { return }
                        Task { await model.setANCMode(option) }
                    }
                }
            }
            if showLevels {
                ChipPicker(
                    options: ANCLevel.allCases,
                    title: \.title,
                    selection: model.anc?.level
                ) { level in Task { await model.setANCLevel(level) } }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showLevels)
    }

    // MARK: Tiles

    @ViewBuilder
    private var tiles: some View {
        let eq = model.eq.flatMap { eq in eq.current.map { (eq, $0) } }
        if eq != nil || model.lowLatency != nil {
            HStack(spacing: PopoverMetrics.spacing) {
                if let (state, current) = eq {
                    EqualizerTile(state: state, current: current)
                }
                if let low = model.lowLatency {
                    ControlTile(symbol: "timer", title: "Low latency", value: low ? "On" : "Off", isOn: low) {
                        Task { await model.userSetLowLatency(!low) }
                    }
                }
            }
        }
    }

    private func errorLine(_ error: String) -> some View {
        Label(error, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .padding(.horizontal, 4)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 0) {
            settingsButton
            Spacer(minLength: 0)
            FooterButton(symbol: "power", help: "Quit BudsBar") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(.horizontal, -4)
    }

    @ViewBuilder
    private var settingsButton: some View {
        if let onOpenSettings {
            FooterButton(symbol: "gearshape", title: "Settings…", help: "Open BudsBar Settings", action: onOpenSettings)
        } else if #available(macOS 14, *) {
            OpenSettingsButton()
        } else {
            FooterButton(symbol: "gearshape", title: "Settings…", help: "Open BudsBar Settings") {
                SettingsWindow.open(using: nil)
            }
            .keyboardShortcut(",")
        }
    }
}

@available(macOS 14, *)
private struct OpenSettingsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        FooterButton(symbol: "gearshape", title: "Settings…", help: "Open BudsBar Settings") {
            SettingsWindow.open { openSettings() }
        }
        .keyboardShortcut(",")
    }
}

// MARK: - Equalizer tile

private struct EqualizerTile: View {
    @EnvironmentObject private var model: BudsModel
    let state: EQState
    let current: UInt8
    @State private var frame: CGRect = .zero

    var body: some View {
        ControlTile(symbol: "slider.vertical.3", title: "Equalizer", value: state.title(current), showsMenuIndicator: true) {
            showMenu()
        }
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { frame = proxy.frame(in: .global) }
                .onChange(of: proxy.frame(in: .global)) { frame = $0 }
        })
    }

    private func showMenu() {
        let custom = Set(state.custom.map(\.id))
        var firstCustom = true
        let items = state.options.map { id in
            let separator = custom.contains(id) && firstCustom && id != state.options.first
            if custom.contains(id) { firstCustom = false }
            return PopUpMenu.Item(title: state.title(id), checked: id == current, separatorBefore: separator) {
                guard id != current else { return }
                Task { await model.setEQ(id) }
            }
        }
        PopUpMenu.show(items, below: frame)
    }
}

// MARK: - Disconnected

private struct DisconnectedCard: View {
    @EnvironmentObject private var model: BudsModel

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "earbuds")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if model.connection != .connecting {
                Button("Reconnect") { model.reconnect() }
                    .buttonStyle(CapsuleButtonStyle())
                    .padding(.top, 8)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
        .background(CardSurface())
    }

    private var title: String {
        switch model.connection {
        case .connecting: "Connecting…"
        case .failed: "Can’t reach the earbuds"
        default: "Earbuds not connected"
        }
    }

    private var message: String {
        switch model.connection {
        case .connecting: "Opening the control channel."
        case .failed: "If the AI Life app on your phone is connected to the earbuds, close it and try again."
        default: "Connect the earbuds to this Mac in Bluetooth settings. BudsBar attaches automatically."
        }
    }
}

// MARK: - No earbuds paired

private struct NoDeviceCard: View {
    @EnvironmentObject private var model: BudsModel

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "earbuds")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            Text("No earbuds found")
                .font(.system(size: 13, weight: .semibold))
            Text("Pair your earbuds in System Settings → Bluetooth. BudsBar finds them automatically.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Bluetooth Settings…") { BluetoothSettings.open() }
                    .buttonStyle(CapsuleButtonStyle())
                Button("Rescan") { model.rescanDevices() }
                    .buttonStyle(CapsuleButtonStyle())
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
        .background(CardSurface())
    }
}

/// Opens the Bluetooth pane of System Settings.
enum BluetoothSettings {
    static func open() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Display names

extension ANCMode {
    var label: String {
        switch self {
        case .off: "Off"
        case .cancellation: "Cancellation"
        case .awareness: "Awareness"
        }
    }

    var symbol: String {
        switch self {
        case .off: "ear"
        case .cancellation: "waveform.slash"
        case .awareness: "ear.and.waveform"
        }
    }
}
