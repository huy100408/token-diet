import AppKit
import SwiftUI
import TokenDietCore
import UniformTypeIdentifiers

private struct TornPaper: Shape {
    func path(in r: CGRect) -> Path {
        let tooth: CGFloat = 12
        let count = max(1, Int(r.width / tooth))
        let step = r.width / CGFloat(count)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + 7))
        for i in 0..<count {
            p.addLine(to: CGPoint(x: r.minX + step * (CGFloat(i) + 0.5), y: r.minY))
            p.addLine(to: CGPoint(x: r.minX + step * CGFloat(i + 1), y: r.minY + 7))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - 7))
        for i in 0..<count {
            p.addLine(to: CGPoint(x: r.maxX - step * (CGFloat(i) + 0.5), y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX - step * CGFloat(i + 1), y: r.maxY - 7))
        }
        p.closeSubpath()
        return p
    }
}

private struct Line: Shape {
    func path(in r: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) }
    }
}

/// A printed till receipt of the last 7 days. Paper stays white in both appearances.
struct ReceiptView: View {
    let week: UsageSummary
    let byCLI: [CLIUsage]
    var date = Date()

    private static let ink = Color(hex: 0x1C211F)

    var body: some View {
        VStack(spacing: 7) {
            ByteMascotView(state: week.savedTokens > 0 ? .celebrating : .idle, time: week.savedTokens > 0 ? 0.42 : 0.5)
                .frame(width: 168, height: 140)
            Text("BYTE'S DINER").font(.system(size: 25, weight: .black, design: .monospaced))
            Text("all you can't eat").font(mono(12))
            Text("\(TimeRange.week.start(now: date).formatted(.dateTime.month(.abbreviated).day())) to \(date.formatted(.dateTime.month(.abbreviated).day().year()))")
                .font(mono(12))
            rule
            if week.requests == 0 {
                Text("NO ORDERS THIS WEEK.\nBYTE IS STARVING.").font(mono(14, .bold)).multilineTextAlignment(.center).padding(.vertical, 12)
            } else {
                row("ORDERS SERVED", "\(week.requests)")
                row("TOKENS ORDERED", Format.tokens(week.rawTokens))
                row("TOKENS SERVED", Format.tokens(week.dietTokens))
                rule
                Text("SENT BACK TO THE KITCHEN").font(mono(11, .bold)).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(byCLI.filter { $0.savedTokens > 0 }.prefix(6)) { item in
                    row("  " + item.cli.displayName, "-" + Format.tokens(item.savedTokens))
                }
                rule
                row("TOKENS CUT", Format.tokens(week.savedTokens), size: 19)
                row("SHRUNK BY", Format.percent(week.compressionRatio), size: 14)
                row("EQUIVALENT USD", Format.usd(week.savedUSD), size: 19)
            }
            rule
            Text(week.savedTokens > 0 ? "*burp*  THANK YOU, COME AGAIN" : "PLEASE FEED THE BYTE")
                .font(mono(12, .bold))
            barcode.padding(.top, 4)
            Text("Token Diet · counts partly estimated\nUSD at API list prices").font(mono(10)).multilineTextAlignment(.center)
        }
        .foregroundStyle(Self.ink)
        .padding(.horizontal, 24).padding(.vertical, 26)
        .frame(width: 340)
        .background(TornPaper().fill(Color(hex: 0xFFFEF8)))
        .overlay(TornPaper().stroke(Self.ink.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var rule: some View {
        Line().stroke(style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])).frame(height: 2).padding(.vertical, 4).accessibilityHidden(true)
    }
    private var barcode: some View {
        HStack(spacing: 2) {
            ForEach(Array("3114132121143112131412112314121".enumerated()), id: \.offset) { item in
                Rectangle().frame(width: CGFloat(item.element.wholeNumberValue ?? 1), height: 34)
            }
        }
        .accessibilityHidden(true)
    }
    private func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
    private func row(_ label: String, _ value: String, size: CGFloat = 13) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            Text(value)
        }
        .font(mono(size, size > 13 ? .black : .medium))
    }

    @MainActor func png() -> Data? {
        let renderer = ImageRenderer(content: padding(14).environment(\.byteStill, true).environment(\.colorScheme, .light))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

struct ReceiptSheet: View {
    let model: AppModel
    let close: () -> Void
    @State private var status = ""

    private var receipt: ReceiptView { ReceiptView(week: model.data.week, byCLI: model.data.weekByCLI) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { receipt.padding(20).frame(maxWidth: .infinity) }
            Rectangle().fill(Theme.line).frame(height: 2)
            VStack(spacing: 8) {
                if !status.isEmpty { Text(status).font(Theme.font(12, .bold)).foregroundStyle(Theme.ink) }
                HStack(spacing: 12) {
                    Button("Copy to Clipboard", action: copy).buttonStyle(ChunkyButtonStyle(size: 13)).keyboardShortcut("c")
                    Button("Save PNG", action: save).buttonStyle(ChunkyButtonStyle(fill: Theme.gold, size: 13)).keyboardShortcut("s")
                    Button("Close", action: close)
                        .buttonStyle(ChunkyButtonStyle(fill: Theme.panel, text: Theme.ink, size: 13))
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(14)
        }
        .frame(width: 440, height: 680)
        .background(Theme.paper)
    }

    private func copy() {
        guard let data = receipt.png() else { status = "Could not draw the receipt."; return }
        NSPasteboard.general.clearContents()
        status = NSPasteboard.general.setData(data, forType: .png) ? "Copied." : "Could not copy."
    }

    private func save() {
        guard let data = receipt.png() else { status = "Could not draw the receipt."; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "diet-receipt.png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                status = "Saved."
            } catch {
                status = "Could not save: \(error.localizedDescription)"
            }
        }
    }
}
