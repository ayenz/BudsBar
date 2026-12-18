import SwiftUI

/// Opens the Settings scene and brings it to the front. BudsBar is an
/// agent app (LSUIElement), so it has to activate itself first or the
/// window opens behind the frontmost app.
@MainActor
enum SettingsWindow {
    static let tabKey = "settingsTab"

    /// `openSettings` is the SwiftUI action on macOS 14+; on macOS 13 the
    /// standard responder-chain action is used.
    static func open(using openSettings: (() -> Void)?) {
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        if let openSettings {
            openSettings()
        } else if #available(macOS 14, *) {
            // The responder-chain action is ignored from macOS 14 on.
            openFromMainMenu()
        } else if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            openFromMainMenu()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            settingsWindow?.makeKeyAndOrderFront(nil)
            settingsWindow?.orderFrontRegardless()
        }
    }

    /// Fallback without a SwiftUI context: the app menu's Settings item.
    static func openFromMainMenu() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let index = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," }) else {
            Log.file("ui", "settings menu item not found")
            return
        }
        appMenu.performActionForItem(at: index)
    }

    static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true }
    }
}

struct SettingsView: View {
    enum Tab: String { case general, gestures, about }

    @AppStorage(SettingsWindow.tabKey) private var tab = Tab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralPane()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            GesturesPane()
                .tabItem { Label("Gestures", systemImage: "hand.tap") }
                .tag(Tab.gestures)
            AboutPane()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(Tab.about)
        }
        .frame(width: 580)
    }
}

// MARK: - Gestures

private struct GesturesPane: View {
    @EnvironmentObject private var model: BudsModel

    private static let pickerWidth: CGFloat = 175
    private static let columnSpacing: CGFloat = 12

    private var sideKinds: [GestureKind] {
        GestureKind.allCases.filter { model.gestures[$0]?.left != nil || model.gestures[$0]?.right != nil }
    }

    private var callKinds: [GestureKind] {
        GestureKind.allCases.filter { model.gestures[$0]?.inCall != nil }
    }

    /// The cycle only matters while touch and hold switches noise control.
    private var cycle: (ANCCycleSettings, Int8)? {
        guard let cycle = model.ancCycle, let value = cycle.value else { return nil }
        let hold = model.gestures[.longTap]
        guard hold == nil || hold?.left == 10 || hold?.right == 10 else { return nil }
        return (cycle, value)
    }

    var body: some View {
        Group {
            if model.connection != .connected {
                SettingsEmptyState(
                    title: "Earbuds not connected",
                    message: "Gesture settings are stored on the earbuds. Connect them to change these settings."
                )
            } else if sideKinds.isEmpty && callKinds.isEmpty && cycle == nil {
                SettingsEmptyState(title: "No gesture settings", message: "These earbuds did not report any gesture settings.")
            } else {
                form
            }
        }
        .frame(height: 490)
    }

    private var form: some View {
        Form {
            if !sideKinds.isEmpty {
                Section("Earbuds") {
                    LabeledContent {
                        HStack(spacing: Self.columnSpacing) {
                            columnHeader("Left")
                            columnHeader("Right")
                        }
                    } label: {
                        EmptyView()
                    }
                    .listRowSeparator(.hidden)
                    .padding(.bottom, -6)
                    ForEach(sideKinds, id: \.self) { kind in
                        LabeledContent(kind.title) {
                            HStack(spacing: Self.columnSpacing) {
                                slotPicker(kind, .left)
                                slotPicker(kind, .right)
                            }
                        }
                    }
                }
            }

            if !callKinds.isEmpty {
                Section("During a call") {
                    ForEach(callKinds, id: \.self) { kind in
                        LabeledContent(kind.title) { slotPicker(kind, .inCall) }
                    }
                }
            }

            if let (cycle, value) = cycle {
                Section {
                    LabeledContent("Touch and hold cycles") {
                        settingPicker(cycle.options, value: value, title: { ANCCycle.title($0) ?? "Mode \($0)" }) { code in
                            Task { await model.setANCCycle(code) }
                        }
                    }
                } header: {
                    Text("Noise control")
                } footer: {
                    Text("Applies to both earbuds when touch and hold switches noise control.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.isWriting)
    }

    private func columnHeader(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            // Line up with the value text, which ends before the picker's chevrons.
            .padding(.trailing, 32)
            .frame(width: Self.pickerWidth, alignment: .trailing)
    }

    @ViewBuilder
    private func slotPicker(_ kind: GestureKind, _ slot: GestureSlot) -> some View {
        if let settings = model.gestures[kind], let value = settings.value(slot) {
            settingPicker(
                settings.options(for: slot, kind: kind),
                value: value,
                title: { (slot == .inCall ? GestureAction.callTitle($0) : GestureAction.title($0)) ?? "Action \($0)" }
            ) { code in Task { await model.setGesture(kind, slot, code) } }
        } else {
            Text("—")
                .foregroundStyle(.tertiary)
                .frame(width: Self.pickerWidth, alignment: .trailing)
        }
    }

    private func settingPicker<V: Hashable>(_ options: [V], value: V, title: @escaping (V) -> String, onChange: @escaping (V) -> Void) -> some View {
        Picker("", selection: Binding(get: { value }, set: { if $0 != value { onChange($0) } })) {
            ForEach(options, id: \.self) { Text(title($0)).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .frame(width: Self.pickerWidth, alignment: .trailing)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @EnvironmentObject private var model: BudsModel
    @StateObject private var launchAtLogin = LaunchAtLogin()
    @AppStorage(AppSettings.menuBarOnlyWhenConnected) private var onlyWhenConnected = true
    @AppStorage(AppSettings.batteryOnConnect) private var batteryOnConnect = true
    @AppStorage(AppSettings.restoreSettingsOnConnect) private var restoreOnConnect = true
    @AppStorage(AppSettings.useMacMicrophone) private var useMacMicrophone = true

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin.isEnabled }, set: { launchAtLogin.set($0) }))
                if let error = launchAtLogin.error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("Show in menu bar only when connected", isOn: $onlyWhenConnected)
                Toggle("Show battery when earbuds connect", isOn: $batteryOnConnect)
            } header: {
                Text("Menu bar")
            } footer: {
                Text("While the earbuds are away, open BudsBar from Finder or Spotlight to show it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                DevicePicker(discovery: model.discovery)
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        StatusDot(connection: model.connection)
                        Text(model.connection.shortTitle)
                    }
                }
                LabeledContent("Bluetooth address") {
                    Text(model.address.map { $0.uppercased().replacingOccurrences(of: "-", with: ":") } ?? "—")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                LabeledContent {
                    Button("Reconnect") { model.reconnect() }
                } label: {
                    Text("Control channel")
                    Text("Reopens the control connection. Audio is not interrupted.")
                }
            } header: {
                Text("Earbuds")
            } footer: {
                NoDeviceFooter(discovery: model.discovery)
            }

            Section {
                Toggle("Restore low latency on connect", isOn: $restoreOnConnect)
            } footer: {
                Text("The earbuds turn low latency off when they reconnect. BudsBar sets it back to your last choice.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Use Mac microphone", isOn: Binding(get: { useMacMicrophone }, set: {
                    useMacMicrophone = $0
                    model.microphoneOptionChanged()
                }))
            } header: {
                Text("Microphone")
            } footer: {
                Text("When an app uses the earbuds' microphone, macOS switches them to mono call audio, which can leave them silent until they reconnect. BudsBar makes the Mac's microphone the default input when the earbuds connect. A mic you pick yourself is kept until the next reconnect. Turn off to use the earbuds' mic for calls.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 560)
        .onAppear {
            launchAtLogin.refresh()
            model.rescanDevices()
        }
    }
}

/// Chooses the earbuds BudsBar controls: "Automatic" or one of the paired
/// Huawei earbuds (a green dot marks connected ones). The paired list is
/// rescanned when the pane opens and whenever a device connects or
/// disconnects, so there is no manual rescan.
private struct DevicePicker: View {
    @EnvironmentObject private var model: BudsModel
    @ObservedObject var discovery: DeviceDiscovery
    @AppStorage(AppSettings.pinnedDevice) private var pinned = ""

    private static let pickerWidth: CGFloat = 220

    private var options: [PairedDeviceInfo] { discovery.candidates }

    var body: some View {
        LabeledContent {
            Picker("", selection: Binding(get: { pinned }, set: { pinned = $0; model.applySelection() })) {
                Text("Automatic").tag("")
                if !options.isEmpty { Divider() }
                ForEach(options) { device in
                    // A clear dot keeps the names of disconnected devices aligned.
                    Label { Text(device.name) } icon: { Image(nsImage: device.isConnected ? ConnectedDot.image : ConnectedDot.blank) }
                        .tag(device.address)
                }
                // A pinned device that is no longer paired.
                if !pinned.isEmpty, !options.contains(where: { $0.address == pinned }) {
                    Text("Unavailable device").tag(pinned)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .truncationMode(.middle)
            .frame(maxWidth: Self.pickerWidth, alignment: .trailing)
        } label: {
            Text("Device")
            if let caption {
                Text(caption)
            }
        }
    }

    /// Names the device in use, e.g. "Using FreeBuds SE 4". The Status row shows the connection state.
    private var caption: String? {
        guard discovery.hasScanned else { return nil }
        if options.isEmpty { return "No Huawei earbuds paired" }
        guard let address = model.address, let device = discovery.candidate(address) else {
            return pinned.isEmpty ? nil : "The selected earbuds are no longer paired"
        }
        return "Using \(device.name)"
    }
}

/// A small green dot for connected devices in the device menu. Drawn as a
/// non-template image so the menu keeps its color.
private enum ConnectedDot {
    static let image = make(.systemGreen)
    static let blank = make(.clear)

    private static func make(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

private struct NoDeviceFooter: View {
    @ObservedObject var discovery: DeviceDiscovery

    var body: some View {
        if discovery.hasScanned && discovery.candidates.isEmpty {
            HStack(spacing: 4) {
                Text("Pair your earbuds with this Mac first.")
                Button("Open Bluetooth Settings…") { BluetoothSettings.open() }
                    .buttonStyle(.link)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - About

private struct AboutPane: View {
    @EnvironmentObject private var model: BudsModel

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BudsBar").font(.headline)
                        Text(appVersion).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 2)
            }

            Section("Earbuds") {
                LabeledContent("Name", value: model.deviceName)
                LabeledContent("Model", value: model.info?.model ?? "—")
                LabeledContent("Firmware", value: model.info?.firmwareVersion ?? "—")
            }

            Section {
                Link(destination: URL(string: "https://github.com/melianmiko/OpenFreebuds")!) {
                    LabeledContent("OpenFreebuds", value: "melianmiko")
                }
                Link(destination: URL(string: "https://github.com/TheLastGimbus/FreeBuddy")!) {
                    LabeledContent("FreeBuddy", value: "TheLastGimbus")
                }
            } header: {
                Text("Credits")
            } footer: {
                Text("The earbuds protocol is based on these open-source projects.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 465)
    }
}

// MARK: - Shared

private struct SettingsEmptyState: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "earbuds")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
