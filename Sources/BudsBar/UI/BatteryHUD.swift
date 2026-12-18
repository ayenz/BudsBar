import AppKit
import Combine
import SwiftUI

/// Settings keys shared by the app, Settings and the HUD.
enum AppSettings {
    /// Hide the menu bar item while the earbuds are not connected.
    static let menuBarOnlyWhenConnected = "menuBarOnlyWhenConnected"
    /// Show the battery panel when the earbuds connect.
    static let batteryOnConnect = "batteryOnConnect"
    /// Earbuds chosen in Settings (Bluetooth address); empty = automatic.
    static let pinnedDevice = "pinnedDeviceAddress"
    /// Earbuds in use, remembered across launches.
    static let deviceAddress = "deviceAddress"
    /// Write back settings the earbuds forget on reconnect (low latency).
    static let restoreSettingsOnConnect = "restoreSettingsOnConnect"
    /// Keep the Mac's built-in microphone as default input instead of the
    /// earbuds' (see `MicrophonePolicy`).
    static let useMacMicrophone = "useMacMicrophone"

    static func bool(_ key: String, default value: Bool = true) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }
}

/// Small floating panel with the battery levels, shown for a few seconds
/// when the earbuds connect to the Mac.
@MainActor
final class BatteryHUD {
    private static let visibleSeconds: Double = 4
    /// A new connect within this time does not show the panel again.
    private static let debounceSeconds: TimeInterval = 30
    /// Give up if no battery reading arrives within this time.
    private static let waitSeconds: TimeInterval = 60

    private let model: BudsModel
    private var waitingSince: Date?
    private var lastShown: Date?
    private var subscription: AnyCancellable?
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    init(model: BudsModel) {
        self.model = model
        model.onLinkConnected = { [weak self] in self?.linkConnected() }
        // `@Published` emits before the property changes, so use the values.
        subscription = model.$battery.combineLatest(model.$connection)
            .sink { [weak self] battery, connection in
                guard let battery, connection == .connected else { return }
                DispatchQueue.main.async { self?.batteryArrived(battery) }
            }
    }

    private func linkConnected() {
        guard AppSettings.bool(AppSettings.batteryOnConnect) else { return }
        if let lastShown, Date().timeIntervalSince(lastShown) < Self.debounceSeconds { return }
        Log.file("hud", "link connected, waiting for battery")
        waitingSince = Date()
        // Already connected with a reading (e.g. `--simulate-connect`).
        if model.connection == .connected, let battery = model.battery { batteryArrived(battery) }
    }

    private func batteryArrived(_ battery: BatteryStatus) {
        guard let since = waitingSince else { return }
        waitingSince = nil
        guard Date().timeIntervalSince(since) < Self.waitSeconds else { return }
        show()
    }

    func show() {
        lastShown = Date()
        hideWork?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let hosting = HUDHostingView(rootView: BatteryHUDView(onDismiss: { [weak self] in self?.hide() }).environmentObject(model))
        let size = hosting.fittingSize
        // Top right, below the menu bar, where notifications appear.
        let screen = NSScreen.screens.first ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        panel.setFrame(NSRect(x: visible.maxX - size.width - 12, y: visible.maxY - size.height - 12,
                              width: size.width, height: size.height), display: false)
        let effect = panel.contentView as! NSVisualEffectView
        effect.subviews.forEach { $0.removeFromSuperview() }
        effect.maskImage = Self.roundedMask(radius: 16)
        hosting.frame = effect.bounds
        hosting.autoresizingMask = [.width, .height]
        effect.addSubview(hosting)
        panel.invalidateShadow()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            panel.animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleSeconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }

    private func makePanel() -> NSPanel {
        let panel = HUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        panel.contentView = effect
        return panel
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click reach SwiftUI even though the panel never becomes key.
private final class HUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Content of the battery panel.
struct BatteryHUDView: View {
    @EnvironmentObject private var model: BudsModel
    var onDismiss: () -> Void = {}

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "earbuds")
                    .font(.system(size: 13, weight: .medium))
                Text(model.deviceName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            if let battery = model.battery {
                BatteryRow(battery: battery)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(width: 300)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Earbuds connected")
    }
}
