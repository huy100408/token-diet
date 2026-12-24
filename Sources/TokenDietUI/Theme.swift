import AppKit
import SwiftUI
import TokenDietCore

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) {
            NSColor(hex: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
}

/// Toy-diner palette: paper, ink, hard shadows. No blur, no glow.
enum Theme {
    static let paper = Color.adaptive(0xFFF3D9, 0x141C1A)
    static let panel = Color.adaptive(0xFFFCF4, 0x1F2B28)
    static let ink = Color.adaptive(0x14201D, 0xF6F1E4)
    static let muted = Color.adaptive(0x55625E, 0xAFBFB9)
    static let line = Color.adaptive(0x14201D, 0x4E665E)
    static let drop = Color.adaptive(0x14201D, 0x060A09)
    static let green = Color.adaptive(0x0A6B49, 0x5CF2B8)
    static let red = Color.adaptive(0xB3261E, 0xFF9A85)
    static let removedBack = Color.adaptive(0xFFE1DA, 0x4A211D)
    static let addedBack = Color.adaptive(0xD9F8E9, 0x143D2E)
    static let raw = Color.adaptive(0xF0AE1F, 0xFFC83D)
    static let diet = Color.adaptive(0x0E9A6A, 0x17C98B)

    // Fixed in both appearances; always paired with `onBright`.
    static let mint = Color(hex: 0x5CF2B8)
    static let emerald = Color(hex: 0x17C98B)
    static let gold = Color(hex: 0xFFC83D)
    static let tomato = Color(hex: 0xFF8266)
    static let onBright = Color(hex: 0x0E1513)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension View {
    /// Outlined slab sitting on a hard offset shadow.
    func slab(_ fill: Color = Theme.panel, radius: CGFloat = 16, lift: CGFloat = 4) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            ZStack {
                shape.fill(Theme.drop).offset(y: lift)
                shape.fill(fill)
                shape.strokeBorder(Theme.line, lineWidth: 2)
            }
        }
    }
}

/// A key that physically goes down when pressed.
struct ChunkyButtonStyle: ButtonStyle {
    var fill: Color = Theme.mint
    var text: Color = Theme.onBright
    var size: CGFloat = 15
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed
        configuration.label
            .font(Theme.font(size, .heavy))
            .foregroundStyle(text)
            .padding(.horizontal, size).padding(.vertical, size * 0.55)
            .slab(fill, radius: size * 0.8, lift: down ? 1 : 4)
            .offset(y: down ? 3 : 0)
            .opacity(enabled ? 1 : 0.55)
            .contentShape(Rectangle())
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: down)
    }
}

struct ChunkySegments<Value: Hashable>: View {
    let label: String
    let options: [(Value, String)]
    let selection: Value
    let select: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let on = value == selection
                Button { select(value) } label: {
                    Text(title)
                        .font(Theme.font(12, .heavy))
                        .foregroundStyle(on ? Theme.onBright : Theme.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(Capsule().fill(on ? Theme.gold : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Theme.panel))
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 2))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// Drawn switch: renders offscreen, unlike the AppKit-backed one.
struct ChunkyToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                configuration.label
                Spacer(minLength: 0)
                Capsule().fill(on ? Theme.mint : Theme.paper)
                    .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 2))
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(on ? Theme.onBright : Theme.muted).frame(width: 14, height: 14).padding(4)
                    }
                    .frame(width: 40, height: 22)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: on)
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}
