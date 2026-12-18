import SwiftUI

@main
struct BudsBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model: BudsModel
    @ObservedObject private var presence = MenuBarPresence.shared
    @AppStorage(AppSettings.menuBarOnlyWhenConnected) private var onlyWhenConnected = true
    private let hud: BatteryHUD?

    init() {
        let options = DebugOptions.current
        if let path = options.logPath { Log.setFile(URL(fileURLWithPath: path)) }
        let model = BudsModel()
        _model = StateObject(wrappedValue: model)
        hud = options.usesSampleData ? nil : BatteryHUD(model: model)

        if let path = options.renderUIPath {
            Task { @MainActor in UIPreview.render(to: URL(fileURLWithPath: path)) }
            return
        }
        if let appearance = options.previewAppearance {
            model.loadPreview(.connected(ancMode: .cancellation))
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                UIPreview.show(model: model, dark: appearance == "dark", tab: options.settingsTab)
            }
            return
        }
        model.start()
        SelfTest.runIfRequested(model: model)
        if options.simulateConnect {
            Task { @MainActor in
                for _ in 0..<120 where !model.initialReadDone {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                model.simulateLinkConnect()
            }
        }
        if options.simulateChannelDrop {
            Task { @MainActor in
                for _ in 0..<120 where !model.initialReadDone {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                model.simulateChannelDrop()
            }
        }
        if options.simulateEarbudsInput {
            Task { @MainActor in
                // Past the launch window, so only the simulated connect counts.
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                model.simulateEarbudsInput()
            }
        }
    }

    /// The item stays while the earbuds are connected, the user opened the
    /// app by hand recently, or the option is off.
    private var showsMenuBarItem: Binding<Bool> {
        Binding(
            get: { !onlyWhenConnected || model.isLinkUp || presence.isRevealed },
            set: { _ in }
        )
    }

    var body: some Scene {
        MenuBarExtra(isInserted: showsMenuBarItem) {
            PopoverView()
                .environmentObject(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}
