import TokenDietCore
import XCTest
@testable import TokenDietUI

@MainActor
final class AppModelTests: XCTestCase {
    private var suite = ""
    private var defaults = UserDefaults.standard
    private let store = FakeStore()
    private let installer = FakeInstaller()
    private let proxy = FakeProxy()

    override func setUp() async throws {
        suite = "td-ui-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeModel() -> AppModel {
        let model = AppModel(telemetry: store, installer: installer, proxy: proxy, defaults: defaults)
        model.coalesce = .milliseconds(30)
        return model
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testBurstOfCompletionsIsOneReadOffTheMainThread() async throws {
        let model = makeModel()
        await model.start()
        let before = store.reads
        for _ in 0..<20 {
            let r = meal()
            try store.record(r)
            proxy.send.yield(.completed(r))
        }
        try await wait { model.data.today.requests == 20 }
        XCTAssertLessThanOrEqual(store.reads - before, 2)
        XCTAssertFalse(store.readOnMain)
    }

    func testCompressedEventChompsAndBypassSleeps() async throws {
        let model = makeModel()
        await model.start()
        proxy.send.yield(.compressed(cli: .claude, report: CompressionReport(rawTokens: 100, dietTokens: 40)))
        try await wait { model.mascot == .chomping }
        model.setBypass(true)
        XCTAssertEqual(model.mascot, .sleeping)
    }

    func testBusyPortShowsMessageAndRetryClearsIt() async throws {
        proxy.failure = POSIXError(.EADDRINUSE)
        let model = makeModel()
        await model.start()
        XCTAssertTrue(model.proxyError?.contains("4848") == true)
        proxy.failure = nil
        await model.startProxy()
        XCTAssertNil(model.proxyError)
    }

    func testInstallFailureIsReportedAndStateStaysTruthful() async {
        let model = makeModel()
        installer.failure = CocoaError(.fileWriteNoPermission)
        await model.toggleInstall()
        XCTAssertFalse(model.installed)
        XCTAssertFalse(model.busy)
        XCTAssertNotNil(model.installError)
        installer.failure = nil
        await model.toggleInstall()
        XCTAssertTrue(model.installed)
        XCTAssertNil(model.installError)
        await model.toggleInstall()
        XCTAssertFalse(model.installed)
    }

    func testMilestoneCelebratesOnce() async throws {
        try store.record(meal(saved: 20_000, raw: 30_000))
        let first = makeModel()
        await first.refresh()
        XCTAssertEqual(first.mascot, .celebrating)
        let second = makeModel()
        await second.refresh()
        XCTAssertEqual(second.mascot, .idle)
    }

    func testSettingsPersistAcrossInstancesAndReachTheProxy() {
        let model = makeModel()
        model.setPreset(.aggressive)
        model.setStage(.whitespace, false)
        model.setBypass(true)
        let reloaded = SettingsBox(defaults: defaults).value
        XCTAssertEqual(reloaded, model.settingsBox.value)
        XCTAssertEqual(reloaded.preset, .aggressive)
        XCTAssertFalse(reloaded.enabledStages.contains(.whitespace))
        XCTAssertTrue(reloaded.enabledStages.contains(.skeleton))
        XCTAssertTrue(reloaded.bypassMode)
    }

    func testCorruptSettingsFallBackToSafeDefaults() {
        defaults.set(Data("nope".utf8), forKey: "tokendiet.settings")
        XCTAssertEqual(SettingsBox(defaults: defaults).value, CompressionSettings())
    }
}

final class PureTests: XCTestCase {
    func testFormatting() {
        XCTAssertEqual(Format.tokens(999), "999")
        XCTAssertEqual(Format.tokens(12_400), "12.4K")
        XCTAssertEqual(Format.tokens(999_999), "1M")
        XCTAssertEqual(Format.tokens(2_410_000), "2.41M")
        XCTAssertEqual(Format.usd(0), "$0.00")
        XCTAssertEqual(Format.usd(0.004), "<$0.01")
        XCTAssertEqual(Format.usd(14.2), "$14.20")
        XCTAssertNil(Format.menuBar(UsageSummary()))
        XCTAssertEqual(Format.menuBar(UsageSummary(requests: 1, rawTokens: 100, dietTokens: 58, savedTokens: 42, savedUSD: 14.2)),
                       "-42% | $14.20")
    }

    func testMilestones() {
        XCTAssertNil(Milestones.crossed(total: 9_999, alreadyCelebrated: 0))
        XCTAssertEqual(Milestones.crossed(total: 10_000, alreadyCelebrated: 0), 10_000)
        XCTAssertEqual(Milestones.crossed(total: 2_000_000, alreadyCelebrated: 10_000), 1_000_000)
        XCTAssertNil(Milestones.crossed(total: 2_000_000, alreadyCelebrated: 1_000_000))
    }

    func testXRayPairsReplacementsAndGroupsByStage() {
        let rows = XRayRow.rows(for: [
            DiffHunk(stage: .whitespace, header: "b", lines: [DiffLine(.added, "only")]),
            DiffHunk(stage: .dedupe, header: "a", lines: [
                DiffLine(.context, "c"), DiffLine(.removed, "r1"), DiffLine(.removed, "r2"), DiffLine(.added, "n1"),
            ]),
        ]).map(\.content)
        XCTAssertEqual(rows, [
            .stage(.dedupe), .header("a"),
            .lines(DiffLine(.context, "c"), DiffLine(.context, "c")),
            .lines(DiffLine(.removed, "r1"), DiffLine(.added, "n1")),
            .lines(DiffLine(.removed, "r2"), nil),
            .stage(.whitespace), .header("b"),
            .lines(nil, DiffLine(.added, "only")),
        ])
    }
}
