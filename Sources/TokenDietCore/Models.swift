import Foundation

// Shared contract. Every module compiles against this file; only the lead edits it.

// MARK: - Constants

public enum TokenDiet {
    public static let host = "127.0.0.1"
    public static let port: UInt16 = 4848
    public static let baseURL = "http://127.0.0.1:4848"
    public static let cliHeader = "X-Token-Diet-CLI"
    /// Shims point CLIs at `<baseURL>/_td/<cli>`; the proxy strips this prefix and uses it to identify the caller.
    /// Needed because most CLIs cannot be told to send a custom header.
    public static let cliPathPrefix = "/_td/"
    public static let healthPath = "/_td/health"
}

public enum TokenDietPaths {
    /// `TOKEN_DIET_HOME` overrides the root, so tests never touch the real one.
    public static var root: URL {
        if let custom = ProcessInfo.processInfo.environment["TOKEN_DIET_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".token-diet", isDirectory: true)
    }
    public static var upstreams: URL { root.appendingPathComponent("upstreams.json") }
    public static var telemetry: URL { root.appendingPathComponent("telemetry.db") }
    public static var bin: URL { root.appendingPathComponent("bin", isDirectory: true) }
}

// MARK: - Callers and providers

public enum CLIKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude, hermes, codex, aider, opencode, gemini, unknown
    public var id: String { rawValue }
    public static let supported: [CLIKind] = [.claude, .hermes, .codex, .aider, .opencode, .gemini]
    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .hermes: "Hermes Agent"
        case .codex: "Codex CLI"
        case .aider: "Aider"
        case .opencode: "OpenCode"
        case .gemini: "Gemini CLI"
        case .unknown: "Other"
        }
    }
}

public enum APIProvider: String, Codable, CaseIterable, Sendable {
    case anthropic, openai, gemini
    /// First entry is the canonical name; the rest are aliases real CLIs read.
    public var baseURLVariables: [String] {
        switch self {
        case .anthropic: ["ANTHROPIC_BASE_URL"]
        case .openai: ["OPENAI_BASE_URL", "OPENAI_API_BASE"]
        case .gemini: ["GEMINI_API_BASE_URL", "GOOGLE_GEMINI_BASE_URL"]
        }
    }
    public var defaultUpstream: String {
        switch self {
        case .anthropic: "https://api.anthropic.com"
        case .openai: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com"
        }
    }
    /// What a client's base URL must end with. OpenAI clients append `/responses` to a base that already has `/v1`.
    public var clientBaseSuffix: String { self == .openai ? "/v1" : "" }
}

/// `~/.token-diet/upstreams.json`. Lookup: per-CLI value, then global value, then the provider default.
public struct UpstreamConfig: Codable, Sendable, Equatable {
    public var global: [String: String]
    public var perCLI: [String: [String: String]]
    public init(global: [String: String] = [:], perCLI: [String: [String: String]] = [:]) {
        self.global = global
        self.perCLI = perCLI
    }
    public func upstream(for provider: APIProvider, cli: CLIKind) -> String {
        perCLI[cli.rawValue]?[provider.rawValue] ?? global[provider.rawValue] ?? provider.defaultUpstream
    }
    public static func load(from url: URL = TokenDietPaths.upstreams) throws -> UpstreamConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return UpstreamConfig() }
        return try JSONDecoder().decode(UpstreamConfig.self, from: Data(contentsOf: url))
    }
    public func save(to url: URL = TokenDietPaths.upstreams) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

// MARK: - Compression

public enum CompressionStage: String, Codable, CaseIterable, Sendable, Identifiable {
    case dedupe, strip, condenseLogs, whitespace, skeleton
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .dedupe: "Duplicate reads"
        case .strip: "Lockfiles, binary, ANSI"
        case .condenseLogs: "Stack traces and test logs"
        case .whitespace: "Whitespace"
        case .skeleton: "Signature skeletons"
        }
    }
}

public enum CompressionPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case safe, aggressive
    public var id: String { rawValue }
    public var title: String { self == .safe ? "Safe Mode" : "Aggressive Cut" }
    public var stages: Set<CompressionStage> {
        self == .safe ? [.dedupe, .strip, .condenseLogs, .whitespace] : Set(CompressionStage.allCases)
    }
}

public struct CompressionSettings: Codable, Sendable, Equatable {
    public var preset: CompressionPreset
    public var enabledStages: Set<CompressionStage>
    public var bypassMode: Bool
    public init(preset: CompressionPreset = .safe, enabledStages: Set<CompressionStage>? = nil, bypassMode: Bool = false) {
        self.preset = preset
        self.enabledStages = enabledStages ?? preset.stages
        self.bypassMode = bypassMode
    }
}

public struct DiffLine: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case context, removed, added }
    public var kind: Kind
    public var text: String
    public init(_ kind: Kind, _ text: String) { self.kind = kind; self.text = text }
}

public struct DiffHunk: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var stage: CompressionStage
    public var header: String
    public var lines: [DiffLine]
    public init(id: UUID = UUID(), stage: CompressionStage, header: String, lines: [DiffLine]) {
        self.id = id; self.stage = stage; self.header = header; self.lines = lines
    }
}

public struct CompressionReport: Codable, Sendable, Equatable {
    public var rawTokens: Int
    public var dietTokens: Int
    public var stagesApplied: [CompressionStage]
    public var hunks: [DiffHunk]
    public var durationMs: Double
    public var savedTokens: Int { max(0, rawTokens - dietTokens) }
    public init(rawTokens: Int, dietTokens: Int, stagesApplied: [CompressionStage] = [], hunks: [DiffHunk] = [], durationMs: Double = 0) {
        self.rawTokens = rawTokens; self.dietTokens = dietTokens
        self.stagesApplied = stagesApplied; self.hunks = hunks; self.durationMs = durationMs
    }
}

public struct CompressionResult: Sendable {
    public var body: Data
    public var report: CompressionReport
    public init(body: Data, report: CompressionReport) { self.body = body; self.report = report }
}

/// Must be deterministic and must never fail a request: on anything unexpected, return the original bytes.
public protocol PromptCompressing: Sendable {
    func compress(body: Data, provider: APIProvider, settings: CompressionSettings) -> CompressionResult
}

/// Local estimate only. Providers report exact diet tokens; raw is then exact diet + estimated savings.
public enum TokenEstimator {
    public static func estimate(_ text: String) -> Int { estimate(utf8Count: text.utf8.count) }
    // ponytail: bytes/4 heuristic, swap for a real tokenizer if estimates drift from provider-reported counts.
    public static func estimate(utf8Count: Int) -> Int { (utf8Count + 3) / 4 }
}

// MARK: - Telemetry

/// Normalised across providers: `input` excludes cached tokens.
public struct TokenUsage: Codable, Sendable, Equatable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public var totalInput: Int { input + cacheRead + cacheWrite }
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }
}

public struct RequestRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var date: Date
    public var cli: CLIKind
    public var provider: APIProvider
    public var model: String
    public var rawInputTokens: Int
    public var dietInputTokens: Int
    public var outputTokens: Int
    public var cachedTokens: Int
    public var savedTokens: Int
    public var savedUSD: Double
    public var compressionMs: Double
    public var stagesApplied: [CompressionStage]
    public var statusCode: Int
    /// Kept only for the newest 250 requests.
    public var hunks: [DiffHunk]
    public init(id: UUID = UUID(), date: Date = Date(), cli: CLIKind, provider: APIProvider, model: String,
                rawInputTokens: Int, dietInputTokens: Int, outputTokens: Int, cachedTokens: Int,
                savedTokens: Int, savedUSD: Double, compressionMs: Double,
                stagesApplied: [CompressionStage], statusCode: Int = 200, hunks: [DiffHunk] = []) {
        self.id = id; self.date = date; self.cli = cli; self.provider = provider; self.model = model
        self.rawInputTokens = rawInputTokens; self.dietInputTokens = dietInputTokens
        self.outputTokens = outputTokens; self.cachedTokens = cachedTokens
        self.savedTokens = savedTokens; self.savedUSD = savedUSD; self.compressionMs = compressionMs
        self.stagesApplied = stagesApplied; self.statusCode = statusCode; self.hunks = hunks
    }
}

public enum TimeRange: String, CaseIterable, Sendable, Identifiable {
    case today, week, month
    public var id: String { rawValue }
    public var title: String { switch self { case .today: "Today"; case .week: "7D"; case .month: "30D" } }
    public func start(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: now)
        switch self {
        case .today: return day
        case .week: return calendar.date(byAdding: .day, value: -6, to: day)!
        case .month: return calendar.date(byAdding: .day, value: -29, to: day)!
        }
    }
}

public struct UsageSummary: Sendable, Equatable {
    public var requests: Int
    public var rawTokens: Int
    public var dietTokens: Int
    public var savedTokens: Int
    public var savedUSD: Double
    /// 0...1
    public var compressionRatio: Double { rawTokens > 0 ? Double(savedTokens) / Double(rawTokens) : 0 }
    public init(requests: Int = 0, rawTokens: Int = 0, dietTokens: Int = 0, savedTokens: Int = 0, savedUSD: Double = 0) {
        self.requests = requests; self.rawTokens = rawTokens; self.dietTokens = dietTokens
        self.savedTokens = savedTokens; self.savedUSD = savedUSD
    }
}

public struct UsagePoint: Sendable, Equatable, Identifiable {
    public var date: Date
    public var rawTokens: Int
    public var dietTokens: Int
    public var id: Date { date }
    public init(date: Date, rawTokens: Int, dietTokens: Int) {
        self.date = date; self.rawTokens = rawTokens; self.dietTokens = dietTokens
    }
}

public struct CLIUsage: Sendable, Equatable, Identifiable {
    public var cli: CLIKind
    public var rawTokens: Int
    public var savedTokens: Int
    public var id: CLIKind { cli }
    public init(cli: CLIKind, rawTokens: Int, savedTokens: Int) {
        self.cli = cli; self.rawTokens = rawTokens; self.savedTokens = savedTokens
    }
}

public protocol TelemetryStoring: Sendable {
    func record(_ record: RequestRecord) throws
    /// Newest first, hunks included where retained.
    func recent(limit: Int) throws -> [RequestRecord]
    func summary(_ range: TimeRange) throws -> UsageSummary
    /// Hourly buckets for `.today`, daily otherwise. Empty buckets are included.
    func series(_ range: TimeRange) throws -> [UsagePoint]
    /// Largest raw usage first.
    func byCLI(_ range: TimeRange) throws -> [CLIUsage]
    func clear() throws
}

/// USD per million tokens.
public struct ModelPrice: Sendable, Equatable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public init(input: Double, output: Double, cacheRead: Double) {
        self.input = input; self.output = output; self.cacheRead = cacheRead
    }
}

public protocol PricingProviding: Sendable {
    /// Accepts dated and prefixed ids (`cc/claude-opus-5-6`, `claude-haiku-4-5-20251001`). Unknown models return nil.
    func price(for model: String) -> ModelPrice?
    /// Prices saved tokens at the request's own cached/uncached mix, so cache-heavy sessions are not overstated.
    func savedUSD(model: String, savedTokens: Int, usage: TokenUsage) -> Double
}

// MARK: - Proxy

public enum ProxyEvent: Sendable {
    case started(port: UInt16)
    case stopped
    case failed(String)
    /// Sent as soon as a prompt is compressed, before the upstream answers. Drives the mascot.
    case compressed(cli: CLIKind, report: CompressionReport)
    /// Sent after the response ends and the record is stored.
    case completed(RequestRecord)
}

public protocol ProxyServing: Sendable {
    /// One consumer.
    var events: AsyncStream<ProxyEvent> { get }
    func start() async throws
    func stop() async
}

// MARK: - Installer

public struct CLIStatus: Sendable, Equatable, Identifiable {
    public var cli: CLIKind
    public var path: String?
    public var version: String?
    public var hooked: Bool
    /// Shown on the card when the CLI needs something the hooks cannot do.
    public var note: String?
    public var id: CLIKind { cli }
    public var detected: Bool { path != nil }
    public init(cli: CLIKind, path: String? = nil, version: String? = nil, hooked: Bool = false, note: String? = nil) {
        self.cli = cli; self.path = path; self.version = version; self.hooked = hooked; self.note = note
    }
}

public protocol CLIInstalling: Sendable {
    func scan() async -> [CLIStatus]
    func isInstalled() -> Bool
    func install() async throws
    func uninstall() async throws
}
