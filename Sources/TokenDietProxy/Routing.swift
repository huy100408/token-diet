import Foundation
import TokenDietCore

enum Routing {
    static let hopByHop: Set<String> = [
        "connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "proxy-connection",
        "te", "trailer", "transfer-encoding", "upgrade",
    ]

    /// Caller identity plus the target with any `/_td/<cli>` prefix removed.
    static func caller(for request: HTTPRequest) -> (cli: CLIKind, target: String) {
        var target = request.target
        if target.hasPrefix(TokenDiet.cliPathPrefix) {
            let rest = target.dropFirst(TokenDiet.cliPathPrefix.count)
            let name = rest.prefix { $0 != "/" && $0 != "?" }
            target = String(rest.dropFirst(name.count))
            if !target.hasPrefix("/") { target = "/" + target }
            return (CLIKind(rawValue: String(name)) ?? .unknown, target)
        }
        if let value = request.header(TokenDiet.cliHeader), let cli = CLIKind(rawValue: value.lowercased()) {
            return (cli, target)
        }
        let agent = request.header("user-agent")?.lowercased() ?? ""
        let known: [(String, CLIKind)] = [
            ("claude-cli", .claude), ("claude-code", .claude), ("hermes", .hermes), ("codex", .codex),
            ("aider", .aider), ("opencode", .opencode), ("geminicli", .gemini), ("gemini-cli", .gemini),
        ]
        return (known.first { agent.contains($0.0) }?.1 ?? .unknown, target)
    }

    static func path(of target: String) -> String { String(target.prefix { $0 != "?" }) }

    static func provider(path: String, request: HTTPRequest, cli: CLIKind) -> APIProvider {
        if path.hasPrefix("/v1/messages") { return .anthropic }
        if path.hasPrefix("/v1/chat/completions") || path.hasPrefix("/v1/responses") { return .openai }
        if path.hasPrefix("/v1beta/") || path.hasSuffix(":generateContent")
            || path.hasSuffix(":streamGenerateContent") || path.hasSuffix(":countTokens") { return .gemini }
        // Shared or unknown paths: the vendor headers decide, so a key is never sent to the wrong vendor.
        if request.header("anthropic-version") != nil { return .anthropic }
        if request.header("x-goog-api-key") != nil { return .gemini }
        if path.hasPrefix("/v1/") { return .openai }
        switch cli {
        case .claude: return .anthropic
        case .gemini: return .gemini
        default: return .openai
        }
    }

    /// Nil when the upstream base or the resulting URL is unusable. Works on encoded strings only.
    static func url(base: String, provider: APIProvider, target: String) -> URL? {
        guard var components = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host?.isEmpty == false,
              components.query == nil, components.fragment == nil else { return nil }
        var basePath = components.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        components.percentEncodedPath = ""
        guard let origin = components.string else { return nil }

        var path = path(of: target)
        let query = target.dropFirst(path.count)
        if provider == .openai {
            if path == "/v1" || path.hasPrefix("/v1/") { path.removeFirst(3) }
            if basePath.isEmpty { basePath = "/v1" }
        } else {
            for suffix in ["/v1", "/v1beta"] where basePath.hasSuffix(suffix) {
                basePath.removeLast(suffix.count)
                break
            }
        }
        return URL(string: origin + basePath + path + query, encodingInvalidCharacters: false)
    }

    static func isSelf(_ url: URL, port: UInt16) -> Bool {
        var host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host.hasPrefix("::ffff:") { host.removeFirst(7) }
        let loopback = host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "::"
            || host == "0.0.0.0" || host == "0" || host.hasPrefix("127.")
        return loopback && (url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)) == Int(port)
    }

    static func isGeneration(method: String, path: String) -> Bool {
        method == "POST" && ["/v1/messages", "/chat/completions", "/responses", "/responses/compact", "/v1/completions",
                             ":generateContent", ":streamGenerateContent"].contains { path.hasSuffix($0) }
    }
}
