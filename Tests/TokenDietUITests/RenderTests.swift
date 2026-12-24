import SwiftUI
import TokenDietCore
import XCTest
@testable import TokenDietUI

/// Offscreen stills of every state. Set TD_RENDER_DIR to write them; skipped otherwise.
@MainActor
final class RenderTests: XCTestCase {
    func testRenderEveryState() async throws {
        guard let path = ProcessInfo.processInfo.environment["TD_RENDER_DIR"] else {
            throw XCTSkip("TD_RENDER_DIR not set")
        }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let suite = "td-ui-render"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let (empty, _, _) = make(defaults, records: [])
        await empty.rescan()
        let (full, installer, proxy) = make(defaults, records: sample())
        installer.installed = true
        await full.refresh()
        await full.rescan()
        let (broken, _, brokenProxy) = make(defaults, records: [])
        brokenProxy.failure = POSIXError(.EADDRINUSE)
        await broken.startProxy()
        await broken.rescan()
        _ = proxy

        for scheme in [ColorScheme.light, .dark] {
            let tag = scheme == .light ? "light" : "dark"
            func shot(_ name: String, _ view: some View, _ width: CGFloat, _ height: CGFloat? = nil) throws {
                try LaunchKitRenderer.png(view, size: CGSize(width: width, height: height ?? 0), scheme: scheme,
                                          natural: height == nil)
                    .write(to: out.appendingPathComponent("\(name)-\(tag).png"))
            }
            try shot("dashboard-full", DashboardContent(model: full), 1080)
            try shot("dashboard-empty", DashboardContent(model: empty), 900)
            try shot("dashboard-porterror", DashboardContent(model: broken), 1080, 420)
            try shot("menu", MenuBarContent(model: full), 310)
            try shot("menulabel", HStack(spacing: 30) { MenuBarLabel(model: full); MenuBarLabel(model: empty) }
                .foregroundStyle(Theme.ink).padding(8), 260)
            try shot("xray", XRayView(record: full.data.recent[0], scrolls: false), 920, 580)
            try shot("xray-expired", XRayView(record: meal(), scrolls: false), 920, 460)
            try shot("receipt", ReceiptView(week: full.data.week, byCLI: full.data.weekByCLI).padding(20), 380)
            try shot("receipt-empty", ReceiptView(week: UsageSummary(), byCLI: []).padding(20), 380)
            try shot("byte", HStack {
                ForEach(ByteState.allCases, id: \.self) { ByteMascotView(state: $0).frame(width: 360, height: 300) }
            }, 1470)
            // Mid-blend frames: states must cross-fade, not pop.
            try shot("byte-blend", HStack {
                ForEach([ByteState.chomping, .celebrating, .sleeping], id: \.self) { state in
                    let pose = BytePose(.idle).mixed(with: BytePose(state), 0.5)
                    Canvas { ByteArt.draw($0, size: $1, pose: pose, time: ByteArt.stillTime(state), look: .zero) }
                        .frame(width: 360, height: 300)
                }
            }, 1100)
        }
        try LaunchKitRenderer.render(model: full, to: out.appendingPathComponent("launchkit"))
    }

    private func make(_ defaults: UserDefaults, records: [RequestRecord]) -> (AppModel, FakeInstaller, FakeProxy) {
        let store = FakeStore()
        store.records = records
        let installer = FakeInstaller()
        installer.statuses = [
            CLIStatus(cli: .claude, path: "/usr/local/bin/claude", version: "2.1.0", hooked: !records.isEmpty),
            CLIStatus(cli: .opencode, path: "/usr/local/bin/opencode", version: "0.9.2",
                      note: "Set base_url to http://127.0.0.1:4848/_td/opencode in opencode.json."),
            CLIStatus(cli: .hermes, path: "/usr/local/bin/hermes", version: "0.19.0", hooked: !records.isEmpty),
            CLIStatus(cli: .codex, path: "/opt/homebrew/bin/codex", version: "0.40.0", hooked: !records.isEmpty),
        ]
        let proxy = FakeProxy()
        defaults.set(1_000_000_000, forKey: "tokendiet.milestone")
        return (AppModel(telemetry: store, installer: installer, proxy: proxy, defaults: defaults), installer, proxy)
    }

    /// Fake data for layout only; never shipped.
    private func sample() -> [RequestRecord] {
        let hunks = [
            DiffHunk(stage: .dedupe, header: "tool_result · Sources/App/Server.swift (read again)", lines: [
                DiffLine(.removed, "import Foundation"), DiffLine(.removed, "final class Server {"),
                DiffLine(.removed, "    let port: UInt16 = 8080"), DiffLine(.removed, "    func start() throws { /* 212 more lines */ }"),
                DiffLine(.added, "[unchanged: same content as the earlier read of Server.swift]"),
            ]),
            DiffHunk(stage: .condenseLogs, header: "tool_result · swift test", lines: [
                DiffLine(.context, "Test Suite 'All tests' started"),
                DiffLine(.removed, "Test Case 'testA' passed (0.001 seconds)."),
                DiffLine(.removed, "Test Case 'testB' passed (0.002 seconds)."),
                DiffLine(.added, "… 2 passing tests omitted"),
                DiffLine(.context, "Test Case 'testRetry' failed: XCTAssertEqual(2, 3)"),
            ]),
            DiffHunk(stage: .whitespace, header: "user message", lines: [
                DiffLine(.context, "Please fix the retry test."), DiffLine(.removed, ""), DiffLine(.removed, ""),
            ]),
        ]
        var out = [meal(saved: 18_400, raw: 41_000, hunks: hunks)]
        let clis: [CLIKind] = [.claude, .codex, .claude, .hermes]
        for i in 1..<60 {
            let raw = 9_000 + (i * 7919) % 31_000
            let date = Date().addingTimeInterval(-Double(i) * (i < 14 ? 1500 : 9000))
            var item = meal(saved: raw * (25 + (i * 13) % 35) / 100, raw: raw, cli: clis[i % clis.count])
            item.date = date
            out.append(item)
        }
        return out
    }
}
