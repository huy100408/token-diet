import Foundation
import TokenDietCore
@testable import TokenDietUI

final class FakeStore: TelemetryStoring, @unchecked Sendable {
    private let lock = NSLock()
    var records: [RequestRecord] = []
    private(set) var reads = 0
    private(set) var readOnMain = false

    func record(_ record: RequestRecord) throws { lock.withLock { records.insert(record, at: 0) } }
    private func inRange(_ range: TimeRange) -> [RequestRecord] {
        lock.withLock { records.filter { $0.date >= range.start() } }
    }
    func recent(limit: Int) throws -> [RequestRecord] { lock.withLock { Array(records.prefix(limit)) } }
    func summary(_ range: TimeRange) throws -> UsageSummary {
        if range == .today {
            lock.withLock {
                reads += 1
                if Thread.isMainThread { readOnMain = true }
            }
        }
        return inRange(range).reduce(into: UsageSummary()) {
            $0.requests += 1
            $0.rawTokens += $1.rawInputTokens
            $0.dietTokens += $1.dietInputTokens
            $0.savedTokens += $1.savedTokens
            $0.savedUSD += $1.savedUSD
        }
    }
    func series(_ range: TimeRange) throws -> [UsagePoint] {
        let calendar = Calendar.current
        let unit: Calendar.Component = range == .today ? .hour : .day
        let count = range == .today ? 24 : range == .week ? 7 : 30
        return (0..<count).map { i in
            let start = calendar.date(byAdding: unit, value: i, to: range.start())!
            let end = calendar.date(byAdding: unit, value: 1, to: start)!
            let hits = inRange(range).filter { $0.date >= start && $0.date < end }
            return UsagePoint(date: start, rawTokens: hits.reduce(0) { $0 + $1.rawInputTokens },
                              dietTokens: hits.reduce(0) { $0 + $1.dietInputTokens })
        }
    }
    func byCLI(_ range: TimeRange) throws -> [CLIUsage] {
        Dictionary(grouping: inRange(range), by: \.cli).map { cli, items in
            CLIUsage(cli: cli, rawTokens: items.reduce(0) { $0 + $1.rawInputTokens },
                     savedTokens: items.reduce(0) { $0 + $1.savedTokens })
        }.sorted { $0.rawTokens > $1.rawTokens }
    }
    func clear() throws { lock.withLock { records = [] } }
}

final class FakeInstaller: CLIInstalling, @unchecked Sendable {
    var installed = false
    var failure: Error?
    var statuses: [CLIStatus] = []
    func scan() async -> [CLIStatus] { statuses }
    func isInstalled() -> Bool { installed }
    func install() async throws { if let failure { throw failure }; installed = true }
    func uninstall() async throws { if let failure { throw failure }; installed = false }
}

final class FakeProxy: ProxyServing, @unchecked Sendable {
    let events: AsyncStream<ProxyEvent>
    let send: AsyncStream<ProxyEvent>.Continuation
    var failure: Error?
    init() { (events, send) = AsyncStream.makeStream() }
    func start() async throws { if let failure { throw failure } }
    func stop() async {}
}

func meal(saved: Int = 4_000, raw: Int = 10_000, cli: CLIKind = .claude, minutesAgo: Double = 0,
            hunks: [DiffHunk] = []) -> RequestRecord {
    // Clamped to today so "today" assertions hold just after midnight.
    let date = max(Date().addingTimeInterval(-minutesAgo * 60), Calendar.current.startOfDay(for: Date()))
    return RequestRecord(date: date, cli: cli, provider: .anthropic, model: "claude-sonnet-5", rawInputTokens: raw,
                         dietInputTokens: raw - saved, outputTokens: 500, cachedTokens: 0, savedTokens: saved,
                         savedUSD: Double(saved) * 3 / 1_000_000, compressionMs: 3, stagesApplied: [.dedupe], hunks: hunks)
}
