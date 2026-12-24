import Foundation
import SQLite3
import TokenDietCore

public struct TelemetryError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public var description: String { "SQLite error \(code): \(message)" }
    var isCorruption: Bool { code & 0xff == SQLITE_CORRUPT || code & 0xff == SQLITE_NOTADB }
}

public final class TelemetryStore: TelemetryStoring, @unchecked Sendable {
    static let retainedHunks = 250

    private let url: URL
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var db: Database?

    public convenience init(url: URL = TokenDietPaths.telemetry) throws {
        try self.init(url: url, calendar: .autoupdatingCurrent, now: { Date() })
    }

    init(url: URL, calendar: Calendar, now: @escaping @Sendable () -> Date) throws {
        self.url = url
        self.calendar = calendar
        self.now = now
        try withDB { _ in }
    }

    // MARK: - TelemetryStoring

    public func record(_ record: RequestRecord) throws {
        let encoder = JSONEncoder()
        let stages = String(decoding: try encoder.encode(record.stagesApplied), as: UTF8.self)
        let hunks = record.hunks.isEmpty ? nil : String(decoding: try encoder.encode(record.hunks), as: UTF8.self)
        try withDB { db in
            try db.transaction {
                try db.run("""
                    INSERT OR REPLACE INTO requests (id, date, cli, provider, model, raw, diet, output, cached,
                        saved, saved_usd, ms, stages, status, hunks) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    """, [
                    .text(record.id.uuidString), .real(record.date.timeIntervalSince1970),
                    .text(record.cli.rawValue), .text(record.provider.rawValue), .text(record.model),
                    .int(record.rawInputTokens), .int(record.dietInputTokens), .int(record.outputTokens),
                    .int(record.cachedTokens), .int(record.savedTokens), .real(record.savedUSD),
                    .real(record.compressionMs), .text(stages), .int(record.statusCode),
                    hunks.map(Value.text) ?? .null,
                ])
                try db.run("""
                    UPDATE requests SET hunks = NULL WHERE hunks IS NOT NULL AND seq NOT IN
                        (SELECT seq FROM requests ORDER BY date DESC, seq DESC LIMIT ?)
                    """, [.int(Self.retainedHunks)])
            }
        }
    }

    public func recent(limit: Int) throws -> [RequestRecord] {
        try withDB { db in
            let decoder = JSONDecoder()
            return try db.query("""
                SELECT id, date, cli, provider, model, raw, diet, output, cached, saved, saved_usd, ms,
                    stages, status, hunks FROM requests ORDER BY date DESC, seq DESC LIMIT ?
                """, [.int(max(0, limit))]) { row in
                RequestRecord(
                    id: UUID(uuidString: row.text(0)) ?? UUID(),
                    date: Date(timeIntervalSince1970: row.real(1)),
                    cli: CLIKind(rawValue: row.text(2)) ?? .unknown,
                    provider: APIProvider(rawValue: row.text(3)) ?? .openai,
                    model: row.text(4),
                    rawInputTokens: row.int(5), dietInputTokens: row.int(6), outputTokens: row.int(7),
                    cachedTokens: row.int(8), savedTokens: row.int(9), savedUSD: row.real(10),
                    compressionMs: row.real(11),
                    stagesApplied: (try? decoder.decode([CompressionStage].self, from: Data(row.text(12).utf8))) ?? [],
                    statusCode: row.int(13),
                    hunks: (try? decoder.decode([DiffHunk].self, from: Data(row.text(14).utf8))) ?? [])
            }
        }
    }

    public func summary(_ range: TimeRange) throws -> UsageSummary {
        let bounds = interval(range)
        return try withDB { db in
            try db.query("""
                SELECT COUNT(*), SUM(raw), SUM(diet), SUM(saved), SUM(saved_usd)
                FROM requests WHERE date >= ? AND date < ?
                """, bounds.values) { row in
                UsageSummary(requests: row.int(0), rawTokens: row.int(1), dietTokens: row.int(2),
                             savedTokens: row.int(3), savedUSD: row.real(4))
            }.first ?? UsageSummary()
        }
    }

    /// `.today` covers the whole local day, so hours still to come are zero.
    public func series(_ range: TimeRange) throws -> [UsagePoint] {
        let bounds = interval(range)
        var points: [UsagePoint] = []
        var bucket = bounds.start
        while bucket < bounds.end {
            points.append(UsagePoint(date: bucket, rawTokens: 0, dietTokens: 0))
            // Hours are absolute (a DST day has 23 or 25); days are re-anchored because midnight can be skipped.
            guard let next = calendar.date(byAdding: range == .today ? .hour : .day, value: 1, to: bucket) else { break }
            bucket = range == .today ? next : calendar.startOfDay(for: next)
        }
        let rows = try withDB { db in
            try db.query("SELECT date, raw, diet FROM requests WHERE date >= ? AND date < ?", bounds.values) {
                (date: Date(timeIntervalSince1970: $0.real(0)), raw: $0.int(1), diet: $0.int(2))
            }
        }
        for row in rows {
            guard let index = points.lastIndex(where: { $0.date <= row.date }) else { continue }
            points[index].rawTokens += row.raw
            points[index].dietTokens += row.diet
        }
        return points
    }

    public func byCLI(_ range: TimeRange) throws -> [CLIUsage] {
        let bounds = interval(range)
        return try withDB { db in
            try db.query("""
                SELECT cli, SUM(raw), SUM(saved) FROM requests WHERE date >= ? AND date < ?
                GROUP BY cli ORDER BY SUM(raw) DESC, cli
                """, bounds.values) { row in
                CLIUsage(cli: CLIKind(rawValue: row.text(0)) ?? .unknown, rawTokens: row.int(1), savedTokens: row.int(2))
            }
        }
    }

    public func clear() throws {
        try withDB { db in
            try db.run("DELETE FROM requests")
            // Drop prompt text still sitting in the write-ahead log.
            try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    private func interval(_ range: TimeRange) -> (start: Date, end: Date, values: [Value]) {
        let current = now()
        let today = calendar.startOfDay(for: current)
        let start = calendar.startOfDay(for: range.start(now: current, calendar: calendar))
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        let end = calendar.startOfDay(for: tomorrow)
        return (start, end, [.real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970)])
    }

    // MARK: - Connection

    /// Serialises all access. A corrupt database is moved aside and the call retried once on a fresh one.
    private func withDB<T>(_ body: (Database) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        do {
            return try body(try open())
        } catch let error as TelemetryError where error.isCorruption {
            db = nil
            try moveAside()
            return try body(try open())
        }
    }

    private func open() throws -> Database {
        if let db { return db }
        let files = FileManager.default
        let directory = url.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        // Create with 0600 before SQLite does; its -wal and -shm files copy the database's mode.
        let descriptor = Darwin.open(url.path, O_CREAT | O_RDWR, 0o600)
        if descriptor >= 0 { close(descriptor) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        let db = try Database(path: url.path)
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON")
        let check = try db.query("PRAGMA quick_check(1)") { $0.text(0) }.first
        guard check == "ok" else { throw TelemetryError(code: SQLITE_CORRUPT, message: check ?? "quick_check failed") }
        try db.transaction {
            guard try db.query("PRAGMA user_version", map: { $0.int(0) }).first == 0 else { return }
            try db.exec("""
                CREATE TABLE requests (
                    seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, date REAL NOT NULL,
                    cli TEXT NOT NULL, provider TEXT NOT NULL, model TEXT NOT NULL,
                    raw INTEGER NOT NULL, diet INTEGER NOT NULL, output INTEGER NOT NULL, cached INTEGER NOT NULL,
                    saved INTEGER NOT NULL, saved_usd REAL NOT NULL, ms REAL NOT NULL,
                    stages TEXT NOT NULL, status INTEGER NOT NULL, hunks TEXT);
                CREATE INDEX requests_date ON requests(date);
                CREATE INDEX requests_hunks ON requests(seq) WHERE hunks IS NOT NULL;
                PRAGMA user_version = 1;
                """)
        }
        self.db = db
        return db
    }

    private func moveAside() throws {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
            try FileManager.default.moveItem(atPath: url.path + suffix, toPath: "\(url.path).corrupt-\(stamp)\(suffix)")
        }
    }
}

// MARK: - SQLite

private enum Value {
    case int(Int), real(Double), text(String), null
}

private struct Row {
    let statement: OpaquePointer
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func text(_ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(statement, column) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }
}

/// Not thread-safe; TelemetryStore's lock guards it.
private final class Database {
    private var handle: OpaquePointer?

    init(path: String) throws {
        let code = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK else {
            let error = failure(code)
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit { sqlite3_close_v2(handle) }

    private func failure(_ code: Int32) -> TelemetryError {
        TelemetryError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    func exec(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw failure(code) }
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try body()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    // ponytail: prepares on every call; cache statements if recording ever shows up in a profile.
    func query<T>(_ sql: String, _ values: [Value] = [], map: (Row) -> T) throws -> [T] {
        var statement: OpaquePointer?
        var code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw failure(code) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .int(let v): code = sqlite3_bind_int64(statement, index, Int64(v))
            case .real(let v): code = sqlite3_bind_double(statement, index, v)
            case .text(let v): code = sqlite3_bind_text(statement, index, v, Int32(v.utf8.count), transient)
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else { throw failure(code) }
        }
        var rows: [T] = []
        while true {
            code = sqlite3_step(statement)
            if code == SQLITE_DONE { return rows }
            guard code == SQLITE_ROW else { throw failure(code) }
            rows.append(map(Row(statement: statement)))
        }
    }

    func run(_ sql: String, _ values: [Value] = []) throws {
        _ = try query(sql, values) { _ in }
    }
}
