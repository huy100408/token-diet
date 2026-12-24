import Foundation
import Observation
import TokenDietCore

/// Settings shared with the proxy, which reads them off the main thread.
public final class SettingsBox: Sendable {
    private static let key = "tokendiet.settings"
    private let lock = NSLock()
    // UserDefaults is thread-safe; `stored` is only touched under `lock`.
    nonisolated(unsafe) private let defaults: UserDefaults
    nonisolated(unsafe) private var stored: CompressionSettings

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        stored = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(CompressionSettings.self, from: $0) } ?? CompressionSettings()
    }

    public var value: CompressionSettings {
        get { lock.withLock { stored } }
        set {
            lock.withLock {
                stored = newValue
                if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.key) }
            }
        }
    }
}

enum Format {
    static func tokens(_ n: Int) -> String {
        let value = Double(n)
        if n < 1000 { return "\(n)" }
        if value < 999_950 { return trimmed(value / 1000, digits: 1) + "K" }
        if value < 999_995_000 { return trimmed(value / 1_000_000, digits: 2) + "M" }
        return trimmed(value / 1_000_000_000, digits: 2) + "B"
    }
    private static func trimmed(_ v: Double, digits: Int) -> String {
        v.formatted(.number.precision(.fractionLength(0...digits)).locale(Locale(identifier: "en_US")))
    }
    static func usd(_ v: Double) -> String {
        if v > 0, v < 0.01 { return "<$0.01" }
        return v.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
    static func percent(_ ratio: Double) -> String { "\(Int((ratio * 100).rounded()))%" }
    static func menuBar(_ summary: UsageSummary) -> String? {
        summary.requests > 0 ? "-\(percent(summary.compressionRatio)) | \(usd(summary.savedUSD))" : nil
    }
}

enum Milestones {
    static let steps = [10_000, 100_000, 500_000, 1_000_000, 5_000_000, 10_000_000,
                        25_000_000, 50_000_000, 100_000_000, 500_000_000, 1_000_000_000]
    /// The highest step newly passed, or nil if nothing new.
    static func crossed(total: Int, alreadyCelebrated: Int) -> Int? {
        steps.last { $0 <= total && $0 > alreadyCelebrated }
    }
}

struct Snapshot: Sendable {
    var today = UsageSummary()
    var summary = UsageSummary()
    var week = UsageSummary()
    var month = UsageSummary()
    var series: [UsagePoint] = []
    var byCLI: [CLIUsage] = []
    var weekByCLI: [CLIUsage] = []
    var recent: [RequestRecord] = []

    static func read(_ store: any TelemetryStoring, range: TimeRange) throws -> Snapshot {
        Snapshot(today: try store.summary(.today), summary: try store.summary(range),
                 week: try store.summary(.week), month: try store.summary(.month),
                 series: try store.series(range), byCLI: try store.byCLI(range),
                 weekByCLI: try store.byCLI(.week), recent: try store.recent(limit: 12))
    }
}

@MainActor @Observable
public final class AppModel {
    public nonisolated let settingsBox: SettingsBox
    @ObservationIgnored private let telemetry: any TelemetryStoring
    @ObservationIgnored private let installer: any CLIInstalling
    @ObservationIgnored private let proxy: any ProxyServing
    @ObservationIgnored private let defaults: UserDefaults

    var data = Snapshot()
    var range: TimeRange = .today {
        didSet { if range != oldValue { Task { await refresh() } } }
    }
    var statuses: [CLIStatus] = []
    var installed = false
    var scanned = false
    var busy = false
    var installError: String?
    var proxyError: String?
    var dataError: String?
    private(set) var activity: ByteState = .idle
    private(set) var settings: CompressionSettings

    var mascot: ByteState { settings.bypassMode ? .sleeping : activity }

    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?
    @ObservationIgnored private var calmDown: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var coalesce: Duration = .milliseconds(300)
    private static let milestoneKey = "tokendiet.milestone"

    public init(telemetry: any TelemetryStoring, installer: any CLIInstalling, proxy: any ProxyServing,
                defaults: UserDefaults = .standard, settingsBox: SettingsBox? = nil) {
        self.telemetry = telemetry
        self.installer = installer
        self.proxy = proxy
        self.defaults = defaults
        let box = settingsBox ?? SettingsBox(defaults: defaults)
        self.settingsBox = box
        settings = box.value
    }

    public func start() async {
        if events == nil {
            let stream = proxy.events
            events = Task { [weak self] in
                for await event in stream { self?.handle(event) }
            }
        }
        await startProxy()
        await refresh()
        await rescan()
    }

    func startProxy() async {
        proxyError = nil
        do { try await proxy.start() } catch { proxyError = Self.proxyMessage(error.localizedDescription) }
    }

    static func proxyMessage(_ reason: String) -> String {
        "Port \(TokenDiet.port) would not open. Quit whatever is using it, then retry. (\(reason))"
    }

    func handle(_ event: ProxyEvent) {
        switch event {
        case .started: proxyError = nil
        case .stopped: break
        case .failed(let reason): proxyError = Self.proxyMessage(reason)
        case .compressed(_, let report):
            if report.savedTokens > 0, activity != .celebrating { play(.chomping, for: .seconds(2.7)) }
        case .completed: scheduleRefresh()
        }
    }

    private func play(_ state: ByteState, for duration: Duration) {
        activity = state
        calmDown?.cancel()
        calmDown = Task { [weak self] in
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { self?.activity = .idle }
        }
    }

    /// A burst of completed requests costs one read.
    private func scheduleRefresh() {
        guard pendingRefresh == nil else { return }
        pendingRefresh = Task { [weak self, coalesce] in
            try? await Task.sleep(for: coalesce)
            guard let self else { return }
            self.pendingRefresh = nil
            await self.refresh()
        }
    }

    func refresh() async {
        generation += 1
        let mine = generation
        let store = telemetry
        let range = range
        let result = await Task.detached { Result { try Snapshot.read(store, range: range) } }.value
        guard mine == generation else { return }
        switch result {
        case .success(let snapshot):
            data = snapshot
            dataError = nil
            celebrateIfEarned(snapshot.month.savedTokens)
        case .failure(let error):
            dataError = "Could not read your stats: \(error.localizedDescription)"
        }
    }

    // ponytail: milestones use the 30-day total (the store has no all-time query); add one if users want lifetime.
    private func celebrateIfEarned(_ total: Int) {
        guard let step = Milestones.crossed(total: total, alreadyCelebrated: defaults.integer(forKey: Self.milestoneKey))
        else { return }
        defaults.set(step, forKey: Self.milestoneKey)
        play(.celebrating, for: .seconds(4.8))
    }

    func rescan() async {
        let installer = installer
        let found = await Task.detached { (await installer.scan(), installer.isInstalled()) }.value
        statuses = found.0
        installed = found.1
        scanned = true
    }

    func toggleInstall() async {
        guard !busy else { return }
        busy = true
        installError = nil
        let installer = installer
        let removing = installed
        do {
            try await Task.detached {
                if removing { try await installer.uninstall() } else { try await installer.install() }
            }.value
        } catch {
            installError = "\(removing ? "Uninstall" : "Install") failed: \(error.localizedDescription)"
        }
        await rescan()
        busy = false
    }

    private func update(_ new: CompressionSettings) {
        settings = new
        settingsBox.value = new
    }
    func setPreset(_ preset: CompressionPreset) {
        update(CompressionSettings(preset: preset, bypassMode: settings.bypassMode))
    }
    func setBypass(_ on: Bool) {
        var new = settings
        new.bypassMode = on
        update(new)
    }
    func setStage(_ stage: CompressionStage, _ on: Bool) {
        var new = settings
        if on { new.enabledStages.insert(stage) } else { new.enabledStages.remove(stage) }
        update(new)
    }
}
