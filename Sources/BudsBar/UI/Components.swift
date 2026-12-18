import AppKit
import SwiftUI

/// Shared layout values for the popover.
enum PopoverMetrics {
    static let width: CGFloat = 308
    static let padding: CGFloat = 12
    static let spacing: CGFloat = 10
    static let cardRadius: CGFloat = 12
}

// MARK: - Surfaces

/// Neutral rounded surface used for cards and tiles. Drawn with plain
/// shapes (no AppKit controls) so it renders the same everywhere.
struct CardSurface: View {
    var highlighted = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PopoverMetrics.cardRadius, style: .continuous)
        shape
            .fill(Color.primary.opacity(fillOpacity))
            .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06), lineWidth: 0.5))
    }

    private var fillOpacity: Double {
        switch (scheme, highlighted) {
        case (.dark, false): 0.07
        case (.dark, true): 0.11
        case (_, false): 0.04
        case (_, true): 0.07
        }
    }
}

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            content
        }
        .padding(PopoverMetrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardSurface())
    }
}

/// Earbuds symbol in a rounded square (popover header, About).
struct DeviceBadge: View {
    var active = true
    var size: CGFloat = 32

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Image(systemName: "earbuds")
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(active ? .primary : .tertiary)
            .frame(width: size, height: size)
            .background(shape.fill(Color.primary.opacity(0.07)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

struct StatusDot: View {
    let connection: BudsModel.Connection

    var body: some View {
        Circle()
            .fill(connection == .connected ? AnyShapeStyle(Color.green) : AnyShapeStyle(.tertiary))
            .frame(width: 6, height: 6)
    }
}

extension BudsModel.Connection {
    /// Short status for the header and Settings.
    var shortTitle: String {
        switch self {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .noDevice: "No earbuds"
        default: "Not connected"
        }
    }
}

// MARK: - Battery

/// Left, right and case gauges in three equal columns.
struct BatteryRow: View {
    let battery: BatteryStatus

    var body: some View {
        HStack(spacing: 0) {
            BatteryGauge(symbol: "earbud.left", name: "Left earbud", level: battery.left, charging: battery.leftCharging)
            BatteryGauge(symbol: "earbud.right", name: "Right earbud", level: battery.right, charging: battery.rightCharging)
            BatteryGauge(symbol: "earbuds.case", name: "Case", level: battery.caseLevel, charging: battery.caseCharging)
        }
    }
}

struct BatteryGauge: View {
    let symbol: String
    let name: String
    let level: Int?
    let charging: Bool

    private var isLow: Bool { (level ?? 100) <= 20 }

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: CGFloat(level ?? 0) / 100)
                    .stroke(isLow ? AnyShapeStyle(Color.red) : AnyShapeStyle(Color.primary.opacity(0.75)),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(level == nil ? .tertiary : .primary)
            }
            .frame(width: 44, height: 44)
            .overlay(alignment: .topTrailing) {
                if charging, level != nil { ChargingBadge().offset(x: 3, y: -3) }
            }

            Text(level.map { "\($0)%" } ?? "—")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(level == nil ? AnyShapeStyle(.tertiary) : isLow ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(level.map { "\($0) percent\(charging ? ", charging" : "")" } ?? "Unknown")
    }
}

private struct ChargingBadge: View {
    var body: some View {
        Image(systemName: "bolt.fill")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.primary)
            .frame(width: 16, height: 16)
            .background(Circle().fill(.background))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
    }
}

// MARK: - Buttons

/// Round toggle with a caption, like the Control Center module buttons.
struct CircleToggle: View {
    let symbol: String
    let title: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isOn ? Color.white : Color.primary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.14 : 0.09))))
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(isOn ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Segmented choice drawn with plain shapes; the selection slides between
/// segments.
struct ChipPicker<Value: Hashable>: View {
    let options: [Value]
    let title: (Value) -> String
    let selection: Value?
    let onSelect: (Value) -> Void
    @Namespace private var namespace
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    if !selected { onSelect(option) }
                } label: {
                    Text(title(option))
                        .font(.system(size: 11, weight: selected ? .medium : .regular))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(scheme == .dark ? AnyShapeStyle(Color.white.opacity(0.18)) : AnyShapeStyle(Color.white))
                                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.12), radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06)))
        .animation(.easeInOut(duration: 0.18), value: selection)
    }
}

/// Square-ish tile: icon on top, title and value below.
struct ControlTile: View {
    let symbol: String
    let title: String
    let value: String
    var isOn = false
    var showsMenuIndicator = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top) {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.09))))
                    Spacer(minLength: 0)
                    if showsMenuIndicator {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(value)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardSurface(highlighted: hovering))
            .contentShape(RoundedRectangle(cornerRadius: PopoverMetrics.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

/// Small borderless icon button with a hover highlight (popover footer).
struct FooterButton: View {
    let symbol: String
    var title: String?
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                if let title { Text(title).font(.system(size: 12)) }
            }
            .foregroundStyle(hovering ? .primary : .secondary)
            .padding(.horizontal, title == nil ? 0 : 8)
            .frame(minWidth: 26, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title ?? help)
    }
}

/// Neutral capsule button (empty state call to action).
struct CapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .frame(height: 26)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.09)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .contentShape(Capsule())
    }
}

// MARK: - Pop-up menu

/// Shows a native menu below a SwiftUI view. Used instead of `Menu` so the
/// tile keeps its own look.
@MainActor
enum PopUpMenu {
    struct Item {
        var title: String
        var checked = false
        var separatorBefore = false
        var action: () -> Void
    }

    private final class Target: NSObject {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
        @objc func fire() { handler() }
    }

    /// `frame` is the anchor in the window's SwiftUI global coordinates.
    static func show(_ items: [Item], below frame: CGRect) {
        guard let window = NSApp.keyWindow ?? NSApp.currentEvent?.window, let view = window.contentView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if item.separatorBefore { menu.addItem(.separator()) }
            let target = Target(item.action)
            let menuItem = NSMenuItem(title: item.title, action: #selector(Target.fire), keyEquivalent: "")
            menuItem.target = target
            menuItem.representedObject = target
            menuItem.state = item.checked ? .on : .off
            menu.addItem(menuItem)
        }
        let y = view.isFlipped ? frame.maxY + 4 : view.bounds.height - frame.maxY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: frame.minX, y: y), in: view)
    }
}
