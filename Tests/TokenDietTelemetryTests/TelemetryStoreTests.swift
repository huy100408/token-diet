import Foundation
import SQLite3
import TokenDietCore
import XCTest
@testable import TokenDietTelemetry

final class TelemetryStoreTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")
    private var url: URL { directory.appendingPathComponent("home/telemetry.db") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func store(zone: String = "UTC", now: String = "2026-06-15T12:00:00Z") throws -> TelemetryStore {
        let fixed = date(now)
        return try TelemetryStore(url: url, calendar: calendar(zone), now: { fixed })
    }

    private func record(_ iso: String = "2026-06-15T10:00:00Z", cli: CLIKind = .claude, raw: Int = 100,
                        model: String = "claude-opus-5-6", hunks: Bool = true) -> RequestRecord {
        RequestRecord(date: date(iso), cli: cli, provider: .anthropic, model: model,
                      rawInputTokens: raw, dietInputTokens: raw - 10, outputTokens: 5, cachedTokens: 3,
                      savedTokens: 10, savedUSD: 0.5, compressionMs: 1.5, stagesApplied: [.strip], statusCode: 201,
                      hunks: hunks ? [DiffHunk(stage: .strip, header: "h", lines: [DiffLine(.removed, "x")])] : [])
    }

    func testRestartKeepsEveryFieldAndPermissions() throws {
        let original = record(model: "x'); DROP TABLE requests;--\u{0}é")
        try store().record(original)
        let reopened = try store()
        XCTAssertEqual(try reopened.recent(limit: 10), [original])
        XCTAssertEqual(try reopened.recent(limit: -1), [])
        try reopened.record(record())
        for (path, mode) in [(url.deletingLastPathComponent().path, 0o700), (url.path, 0o600),
                             (url.path + "-wal", 0o600), (url.path + "-shm", 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode, path)
        }
        try reopened.clear()
        XCTAssertEqual(try reopened.recent(limit: 10), [])
    }

    func testHunksPrunedBeyondNewest250() throws {
        let store = try store()
        for i in 0..<260 {
            try store.record(record(String(format: "2026-06-15T%02d:%02d:00Z", i / 60, i % 60), raw: 100 + i))
        }
        // A late arrival older than everything must not evict a newer request's hunks.
        try store.record(record("2026-06-14T00:00:00Z", raw: 1))
        let all = try store.recent(limit: 1000)
        XCTAssertEqual(all.count, 261)
        XCTAssertEqual(all.filter { !$0.hunks.isEmpty }.count, 250)
        XCTAssertTrue(all.prefix(250).allSatisfy { !$0.hunks.isEmpty })
        XCTAssertEqual(all.first?.rawInputTokens, 359)
    }

    func testConcurrentRecordAndRead() throws {
        let store = try store()
        let other = try self.store()
        let template = record()
        DispatchQueue.concurrentPerform(iterations: 400) { i in
            var next = template
            next.id = UUID()
            do {
                try (i % 2 == 0 ? store : other).record(next)
                _ = try store.recent(limit: 5)
                _ = try other.summary(.today)
                _ = try store.series(.week)
            } catch { XCTFail("\(error)") }
        }
        XCTAssertEqual(try store.summary(.today).requests, 400)
        XCTAssertEqual(try store.recent(limit: 1000).filter { !$0.hunks.isEmpty }.count, 250)
    }

    func testRangeEdgesAndByCLIOrder() throws {
        let store = try store()
        try store.record(record("2026-06-15T00:00:00Z", cli: .codex, raw: 50))
        try store.record(record("2026-06-14T23:59:59Z", cli: .claude, raw: 500))
        try store.record(record("2026-06-09T00:00:00Z", cli: .aider, raw: 70))
        try store.record(record("2026-06-08T23:59:59Z", raw: 1000))
        try store.record(record("2026-06-16T00:00:00Z", raw: 9999))  // clock skew: tomorrow

        XCTAssertEqual(try store.summary(.today), UsageSummary(requests: 1, rawTokens: 50, dietTokens: 40, savedTokens: 10, savedUSD: 0.5))
        XCTAssertEqual(try store.summary(.week).rawTokens, 620)
        XCTAssertEqual(try store.summary(.month).rawTokens, 1620)
        XCTAssertEqual(try store.byCLI(.week).map(\.cli), [.claude, .aider, .codex])

        let week = try store.series(.week)
        XCTAssertEqual(week.map(\.rawTokens), [70, 0, 0, 0, 0, 500, 50])
        XCTAssertEqual(week.first?.date, date("2026-06-09T00:00:00Z"))
        let today = try store.series(.today)
        XCTAssertEqual(today.count, 24)
        XCTAssertEqual(today.first?.rawTokens, 50)
        XCTAssertEqual(try store.series(.month).count, 30)
    }

    func testDSTHourlyAndDaily() throws {
        // New York springs forward 2026-03-08 and falls back 2026-11-01.
        for (now, hours) in [("2026-03-08T18:00:00Z", 23), ("2026-11-01T18:00:00Z", 25)] {
            let points = try store(zone: "America/New_York", now: now).series(.today)
            XCTAssertEqual(points.count, hours)
            XCTAssertEqual(Set(points.map(\.date)).count, hours)
        }
        let fall = try store(zone: "America/New_York", now: "2026-11-01T18:00:00Z")
        try fall.record(record("2026-11-01T05:30:00Z", raw: 11))  // first 01:30
        try fall.record(record("2026-11-01T06:30:00Z", raw: 22))  // second 01:30
        XCTAssertEqual(try fall.series(.today)[1...2].map(\.rawTokens), [11, 22])

        let week = try store(zone: "America/New_York", now: "2026-11-03T18:00:00Z")
        let points = try week.series(.week)
        XCTAssertEqual(points.map { calendar("America/New_York").component(.hour, from: $0.date) }, Array(repeating: 0, count: 7))
        XCTAssertEqual(points.map(\.rawTokens).reduce(0, +), 33)
    }

    func testSkippedMidnightDoesNotLoseRecords() throws {
        // Santiago skips 00:00 on 2026-09-06, so that day starts at 01:00.
        let store = try store(zone: "America/Santiago", now: "2026-09-06T15:00:00Z")
        try store.record(record("2026-08-31T04:30:00Z", raw: 7))  // 00:30 local, first day of the week range
        XCTAssertEqual(try store.summary(.week).rawTokens, 7)
        XCTAssertEqual(try store.series(.week).map(\.rawTokens), [7, 0, 0, 0, 0, 0, 0])
    }

    func testCorruptFileIsMovedAsideAndRecreated() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let garbage = Data(String(repeating: "not a database ", count: 500).utf8)
        try garbage.write(to: url)
        let store = try store()
        try store.record(record())
        XCTAssertEqual(try store.recent(limit: 5).count, 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        let aside = try XCTUnwrap(names.first { $0.contains(".corrupt-") })
        XCTAssertEqual(try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(aside)), garbage)
    }

    func testDamagedPagesAreRecovered() throws {
        do {
            let store = try store()
            for _ in 0..<100 { try store.record(record()) }
        }
        var bytes = try Data(contentsOf: url)
        XCTAssertGreaterThan(bytes.count, 12_000)
        bytes.replaceSubrange(4096..<12_000, with: Data(repeating: 0xAB, count: 12_000 - 4096))
        try bytes.write(to: url)
        let store = try store()
        try store.record(record())
        XCTAssertEqual(try store.recent(limit: 500).count, 1)
    }
}
