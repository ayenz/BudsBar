import SwiftUI

/// Menu bar item: earbuds symbol and the level of the lowest bud.
///
/// Rendered to a template image so the label (symbol plus text) keeps the
/// menu bar's native tinting in light and dark mode.
struct MenuBarLabel: View {
    @ObservedObject var model: BudsModel

    var body: some View {
        Image(nsImage: rendered)
    }

    private var batteryText: String? {
        guard model.connection == .connected, let level = model.battery?.lowestBud else { return nil }
        return "\(level)%"
    }

    private var content: some View {
        HStack(spacing: 3) {
            Image(systemName: "earbuds")
                .font(.system(size: 14, weight: .regular))
                .opacity(model.connection == .connected ? 1 : 0.45)
            if let batteryText {
                Text(batteryText).font(.system(size: 12, weight: .medium).monospacedDigit())
            }
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 1)
        .frame(height: 18)
    }

    private var rendered: NSImage {
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "earbuds", accessibilityDescription: nil)!
        image.isTemplate = true
        image.accessibilityDescription = batteryText.map { "BudsBar, \($0)" } ?? "BudsBar"
        return image
    }
}
