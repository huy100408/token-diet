import Foundation
import TokenDietCore

/// Side tap on a response body. Reads SSE line by line, or buffers plain JSON until `finish()`.
struct UsageParser {
    private let provider: APIProvider
    private var isSSE: Bool?
    private var pending = Data()
    private var usage = TokenUsage()
    private var reported = false
    private var textBytes = 0
    private(set) var model: String?

    private static let limit = 32 * 1024 * 1024

    init(provider: APIProvider, contentType: String) {
        self.provider = provider
        if contentType.lowercased().contains("text/event-stream") { isSSE = true }
    }

    mutating func feed(_ data: Data) {
        guard pending.count <= Self.limit else { return }
        pending.append(data)
        if isSSE == nil, pending.count >= 6 {
            isSSE = pending.starts(with: Data("event:".utf8)) || pending.starts(with: Data("data:".utf8))
        }
        guard isSSE == true else { return }
        while let newline = pending.firstIndex(of: 0x0A) {
            line(pending[pending.startIndex..<newline])
            pending = Data(pending[pending.index(after: newline)...])
        }
    }

    /// `usage` is nil when the provider reported none.
    mutating func finish() -> (usage: TokenUsage?, estimatedOutput: Int) {
        if isSSE == true {
            line(pending)
        } else if let json = try? JSONSerialization.jsonObject(with: pending) {
            // Gemini without `alt=sse` streams an array of response objects.
            for object in (json as? [Any]) ?? [json] { apply(object) }
        }
        pending = Data()
        return (reported ? usage : nil, TokenEstimator.estimate(utf8Count: textBytes))
    }

    private mutating func line(_ line: Data) {
        guard line.starts(with: Data("data:".utf8)) else { return }
        // Skip decoding the many delta events that cannot matter.
        let wanted = line.range(of: Data("usage".utf8)) != nil
            || (!reported && provider == .openai && line.range(of: Data("delta".utf8)) != nil)
        guard wanted, let json = try? JSONSerialization.jsonObject(with: line.dropFirst(5)) else { return }
        apply(json)
    }

    private mutating func apply(_ json: Any) {
        guard let object = json as? [String: Any] else { return }
        let message = object["message"] as? [String: Any]
        let response = object["response"] as? [String: Any]
        model = (object["model"] ?? message?["model"] ?? response?["model"] ?? object["modelVersion"]) as? String ?? model

        // Text size, only used when the client did not ask for usage.
        if provider == .openai {
            if let delta = object["delta"] as? String { textBytes += delta.utf8.count }
            for choice in object["choices"] as? [[String: Any]] ?? [] {
                let content = (choice["delta"] as? [String: Any])?["content"] as? String
                textBytes += content?.utf8.count ?? 0
            }
        }

        let key = provider == .gemini ? "usageMetadata" : "usage"
        guard let fields = (object[key] ?? message?[key] ?? response?[key]) as? [String: Any] else { return }
        func count(_ name: String, in source: [String: Any]? = nil) -> Int? {
            ((source ?? fields)[name] as? NSNumber).map { max(0, min($0.intValue, 1 << 40)) }
        }
        switch provider {
        case .anthropic:
            // message_delta repeats cumulative values, so overwrite rather than add.
            if let v = count("input_tokens") { usage.input = v; reported = true }
            if let v = count("cache_read_input_tokens") { usage.cacheRead = v }
            if let v = count("cache_creation_input_tokens") { usage.cacheWrite = v }
            if let v = count("output_tokens") { usage.output = v }
        case .openai:
            guard let total = count("prompt_tokens") ?? count("input_tokens") else { return }
            let details = (fields["prompt_tokens_details"] ?? fields["input_tokens_details"]) as? [String: Any]
            usage.cacheRead = details.flatMap { count("cached_tokens", in: $0) } ?? 0
            usage.input = max(0, total - usage.cacheRead)
            usage.output = count("completion_tokens") ?? count("output_tokens") ?? 0
            reported = true
        case .gemini:
            guard let total = count("promptTokenCount") else { return }
            usage.cacheRead = count("cachedContentTokenCount") ?? 0
            usage.input = max(0, total - usage.cacheRead)
            usage.output = (count("candidatesTokenCount") ?? 0) + (count("thoughtsTokenCount") ?? 0)
            reported = true
        }
    }
}
