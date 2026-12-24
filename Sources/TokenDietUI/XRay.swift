import SwiftUI
import TokenDietCore

struct XRayRow: Identifiable, Equatable {
    enum Content: Equatable {
        case stage(CompressionStage)
        case header(String)
        case lines(DiffLine?, DiffLine?)
    }
    let id: Int
    let content: Content

    /// Flattens hunks into rows, grouped by stage. A replacement sits beside the line it replaced.
    static func rows(for hunks: [DiffHunk]) -> [XRayRow] {
        var out: [Content] = []
        for stage in CompressionStage.allCases {
            let group = hunks.filter { $0.stage == stage }
            if group.isEmpty { continue }
            out.append(.stage(stage))
            for hunk in group {
                out.append(.header(hunk.header))
                var unpaired: [Int] = []
                var next = 0
                for line in hunk.lines {
                    switch line.kind {
                    case .context:
                        unpaired = []; next = 0
                        out.append(.lines(line, line))
                    case .removed:
                        unpaired.append(out.count)
                        out.append(.lines(line, nil))
                    case .added:
                        if next < unpaired.count, case .lines(let left, _) = out[unpaired[next]] {
                            out[unpaired[next]] = .lines(left, line)
                            next += 1
                        } else {
                            out.append(.lines(nil, line))
                        }
                    }
                }
            }
        }
        return out.enumerated().map { XRayRow(id: $0.offset, content: $0.element) }
    }
}

struct XRayView: View {
    let record: RequestRecord
    /// Stills draw a plain stack: ScrollView does not render offscreen.
    var scrolls = true
    var close: () -> Void = {}

    var body: some View {
        let rows = XRayRow.rows(for: record.hunks)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ByteMascotView(state: .idle).frame(width: 72, height: 60)
                VStack(alignment: .leading, spacing: 2) {
                    Text("X-Ray").font(Theme.font(22, .black)).accessibilityAddTraits(.isHeader)
                    Text("\(record.cli.displayName) · \(record.model) · \(Format.tokens(record.rawInputTokens)) tokens, \(Format.tokens(record.dietInputTokens)) sent")
                        .font(Theme.font(12, .medium)).foregroundStyle(Theme.muted).lineLimit(1)
                        .help("Token counts are partly estimated.")
                }
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(ChunkyButtonStyle(size: 13))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Rectangle().fill(Theme.line).frame(height: 2)

            if rows.isEmpty {
                VStack(spacing: 12) {
                    ByteMascotView(state: record.savedTokens > 0 ? .sleeping : .idle).frame(width: 160, height: 133)
                    Text(record.savedTokens > 0 ? "The details have expired." : "Nothing was cut from this one.")
                        .font(Theme.font(18, .heavy))
                    Text(record.savedTokens > 0
                         ? "Only the newest 250 requests keep their before and after. The totals still count."
                         : "It was already lean, or bypass was on.")
                        .font(Theme.font(13, .medium)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 10) {
                    Text("Before (red got eaten)").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Sent").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Theme.font(12, .heavy))
                .padding(.horizontal, 16).padding(.vertical, 7)
                if scrolls {
                    ScrollView { LazyVStack(spacing: 0) { list(rows) }.padding(.bottom, 12) }
                } else {
                    VStack(spacing: 0) { list(Array(rows.prefix(30))) }
                        .frame(maxHeight: .infinity, alignment: .top)
                        .clipped()
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .background(Theme.panel)
        .frame(minWidth: 820, idealWidth: 920, minHeight: 460, idealHeight: 580)
    }

    private func list(_ rows: [XRayRow]) -> some View {
        ForEach(rows) { row in
            switch row.content {
            case .stage(let stage):
                Text(stage.title)
                    .font(Theme.font(13, .heavy)).foregroundStyle(Theme.onBright)
                    .padding(.horizontal, 11).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.gold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
            case .header(let header):
                Text(header)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 4)
            case .lines(let left, let right):
                HStack(alignment: .top, spacing: 10) {
                    cell(left)
                    cell(right)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
            }
        }
    }

    private func cell(_ line: DiffLine?) -> some View {
        let sign = switch line?.kind { case .removed: "−"; case .added: "+"; default: " " }
        let back: Color = switch line?.kind { case .removed: Theme.removedBack; case .added: Theme.addedBack; case .context: .clear; case nil: Theme.muted.opacity(0.08) }
        return HStack(alignment: .top, spacing: 6) {
            Text(sign).foregroundStyle(line?.kind == .removed ? Theme.red : Theme.green)
            // Very long lines (minified, binary) are clipped so layout stays fast.
            Text(line.map { $0.text.isEmpty ? "⏎ blank line" : String($0.text.prefix(600)).replacingOccurrences(of: "\u{1b}", with: "␛") } ?? "").lineLimit(4)
                .italic(line?.text.isEmpty == true)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.horizontal, 6).padding(.vertical, 1.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(back)
        .textSelection(.enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.map { "\($0.kind == .removed ? "Removed: " : $0.kind == .added ? "Added: " : "")\($0.text)" } ?? "")
        .accessibilityHidden(line == nil)
    }
}
