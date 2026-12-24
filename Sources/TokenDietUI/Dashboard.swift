import Charts
import SwiftUI
import TokenDietCore

public struct DashboardView: View {
    let model: AppModel
    @State private var xray: RequestRecord?
    @State private var receipt = false

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        ScrollView {
            DashboardContent(model: model, openXRay: { xray = $0 }, openReceipt: { receipt = true })
        }
        .background(Theme.paper)
        .frame(minWidth: 900, idealWidth: 1080, minHeight: 620, idealHeight: 800)
        .sheet(item: $xray) { XRayView(record: $0) { xray = nil } }
        .sheet(isPresented: $receipt) { ReceiptSheet(model: model) { receipt = false } }
        .task { await model.refresh() }
    }
}

/// The dashboard without its ScrollView, so it can be rendered offscreen.
struct DashboardContent: View {
    let model: AppModel
    var openXRay: (RequestRecord) -> Void = { _ in }
    var openReceipt: () -> Void = {}
    /// Header, numbers and charts only: what fits one launch-kit frame.
    var headlinesOnly = false

    var body: some View {
        VStack(spacing: 18) {
            Hero(model: model)
            Scoreboard(model: model, openReceipt: openReceipt)
            HStack(alignment: .top, spacing: 18) {
                DietChart(model: model)
                Hungriest(model: model).frame(width: 300)
            }
            if !headlinesOnly {
                Roster(model: model)
                HStack(alignment: .top, spacing: 18) {
                    RecentList(model: model, open: openXRay)
                    Recipe(model: model).frame(width: 300)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(22)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper)
    }
}

private struct PanelTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Theme.font(17, .heavy)).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Hero

/// Slow-moving backdrop behind Byte. Text on top always uses `Theme.onBright`.
struct SlowGradient: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.byteStill) private var still
    @State private var probe = WindowProbe()

    var body: some View {
        if still || reduceMotion {
            paint(1.4)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 10, paused: !probe.visible)) {
                paint($0.date.timeIntervalSinceReferenceDate * 0.25)
            }
            .background(ProbeView(probe: probe))
        }
    }

    @ViewBuilder private func paint(_ t: Double) -> some View {
        let a = Color(hex: 0x8CF7CD), b = Color(hex: 0xFFD666), c = Color(hex: 0xFFB59F)
        if #available(macOS 15, *) {
            let x = Float(0.5 + sin(t) * 0.2), y = Float(0.5 + cos(t * 0.8) * 0.2)
            MeshGradient(width: 3, height: 3,
                         points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [x, y], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
                         colors: [a, a, b, a, b, b, b, b, c])
        } else {
            LinearGradient(colors: [a, b, c], startPoint: UnitPoint(x: sin(t) * 0.3, y: 0), endPoint: .bottomTrailing)
        }
    }
}

struct SpeechBubble: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(roundedRect: rect, cornerRadius: 22, style: .continuous)
        var tail = Path()
        tail.move(to: CGPoint(x: rect.minX + 2, y: rect.midY - 14))
        tail.addLine(to: CGPoint(x: rect.minX - 24, y: rect.midY + 14))
        tail.addLine(to: CGPoint(x: rect.minX + 2, y: rect.midY + 16))
        tail.closeSubpath()
        p = p.union(tail)
        return p
    }
}

private struct Hero: View {
    let model: AppModel

    private var headline: String {
        if model.proxyError != nil { return "I can't open my mouth!" }
        if model.settings.bypassMode { return "Zzz… prompts pass through untouched." }
        if model.data.today.savedTokens > 0 {
            return "I ate \(Format.tokens(model.data.today.savedTokens)) junk tokens today."
        }
        if model.installed { return "Table's set. Feed me!" }
        return "Hi, I'm Byte. I eat the junk in your prompts."
    }

    private var detail: String {
        if let error = model.proxyError { return error }
        if model.settings.bypassMode { return "Turn bypass off to wake me up." }
        if model.data.today.savedTokens > 0 {
            return model.installed ? "Keep this app open so hooked CLIs stay on their diet."
                : "Hooks are not installed, so new terminals skip me."
        }
        if model.installed { return "Open a new terminal and run one of your CLIs." }
        return "Install adds a marked block to ~/.zshrc (and ~/.bashrc, fish config if present) and launchers in ~/.token-diet/bin."
    }

    var body: some View {
        HStack(spacing: 22) {
            ByteMascotView(state: model.mascot)
                .frame(width: 270, height: 225)
            VStack(alignment: .leading, spacing: 12) {
                Text(headline)
                    .font(Theme.font(30, .black))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(Theme.font(14, .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let error = model.installError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.font(13, .bold))
                        .foregroundStyle(Theme.red)
                }
                HStack(spacing: 14) {
                    if model.proxyError != nil {
                        Button("Retry") { Task { await model.startProxy() } }
                            .buttonStyle(ChunkyButtonStyle(size: 17))
                    }
                    if model.proxyError == nil || model.installed { installButton }
                }
                .padding(.top, 4)
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
            .background {
                ZStack {
                    SpeechBubble().fill(Theme.drop).offset(y: 5)
                    SpeechBubble().fill(Theme.panel)
                    SpeechBubble().stroke(Theme.line, lineWidth: 2)
                }
            }
        }
        .padding(.vertical, 20).padding(.leading, 8).padding(.trailing, 24)
        .background(SlowGradient().clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous)))
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.drop).offset(y: 4))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Theme.line, lineWidth: 2))
    }

    private var installButton: some View {
        Button {
            Task { await model.toggleInstall() }
        } label: {
            HStack(spacing: 8) {
                if model.busy { Spinner() }
                Text(model.busy ? "Working…" : model.installed ? "Uninstall" : "Install & Activate")
            }
        }
        .buttonStyle(ChunkyButtonStyle(fill: model.installed ? Theme.paper : Theme.mint,
                                       text: model.installed ? Theme.ink : Theme.onBright,
                                       size: model.installed ? 13 : 17))
        .disabled(model.busy || !model.scanned)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.installed)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.busy)
        .help(model.installed ? "Removes the shell block and launchers. Your stats are kept."
              : "Edits your shell startup file and adds launchers. Fully reversible.")
    }
}

private struct Spinner: View {
    @State private var turning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Circle().trim(from: 0, to: 0.7)
            .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .frame(width: 13, height: 13)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .onAppear {
                if !reduceMotion { withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { turning = true } }
            }
            .accessibilityLabel("Working")
    }
}

// MARK: - Scoreboard

private struct PriceTag: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let nose = r.height * 0.38
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.minX + nose, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - 10, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + 10), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - 10))
        p.addQuadCurve(to: CGPoint(x: r.maxX - 10, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + nose, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

private struct Scoreboard: View {
    let model: AppModel
    let openReceipt: () -> Void

    private var summary: UsageSummary { model.data.summary }
    private static let estimate = "Token counts are partly estimated on this Mac."

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                ChunkySegments(label: "Time range", options: TimeRange.allCases.map { ($0, $0.title) },
                               selection: model.range) { model.range = $0 }
                Spacer()
                if let error = model.dataError {
                    Text(error).font(Theme.font(12, .bold)).foregroundStyle(Theme.red).lineLimit(2)
                }
                Button("Diet Receipt", action: openReceipt)
                    .buttonStyle(ChunkyButtonStyle(fill: Theme.gold, size: 13))
            }
            HStack(alignment: .center, spacing: 28) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Tokens Cut").font(Theme.font(14, .heavy))
                    counter(Format.tokens(summary.savedTokens), value: Double(summary.savedTokens), size: 68)
                        .foregroundStyle(Theme.green)
                }
                .fixedSize()
                .help(Self.estimate)
                .accessibilityElement(children: .combine)

                squish.frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 0) {
                    Text("Equivalent USD Saved").font(Theme.font(11, .heavy))
                    counter(Format.usd(summary.savedUSD), value: summary.savedUSD, size: 34)
                }
                .foregroundStyle(Theme.onBright)
                .padding(.leading, 48).padding(.trailing, 18).padding(.vertical, 12)
                .background {
                    ZStack {
                        PriceTag().fill(Theme.drop).offset(y: 4)
                        PriceTag().fill(Theme.gold)
                        PriceTag().stroke(Theme.line, lineWidth: 2)
                    }
                }
                .overlay(alignment: .leading) {
                    Circle().fill(Theme.paper).stroke(Theme.onBright, lineWidth: 2)
                        .frame(width: 11, height: 11).padding(.leading, 24)
                }
                .rotationEffect(.degrees(-3))
                .fixedSize()
                .padding(.trailing, 5)
                .help("What the cut tokens would cost at API list prices. On a flat plan you save limits, not money.")
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The bar itself gets squeezed: what was sent, and the slice that was cut off.
    private var squish: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                counter(Format.percent(summary.compressionRatio), value: summary.compressionRatio, size: 30)
                Text("Compression").font(Theme.font(14, .heavy))
            }
            GeometryReader { geo in
                let kept = summary.rawTokens > 0 ? 1 - summary.compressionRatio : 1
                HStack(spacing: 0) {
                    Rectangle().fill(summary.rawTokens > 0 ? Theme.emerald : Theme.muted.opacity(0.25))
                        .frame(width: geo.size.width * kept)
                    Stripes().fill(Theme.raw.opacity(0.9)).clipped()
                }
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 2))
                .animation(.spring(response: 0.5, dampingFraction: 0.75), value: kept)
            }
            .frame(height: 20)
            Text(summary.rawTokens > 0
                 ? "\(Format.tokens(summary.dietTokens)) sent of \(Format.tokens(summary.rawTokens)). Stripes got eaten."
                 : "Nothing through yet.")
                .font(Theme.font(12, .medium)).foregroundStyle(Theme.muted)
        }
        .help(Self.estimate)
        .accessibilityElement(children: .combine)
    }

    private func counter(_ text: String, value: Double, size: CGFloat) -> some View {
        Text(text)
            .font(Theme.font(size, .black))
            .monospacedDigit()
            .lineLimit(1)
            .contentTransition(.numericText(value: value))
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: value)
    }
}

struct Stripes: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        var x = r.minX - r.height
        while x < r.maxX {
            p.move(to: CGPoint(x: x, y: r.maxY))
            p.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            p.addLine(to: CGPoint(x: x + r.height + 6, y: r.minY))
            p.addLine(to: CGPoint(x: x + 6, y: r.maxY))
            p.closeSubpath()
            x += 11
        }
        return p
    }
}

// MARK: - Charts

private struct ChartEmpty: View {
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach([18.0, 34, 24, 52, 40, 66], id: \.self) { height in
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Theme.muted, style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                        .frame(width: 26, height: height)
                }
            }
            .accessibilityHidden(true)
            Text(text).font(Theme.font(13, .bold)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DietChart: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                PanelTitle("Raw vs diet")
                Spacer()
                key(Theme.raw, "Cut")
                key(Theme.diet, "Sent")
            }
            if model.data.series.allSatisfy({ $0.rawTokens == 0 }) {
                ChartEmpty(text: "No crumbs yet. Bars show up after your first request.")
            } else {
                let unit: Calendar.Component = model.range == .today ? .hour : .day
                Chart(model.data.series) { point in
                    BarMark(x: .value("Time", point.date, unit: unit), y: .value("Raw tokens", point.rawTokens),
                            stacking: .unstacked)
                        .foregroundStyle(Theme.raw)
                        .cornerRadius(4)
                    BarMark(x: .value("Time", point.date, unit: unit), y: .value("Sent tokens", point.dietTokens),
                            stacking: .unstacked)
                        .foregroundStyle(Theme.diet)
                        .cornerRadius(4)
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine().foregroundStyle(Theme.muted.opacity(0.25))
                        AxisValueLabel {
                            if let n = value.as(Int.self) { Text(Format.tokens(n)).foregroundStyle(Theme.muted) }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) {
                        AxisValueLabel(format: model.range == .today ? .dateTime.hour() : .dateTime.month(.abbreviated).day())
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .padding(16)
        .frame(height: 250)
        .slab()
    }

    private func key(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 11, height: 11)
            Text(text).font(Theme.font(12, .bold))
        }
    }
}

private struct Hungriest: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelTitle("Hungriest CLI (raw)")
            let rows = Array(model.data.byCLI.filter { $0.rawTokens > 0 }.prefix(5))
            if rows.isEmpty {
                ChartEmpty(text: "Nobody has eaten.")
            } else {
                let top = rows.map(\.rawTokens).max() ?? 1
                Chart(rows) { row in
                    BarMark(x: .value("Raw tokens", row.rawTokens), y: .value("CLI", row.cli.displayName), height: .fixed(14))
                        .foregroundStyle(Theme.raw)
                        .cornerRadius(5)
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            Text("\(row.cli.displayName)  \(Format.tokens(row.rawTokens))")
                                .font(Theme.font(11, .bold)).foregroundStyle(Theme.ink).fixedSize()
                        }
                        .accessibilityLabel(row.cli.displayName)
                        .accessibilityValue("\(Format.tokens(row.rawTokens)) raw, \(Format.tokens(row.savedTokens)) cut")
                }
                .chartXScale(domain: 0...top)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(maxHeight: CGFloat(rows.count) * 38)
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(height: 250, alignment: .top)
        .slab()
    }
}

// MARK: - CLIs

private struct Roster: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PanelTitle("Who eats here")
                Spacer()
                Button("Rescan") { Task { await model.rescan() } }
                    .buttonStyle(ChunkyButtonStyle(fill: Theme.paper, text: Theme.ink, size: 11))
            }
            if !model.scanned {
                Text("Sniffing around for your CLIs…").font(Theme.font(13)).foregroundStyle(Theme.muted)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 3),
                      alignment: .leading, spacing: 12) {
                ForEach(model.scanned ? CLIKind.supported : []) { cli in
                    row(model.statuses.first { $0.cli == cli } ?? CLIStatus(cli: cli))
                }
            }
        }
        .padding(16)
        .slab()
    }

    private func row(_ status: CLIStatus) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: status.hooked ? "checkmark.circle.fill" : status.detected ? "circle.dashed" : "moon.zzz")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(status.hooked ? Theme.green : Theme.muted)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.cli.displayName).font(Theme.font(13, .heavy))
                    if let version = status.version {
                        Text(version).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
                Text(status.note ?? (status.hooked ? "Routed through Byte" : status.detected ? "Found, not routed" : "Not found"))
                    .font(Theme.font(11, .medium))
                    .foregroundStyle(status.hooked && status.note == nil ? Theme.green : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(status.path ?? "Not on your PATH")
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Recent

private struct RecentList: View {
    let model: AppModel
    let open: (RequestRecord) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PanelTitle("Recent meals")
                Spacer()
                Text("Pick one to X-Ray it").font(Theme.font(12, .medium)).foregroundStyle(Theme.muted)
            }
            .padding(.bottom, 6)
            if model.data.recent.isEmpty {
                Text("Nothing eaten yet. Your requests will line up here.")
                    .font(Theme.font(13, .bold)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 64)
            }
            ForEach(model.data.recent.prefix(8)) { record in
                Button { open(record) } label: { row(record) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens X-Ray")
                if record.id != model.data.recent.prefix(8).last?.id {
                    Rectangle().fill(Theme.muted.opacity(0.25)).frame(height: 1)
                }
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .slab()
    }

    private func row(_ r: RequestRecord) -> some View {
        HStack(spacing: 10) {
            Text(r.date, format: .dateTime.hour().minute())
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                .frame(width: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.cli.displayName).font(Theme.font(13, .heavy))
                Text(r.model).font(Theme.font(11, .medium)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            if r.statusCode >= 400 {
                Text("HTTP \(r.statusCode)").font(Theme.font(11, .bold)).foregroundStyle(Theme.red)
            }
            Text(r.savedTokens > 0 ? "-\(Format.tokens(r.savedTokens))" : "no cut")
                .font(Theme.font(12, .heavy)).monospacedDigit()
                .foregroundStyle(r.savedTokens > 0 ? Theme.onBright : Theme.muted)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(r.savedTokens > 0 ? Theme.mint : .clear))
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

// MARK: - Settings

private struct Recipe: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle("Byte's diet")
            ChunkySegments(label: "Preset", options: CompressionPreset.allCases.map { ($0, $0.title) },
                           selection: model.settings.preset) { model.setPreset($0) }
            ForEach(CompressionStage.allCases) { stage in
                Toggle(isOn: Binding(get: { model.settings.enabledStages.contains(stage) },
                                     set: { model.setStage(stage, $0) })) {
                    Text(stage.title).font(Theme.font(13, .semibold))
                }
                .toggleStyle(ChunkyToggleStyle())
                .disabled(model.settings.bypassMode)
                .opacity(model.settings.bypassMode ? 0.45 : 1)
            }
            Rectangle().fill(Theme.line).frame(height: 2)
            Toggle(isOn: Binding(get: { model.settings.bypassMode }, set: { model.setBypass($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bypass (nap time)").font(Theme.font(13, .heavy))
                    Text("Send everything untouched.").font(Theme.font(11, .medium)).foregroundStyle(Theme.muted)
                }
            }
            .toggleStyle(ChunkyToggleStyle())
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .slab()
    }
}
