import AppKit
import SwiftUI

/// Screenshot helpers for the hidden `--render-ui` and `--preview-ui`
/// options. Both use a model filled with sample data and never open the
/// Bluetooth channel.
@MainActor
enum UIPreview {
    private struct Shot {
        let name: String
        let scenario: BudsModel.PreviewScenario
        let dark: Bool
    }

    /// Renders the popover in several states to `<dir>/*.png` (2x) and quits.
    /// The popover is drawn with plain SwiftUI shapes, so `ImageRenderer`
    /// reproduces it faithfully. Settings uses AppKit controls; capture it
    /// with `--preview-ui` instead.
    static func render(to directory: URL) {
        let shots = [
            Shot(name: "popover-light", scenario: .connected(ancMode: .cancellation), dark: false),
            Shot(name: "popover-dark", scenario: .connected(ancMode: .cancellation), dark: true),
            Shot(name: "popover-anc-off", scenario: .connected(ancMode: .off), dark: false),
            Shot(name: "popover-awareness-dark", scenario: .connected(ancMode: .awareness), dark: true),
            Shot(name: "popover-disconnected", scenario: .disconnected, dark: false),
            Shot(name: "popover-disconnected-dark", scenario: .disconnected, dark: true),
            Shot(name: "popover-no-device", scenario: .noDevice, dark: false),
            Shot(name: "popover-no-device-dark", scenario: .noDevice, dark: true),
        ]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for shot in shots {
            let model = BudsModel()
            model.loadPreview(shot.scenario)
            let appearance = NSAppearance(named: shot.dark ? .darkAqua : .aqua)!
            let content = PopoverView(onOpenSettings: {})
                .environmentObject(model)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, shot.dark ? .dark : .light)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            var image: CGImage?
            appearance.performAsCurrentDrawingAppearance { image = renderer.cgImage }
            guard let image else {
                Log.file("preview", "could not render \(shot.name)")
                continue
            }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try? data?.write(to: directory.appendingPathComponent("\(shot.name).png"))
        }
        for dark in [false, true] {
            let model = BudsModel()
            model.loadPreview(.connected(ancMode: .cancellation))
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            let content = BatteryHUDView()
                .environmentObject(model)
                .background(shape.fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                .padding(24)
                .environment(\.colorScheme, dark ? .dark : .light)
            write(content, dark: dark, to: directory.appendingPathComponent("hud-\(dark ? "dark" : "light").png"))
        }
        NSApp.terminate(nil)
    }

    private static func write(_ content: some View, dark: Bool, to url: URL) {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        var image: CGImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { image = renderer.cgImage }
        guard let image else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Shows the popover content in a window and opens Settings, both with
    /// sample data, for `screencapture -l <window id>`.
    static func show(model: BudsModel, dark: Bool, tab: String?) {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if let tab { UserDefaults.standard.set(tab, forKey: SettingsWindow.tabKey) }

        let host = NSHostingController(rootView: PopoverView(onOpenSettings: {}).environmentObject(model))
        let window = NSWindow(contentViewController: host)
        window.title = "BudsBar Popover Preview"
        window.styleMask = [.titled, .closable]
        window.setFrameTopLeftPoint(NSPoint(x: 80, y: (NSScreen.main?.visibleFrame.maxY ?? 900) - 40))
        window.makeKeyAndOrderFront(nil)

        SettingsWindow.open(using: nil)
        // The app menu may not be built yet right after launch; retry once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            Log.file("preview", "windows: \(NSApp.windows.map { "\($0.identifier?.rawValue ?? "-") \($0.title)" })")
            if SettingsWindow.settingsWindow != nil { return }
            SettingsWindow.open(using: nil)
        }
    }
}
