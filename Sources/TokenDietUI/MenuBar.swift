import AppKit
import SwiftUI
import TokenDietCore

public struct MenuBarLabel: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        let text = Format.menuBar(model.data.today)
        HStack(spacing: 4) {
            Image(nsImage: ByteArt.menuBarImage())
            if let text { Text(text).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.map { "Token Diet, today \($0)" } ?? "Token Diet")
    }
}

public struct MenuBarContent: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        let today = model.data.today
        VStack(spacing: 14) {
            HStack(spacing: 6) {
                ByteMascotView(state: model.mascot).frame(width: 108, height: 90)
                VStack(alignment: .leading, spacing: 0) {
                    Text(Format.tokens(today.savedTokens)).font(Theme.font(34, .black)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("tokens cut today").font(Theme.font(12, .bold))
                    Text("\(Format.percent(today.compressionRatio)) smaller\nEquivalent USD \(Format.usd(today.savedUSD))")
                        .font(Theme.font(12, .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .help("Equivalent USD at API list prices. Token counts are partly estimated.")
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.onBright)
            .padding(10)
            .background(SlowGradient().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line, lineWidth: 2))

            if let error = model.proxyError {
                Text(error).font(Theme.font(12, .bold)).foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry") { Task { await model.startProxy() } }
                    .buttonStyle(ChunkyButtonStyle(size: 12))
            }

            ChunkySegments(label: "Preset", options: CompressionPreset.allCases.map { ($0, $0.title) },
                           selection: model.settings.preset) { model.setPreset($0) }
            Toggle(isOn: Binding(get: { model.settings.bypassMode }, set: { model.setBypass($0) })) {
                Text("Bypass (nap time)").font(Theme.font(13, .heavy))
            }
            .toggleStyle(ChunkyToggleStyle())

            HStack {
                Button("Open Dashboard") {
                    openWindow(id: "dashboard")
                    NSApp?.activate()
                }
                .buttonStyle(ChunkyButtonStyle(size: 13))
                .keyboardShortcut("o")
                Spacer()
                Button("Quit") { NSApp?.terminate(nil) }
                    .buttonStyle(ChunkyButtonStyle(fill: Theme.panel, text: Theme.ink, size: 13))
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 310)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper)
        // "Today" rolls over at midnight even when no request arrives.
        .task { await model.refresh() }
    }
}
