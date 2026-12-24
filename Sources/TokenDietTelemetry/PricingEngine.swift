import Foundation
import TokenDietCore

public struct PricingEngine: PricingProviding {
    private let now: @Sendable () -> Date

    public init() { self.init(now: { Date() }) }
    init(now: @escaping @Sendable () -> Date) { self.now = now }

    // USD per million tokens (input, output, cache read), standard tier, text. Checked 2026-12-24:
    //   https://platform.claude.com/docs/en/about-claude/pricing
    //   https://developers.openai.com/api/docs/pricing and https://developers.openai.com/api/docs/models/<id>
    //   https://ai.google.dev/gemini-api/docs/pricing and https://ai.google.dev/gemini-api/docs/deprecations
    // Long-context tiers use the base tier: Claude Haiku 5.5 (<=100k), GPT (<=272k), Gemini Pro (<=200k).
    private static let table: [String: ModelPrice] = {
        var t: [String: ModelPrice] = [:]
        func add(_ input: Double, _ output: Double, _ cacheRead: Double, _ ids: String...) {
            for id in ids { t[id] = ModelPrice(input: input, output: output, cacheRead: cacheRead) }
        }
        add(8, 40, 0.20, "claude-fable-5-2")
        add(10, 50, 0.25, "claude-fable-5-1")
        add(10, 50, 1, "claude-fable-5")
        add(4, 20, 0.20, "claude-opus-5-6", "claude-opus-5-5")
        add(5, 25, 0.50, "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5")
        add(2, 10, 0.10, "claude-sonnet-5-6", "claude-sonnet-5-5")
        add(2, 10, 0.20, "claude-sonnet-5")
        add(3, 15, 0.30, "claude-sonnet-4-6", "claude-sonnet-4-5")
        add(0.10, 0.50, 0.01, "claude-haiku-5-5")
        add(1, 5, 0.10, "claude-haiku-4-5")

        add(8, 40, 0.40, "gpt-6.3-astra", "gpt-6.2-astra")
        add(10, 50, 1, "gpt-6-astra")
        add(2, 10, 0.10, "gpt-6.2-sol", "gpt-6.1-sol")
        add(2, 10, 0.20, "gpt-6-sol")
        add(1, 5, 0.05, "gpt-6.1-terra")
        add(0.10, 0.50, 0.01, "gpt-6-luna")
        add(5, 30, 0.50, "gpt-5.6", "gpt-5.6-sol", "gpt-5.5")
        add(2, 12, 0.20, "gpt-5.6-terra")
        add(0.20, 1.20, 0.02, "gpt-5.6-luna")
        add(2.50, 15, 0.25, "gpt-5.4")
        add(0.75, 4.50, 0.075, "gpt-5.4-mini")
        add(0.20, 1.25, 0.02, "gpt-5.4-nano")
        add(1.75, 14, 0.175, "gpt-5.3-codex", "gpt-5.2-codex", "gpt-5.2")
        add(1.25, 10, 0.125, "gpt-5.1", "gpt-5.1-codex", "gpt-5.1-codex-max", "gpt-5", "gpt-5-codex")
        add(0.25, 2, 0.025, "gpt-5-mini", "gpt-5.1-codex-mini")
        add(0.05, 0.40, 0.005, "gpt-5-nano")
        add(2, 8, 0.50, "o3")
        add(1.10, 4.40, 0.55, "o3-mini")
        add(1.10, 4.40, 0.275, "o4-mini")

        add(4, 20, 0.20, "gemini-4-carbon")
        add(3, 15, 0.15, "gemini-4-neon")
        add(1.50, 7.50, 0.075, "gemini-4-hydrogen", "gemini-helium")
        add(2, 12, 0.20, "gemini-3.1-pro-preview", "gemini-3.1-pro-preview-customtools")
        // Google prices this as "Gemini 3 Flash Preview".
        add(0.50, 3, 0.05, "gemini-3-flash", "gemini-3-flash-preview")
        // gemini-2.5-flash: since 2026-12-01 the API routes it to 3.5 Flash-Lite and bills those rates.
        add(0.30, 2.50, 0.03, "gemini-3.5-flash-lite", "gemini-2.5-flash")
        add(0.25, 1.50, 0.025, "gemini-3.1-flash-lite")
        add(0.10, 0.40, 0.01, "gemini-2.5-flash-lite")
        return t
    }()

    // Published price change on 2027-01-01 (taken as midnight Pacific).
    // gemini-2.5-pro: since 2026-12-01 the API routes it to 3.8 Flash and bills those rates.
    private static let flashIDs: Set = ["gemini-3.8-flash", "gemini-3.6-flash", "gemini-2.5-pro"]
    private static let flashChange = Date(timeIntervalSince1970: 1_798_790_400)

    public func price(for model: String) -> ModelPrice? {
        let id = Self.normalize(model)
        if Self.flashIDs.contains(id) {
            return now() < Self.flashChange
                ? ModelPrice(input: 0.75, output: 3.75, cacheRead: 0.075)
                : ModelPrice(input: 1.50, output: 7.50, cacheRead: 0.15)
        }
        return Self.table[id]
    }

    /// Exact match after removing routing decorations, so a variant (`-mini`, `-pro`, a newer
    /// minor version) is never priced as its shorter-named sibling.
    private static func normalize(_ model: String) -> String {
        let name = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        return name.replacingOccurrences(
            of: #"(\[1m\]|[-@](\d{8}|\d{4}-\d{2}-\d{2}|latest))+$"#, with: "", options: .regularExpression)
    }

    public func savedUSD(model: String, savedTokens: Int, usage: TokenUsage) -> Double {
        guard savedTokens > 0, let price = price(for: model) else { return 0 }
        let total = usage.totalInput
        let cached = total > 0 ? min(1, max(0, Double(usage.cacheRead) / Double(total))) : 0
        return Double(savedTokens) * (cached * price.cacheRead + (1 - cached) * price.input) / 1_000_000
    }
}
