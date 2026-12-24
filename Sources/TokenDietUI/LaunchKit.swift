import AppKit
import SwiftUI
import TokenDietCore

@MainActor
public enum LaunchKitRenderer {
    static let size = CGSize(width: 1270, height: 760)

    /// Writes 2540x1520 PNGs of the model's current state. Nothing is put on screen.
    public static func render(model: AppModel, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let record = model.data.recent.first { !$0.hunks.isEmpty } ?? model.data.recent.first
        var shots: [(String, AnyView)] = [
            ("1-meet-byte", AnyView(Poster())),
            ("2-dashboard", AnyView(DashboardContent(model: model, headlinesOnly: true).frame(width: size.width, height: size.height - 40, alignment: .top).clipped().sampleTag())),
            ("4-receipt", AnyView(ReceiptPoster(model: model).sampleTag())),
            ("5-moods", AnyView(Moods())),
        ]
        if let record {
            shots.append(("3-xray", AnyView(XRayView(record: record, scrolls: false)
                .frame(width: size.width, height: size.height - 40).clipped().sampleTag())))
        }
        for (name, view) in shots {
            try png(view, size: size, scheme: .light)
                .write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
        }
    }

    /// Offscreen render at 2x. A nil height takes the view's natural height.
    static func png(_ view: some View, size: CGSize, scheme: ColorScheme, natural: Bool = false) throws -> Data {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var image: CGImage?
        let draw = {
            MainActor.assumeIsolated {
                let framed = view
                    .frame(width: size.width, height: natural ? nil : size.height, alignment: .top)
                    .clipped()
                    .background(Theme.paper)
                    .environment(\.byteStill, true)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: framed)
                renderer.scale = 2
                image = renderer.cgImage
            }
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}

private extension View {
    /// The launch kit sends made-up requests, so its numbers must not pass for typical savings.
    func sampleTag() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Text("Made-up sample requests, not typical savings")
                .font(Theme.font(15, .heavy)).foregroundStyle(Theme.onBright)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(Theme.gold)
        }
    }
}

private struct Poster: View {
    var body: some View {
        HStack(spacing: 30) {
            ByteMascotView(state: .chomping).frame(width: 640, height: 533)
            VStack(alignment: .leading, spacing: 24) {
                Text("TOKEN DIET").font(Theme.font(20, .black)).tracking(4)
                Text("Your prompts need a diet.").font(Theme.font(64, .black))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Byte trims repeated files, noisy logs and other junk on your Mac, before your AI CLI sends it.")
                    .font(Theme.font(23, .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 500, alignment: .leading)
        }
        .foregroundStyle(Theme.onBright)
        .frame(width: LaunchKitRenderer.size.width, height: LaunchKitRenderer.size.height)
        .background(SlowGradient())
    }
}

private struct ReceiptPoster: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 90) {
            VStack(alignment: .leading, spacing: 20) {
                Text("Get the receipt.").font(Theme.font(62, .black))
                Text("Your week of skipped junk, ready to copy or save.")
                    .font(Theme.font(23, .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 480, alignment: .leading)
            ReceiptView(week: model.data.week, byCLI: model.data.weekByCLI)
                .fixedSize()
                .rotationEffect(.degrees(3))
                .scaleEffect(0.9)
        }
        .foregroundStyle(Theme.onBright)
        .frame(width: LaunchKitRenderer.size.width, height: LaunchKitRenderer.size.height - 40)
        .background(SlowGradient())
    }
}

private struct Moods: View {
    private let moods: [(ByteState, String, String)] = [
        (.idle, "Waiting", "Watches your cursor."),
        (.chomping, "Chomping", "A prompt is being trimmed."),
        (.celebrating, "Party", "You passed a savings milestone."),
        (.sleeping, "Napping", "Bypass is on."),
    ]
    var body: some View {
        VStack(spacing: 34) {
            Text("Byte has moods.").font(Theme.font(56, .black))
            HStack(spacing: 16) {
                ForEach(moods, id: \.1) { state, title, caption in
                    VStack(spacing: 10) {
                        ByteMascotView(state: state).frame(width: 260, height: 217)
                        Text(title).font(Theme.font(26, .black))
                        Text(caption).font(Theme.font(14, .semibold)).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 24).padding(.horizontal, 14)
                    .slab(radius: 24, lift: 6)
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(width: LaunchKitRenderer.size.width, height: LaunchKitRenderer.size.height)
        .background(Theme.paper)
    }
}
