import Foundation
import TokenDietCore

public final class CLIInstaller: CLIInstalling {
    let home: URL
    let root: URL
    let environment: [String: String]
    let proxyBase: String
    let systemDirs: [String]
    private let loginPath = LoginPath()

    var bin: URL { root.appendingPathComponent("bin", isDirectory: true) }
    private var upstreamsURL: URL { root.appendingPathComponent("upstreams.json") }
    private var createdMarker: URL { root.appendingPathComponent("created-zshrc") }
    private var zshrc: URL { home.appendingPathComponent(".zshrc") }
    private var rcFiles: [URL] {
        [zshrc, home.appendingPathComponent(".bashrc"), home.appendingPathComponent(".config/fish/config.fish")]
    }

    public convenience init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            root: URL = TokenDietPaths.root,
                            environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.init(home: home, root: root, environment: environment,
                  proxyBase: TokenDiet.baseURL, systemDirs: ["/opt/homebrew/bin", "/usr/local/bin"])
    }

    init(home: URL, root: URL, environment: [String: String], proxyBase: String, systemDirs: [String]) {
        self.home = home
        self.root = root
        self.environment = environment
        self.proxyBase = proxyBase
        self.systemDirs = systemDirs
    }

    // MARK: - CLIInstalling

    public func scan() async -> [CLIStatus] {
        let dirs = searchDirs()
        let found = detect(in: dirs)
        var childEnv = environment
        childEnv["HOME"] = home.path
        childEnv["PATH"] = (dirs + ["/usr/bin", "/bin"]).joined(separator: ":")
        let env = childEnv

        let versions = await withTaskGroup(of: (CLIKind, String?).self) { group in
            for (cli, path) in found {
                group.addTask {
                    await withCheckedContinuation { done in
                        DispatchQueue.global().async {
                            let out = run(path, ["--version"], environment: env, timeout: 5)
                            let line = out?.split(whereSeparator: \.isNewline)
                                .first { $0.contains(where: \.isNumber) }
                            done.resume(returning: (cli, line.map { $0.trimmingCharacters(in: .whitespaces) }))
                        }
                    }
                }
            }
            return await group.reduce(into: [CLIKind: String]()) { $0[$1.0] = $1.1 }
        }

        let installed = isInstalled()
        return CLIKind.supported.map { cli in
            guard let path = found[cli] else { return CLIStatus(cli: cli) }
            let route = routing(for: cli)
            let shim = bin.appendingPathComponent(cli.rawValue)
            return CLIStatus(cli: cli, path: path, version: versions[cli],
                             hooked: installed && route.routed && Self.isShim(shim.path), note: route.note)
        }
    }

    public func isInstalled() -> Bool {
        rcFiles.contains { url in
            (try? Data(contentsOf: url)).map { RCBlock.strip($0) != $0 } ?? false
        }
    }

    public func install() async throws {
        let found = detect(in: searchDirs())
        var undo = Undo()
        do {
            try makeDirectory(root)
            try snapshotUpstreams(undo: &undo)
            try writeShims(found, undo: &undo)
            try editRCFiles(found, undo: &undo)
        } catch {
            undo.rollBack()
            throw error
        }
    }

    public func uninstall() async throws {
        for url in rcFiles {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let data = try Data(contentsOf: url)
            let stripped = RCBlock.strip(data)
            guard stripped != data else { continue }
            if url == zshrc, stripped.isEmpty, FileManager.default.fileExists(atPath: createdMarker.path) {
                try FileManager.default.removeItem(at: Self.resolved(url))
            } else {
                try Self.write(stripped, to: url)
            }
        }
        try? FileManager.default.removeItem(at: createdMarker)
        for cli in CLIKind.supported {
            let shim = bin.appendingPathComponent(cli.rawValue)
            if Self.isShim(shim.path) { try FileManager.default.removeItem(at: shim) }
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: bin.path))?.isEmpty == true {
            try FileManager.default.removeItem(at: bin)
        }
    }

    // MARK: - Detection

    private func searchDirs() -> [String] {
        var dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += loginPath.get(shell: environment["SHELL"], environment: environment, home: home)
        dirs += systemDirs
        dirs += [".local/bin", ".npm-global/bin", ".bun/bin"].map { home.appendingPathComponent($0).path }
        var seen = Set<String>()
        let ours = bin.resolvingSymlinksInPath().path
        return dirs.filter {
            $0.hasPrefix("/") && seen.insert($0).inserted
                && URL(fileURLWithPath: $0).resolvingSymlinksInPath().path != ours
        }
    }

    private func detect(in dirs: [String]) -> [CLIKind: String] {
        var found: [CLIKind: String] = [:]
        for cli in CLIKind.supported {
            found[cli] = dirs.lazy.map { $0 + "/" + cli.rawValue }.first { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
                    && FileManager.default.isExecutableFile(atPath: path) && !Self.isShim(path)
            }
        }
        return found
    }

    static func isShim(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 64)) ?? Data()
        return String(decoding: head, as: UTF8.self).contains(Shim.marker)
    }

    // MARK: - Per-CLI routing

    private func routing(for cli: CLIKind) -> (routed: Bool, note: String?) {
        switch cli {
        case .claude:
            let settings = claudeEnv()
            let cloud = ["CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX"].contains {
                !(settings[$0] ?? environment[$0] ?? "").isEmpty
            }
            return cloud ? (false, "Bedrock and Vertex modes are not routed.") : (true, nil)
        case .codex:
            if let provider = codexConfig()["model_provider"], provider != "openai" {
                return (false, "Not routed: Codex is set to a custom model_provider.")
            }
            return (true, nil)
        case .gemini:
            let settings = json(home.appendingPathComponent(".gemini/settings.json"))
            let auth = (settings?["security"] as? [String: Any])?["auth"] as? [String: Any]
            return auth?["selectedType"] as? String == "gemini-api-key"
                ? (true, nil)
                : (false, "Only Gemini API key sign-in can be routed: choose it with /auth, then reinstall.")
        case .aider:
            return (true, nil)
        case .hermes:
            let model = hermesModel()
            let anthropic = model["provider"] == "anthropic"
            guard anthropic || model["base_url"] != nil else {
                return (false, "Not routed: this Hermes provider has no base_url that can be pointed at Token Diet.")
            }
            let url = proxyBase + TokenDiet.cliPathPrefix + "hermes" + (anthropic ? "" : "/v1")
            return (false, "Set model.base_url in ~/.hermes/config.yaml to \(url) (works only while Token Diet runs).")
        case .opencode:
            let url = proxyBase + TokenDiet.cliPathPrefix + "opencode/v1"
            return (false, "Set your provider's baseURL in opencode.json to \(url) (works only while Token Diet runs).")
        case .unknown:
            return (false, nil)
        }
    }

    // MARK: - Config readers (read only)

    private func directory(_ variable: String, _ fallback: String) -> URL {
        environment[variable].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(fallback)
    }

    private func json(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private func text(_ url: URL) -> String {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private func claudeEnv() -> [String: String] {
        let env = json(directory("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("settings.json"))?["env"]
        return (env as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }

    /// Top-level string keys of config.toml.
    private func codexConfig() -> [String: String] {
        var values: [String: String] = [:]
        for line in text(directory("CODEX_HOME", ".codex").appendingPathComponent("config.toml"))
            .split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { break }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let value = Self.unquote(parts[1]) { values[parts[0]] = value }
        }
        return values
    }

    /// `provider` and `base_url` of the `model:` mapping in config.yaml.
    private func hermesModel() -> [String: String] {
        var values: [String: String] = [:]
        var inModel = false
        var indent: Int?
        for line in text(directory("HERMES_HOME", ".hermes").appendingPathComponent("config.yaml"))
            .split(whereSeparator: \.isNewline) {
            let depth = line.prefix { $0 == " " }.count
            if depth == 0 { inModel = line.hasPrefix("model:"); continue }
            guard inModel else { continue }
            if indent == nil { indent = depth }
            guard depth == indent else { continue }
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, let value = Self.unquote(parts[1]) { values[parts[0]] = value }
        }
        return values
    }

    /// A quoted or bare scalar, minus any trailing comment. Nil when empty.
    private static func unquote(_ raw: String) -> String? {
        var value = Substring(raw)
        if let quote = value.first, quote == "\"" || quote == "'" {
            value = value.dropFirst().prefix { $0 != quote }
        } else {
            value = value.prefix { $0 != " " && $0 != "#" && $0 != ";" }
        }
        return value.isEmpty ? nil : String(value)
    }

    // MARK: - Upstream snapshot

    private func isUpstream(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host?.lowercased() else { return false }
        let loopback = ["127.0.0.1", "localhost", "::1", "0.0.0.0"].contains(host)
        let ourPorts = [Int(TokenDiet.port), URL(string: proxyBase)?.port]
        return !(loopback && ourPorts.contains(url.port))
    }

    private func rcExports() -> [String: String] {
        var values: [String: String] = [:]
        for url in rcFiles {
            guard let data = try? Data(contentsOf: url) else { continue }
            for line in String(decoding: RCBlock.strip(data), as: UTF8.self).split(whereSeparator: \.isNewline) {
                var words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                let name: String, raw: String
                if words.first == "export", words.count > 1 {
                    let pair = words[1].split(separator: "=", maxSplits: 1).map(String.init)
                    guard pair.count == 2 else { continue }
                    (name, raw) = (pair[0], pair[1])
                } else if words.first == "set", words.count > 3, words[1].hasPrefix("-"), words[1].contains("x") {
                    words.removeFirst(2)
                    (name, raw) = (words[0], words[1])
                } else {
                    continue
                }
                // Values built from other variables cannot be resolved without running the shell.
                if let value = Self.unquote(raw), !value.contains("$"), !value.contains("`") { values[name] = value }
            }
        }
        return values
    }

    private func snapshotUpstreams(undo: inout Undo) throws {
        // Throws on an undecodable file: it may hold the only copy of the user's upstreams.
        var config = try UpstreamConfig.load(from: upstreamsURL)

        let exports = rcExports()
        for provider in APIProvider.allCases {
            let candidates = provider.baseURLVariables.flatMap {
                [environment[$0], environment["TOKEN_DIET_ORIG_" + $0]]
            } + provider.baseURLVariables.map { exports[$0] }
            if let value = candidates.compactMap({ $0 }).first(where: isUpstream) {
                config.global[provider.rawValue] = value
            }
        }

        func set(_ value: String?, _ cli: CLIKind, _ provider: APIProvider) {
            if let value, isUpstream(value) { config.perCLI[cli.rawValue, default: [:]][provider.rawValue] = value }
        }
        set(claudeEnv()["ANTHROPIC_BASE_URL"], .claude, .anthropic)

        // Codex ignores OPENAI_BASE_URL, so the global value must never apply to it.
        let codexHome = directory("CODEX_HOME", ".codex")
        if let configured = codexConfig()["openai_base_url"] {
            set(configured, .codex, .openai)
        } else {
            // Only auth_mode is looked at; tokens in this file are never read out or logged.
            let chatGPT = json(codexHome.appendingPathComponent("auth.json"))?["auth_mode"] as? String == "chatgpt"
            if FileManager.default.fileExists(atPath: codexHome.path) {
                set(chatGPT ? "https://chatgpt.com/backend-api/codex" : APIProvider.openai.defaultUpstream, .codex, .openai)
            }
        }

        let hermes = hermesModel()
        set(hermes["base_url"], .hermes, hermes["provider"] == "anthropic" ? .anthropic : .openai)

        // OpenCode 1.x uses provider.*.options, newer releases providers.*.settings.
        let opencode = json(home.appendingPathComponent(".config/opencode/opencode.json"))
        for (list, key) in [("provider", "options"), ("providers", "settings")] {
            for provider in [APIProvider.anthropic, .openai] {
                let entry = (opencode?[list] as? [String: Any])?[provider.rawValue] as? [String: Any]
                set((entry?[key] as? [String: Any])?["baseURL"] as? String, .opencode, provider)
            }
        }

        try undo.remember(upstreamsURL)
        try config.save(to: upstreamsURL)
    }

    // MARK: - Writing

    private func writeShims(_ found: [CLIKind: String], undo: inout Undo) throws {
        try makeDirectory(bin)
        for cli in CLIKind.supported {
            let url = bin.appendingPathComponent(cli.rawValue)
            try undo.remember(url)
            if let real = found[cli] {
                let script = Shim.script(cli: cli, real: real, binDir: bin.path, proxyBase: proxyBase,
                                         systemDirs: systemDirs, routed: routing(for: cli).routed)
                try Data(script.utf8).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            } else if Self.isShim(url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    private func editRCFiles(_ found: [CLIKind: String], undo: inout Undo) throws {
        // Setting a Gemini base URL switches its auth mode when no API key sign-in is chosen.
        let providers = APIProvider.allCases.filter {
            $0 != .gemini || found[.gemini] == nil || routing(for: .gemini).routed
        }
        let backups = root.appendingPathComponent("backups", isDirectory: true)
        for url in rcFiles {
            let exists = FileManager.default.fileExists(atPath: url.path)
            guard exists || url == zshrc else { continue }
            let original = exists ? try Data(contentsOf: url) : Data()
            let fish = url.pathExtension == "fish"
            let block = Shim.rcBlock(fish: fish, binDir: bin.path, proxyBase: proxyBase, providers: providers)
            let updated = RCBlock.append(block, to: RCBlock.strip(original))
            guard updated != original else { continue }

            if exists {
                try makeDirectory(backups)
                let backup = backups.appendingPathComponent(String(url.lastPathComponent.drop { $0 == "." }))
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try undo.remember(backup)
                    guard FileManager.default.createFile(atPath: backup.path, contents: original,
                                                         attributes: [.posixPermissions: 0o600]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
            } else {
                try undo.remember(createdMarker)
                try Data().write(to: createdMarker)
            }
            try undo.remember(Self.resolved(url))
            try Self.write(updated, to: url)
        }
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    static func resolved(_ url: URL) -> URL {
        var url = url
        for _ in 0..<32 {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else { break }
            url = URL(fileURLWithPath: target, relativeTo: url.deletingLastPathComponent()).absoluteURL
        }
        return url
    }

    /// Atomic replace that writes through symlinks and keeps the file's permissions.
    static func write(_ data: Data, to url: URL) throws {
        let target = resolved(url)
        let mode = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.posixPermissions]
        let temp = target.deletingLastPathComponent().appendingPathComponent(".token-diet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard FileManager.default.createFile(atPath: temp.path, contents: data,
                                             attributes: [.posixPermissions: mode ?? 0o644]) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: target.path])
        }
        // createFile applies the umask; set the exact mode.
        if let mode { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path) }
        guard rename(temp.path, target.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
    }
}

/// Previous contents of every file an install touches.
private struct Undo {
    private var files: [(url: URL, data: Data?, mode: Any?)] = []

    mutating func remember(_ url: URL) throws {
        let exists = FileManager.default.fileExists(atPath: url.path)
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions]
        files.append((url, exists ? try Data(contentsOf: url) : nil, mode))
    }

    func rollBack() {
        for file in files.reversed() {
            if let data = file.data {
                if (try? Data(contentsOf: file.url)) == data { continue }
                try? CLIInstaller.write(data, to: file.url)
                if let mode = file.mode {
                    try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.url.path)
                }
            } else {
                try? FileManager.default.removeItem(at: file.url)
            }
        }
    }
}

private final class LoginPath: @unchecked Sendable {
    private let lock = NSLock()
    private var dirs: [String]?

    func get(shell: String?, environment: [String: String], home: URL) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if let dirs { return dirs }
        var result: [String] = []
        if let shell {
            var environment = environment
            environment["HOME"] = home.path
            let out = run(shell, ["-ilc", "echo __TD__; /usr/bin/printenv PATH; echo __TD__"],
                          environment: environment, timeout: 3)
            let parts = out?.components(separatedBy: "__TD__\n") ?? []
            if parts.count >= 3 {
                result = parts[1].trimmingCharacters(in: .newlines).split(separator: ":").map(String.init)
            }
        }
        dirs = result
        return result
    }
}

/// Runs a program and returns its stdout, or nil on failure or timeout.
/// Output goes to a file so a lingering grandchild cannot hold a pipe open.
private func run(_ path: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval) -> String? {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent("td-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: output) }
    guard FileManager.default.createFile(atPath: output.path, contents: nil),
          let handle = try? FileHandle(forWritingTo: output) else { return nil }
    defer { try? handle.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = handle
    process.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    guard (try? process.run()) != nil else { return nil }
    if done.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        if done.wait(timeout: .now() + 0.5) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        return nil
    }
    return (try? Data(contentsOf: output)).map { String(decoding: $0, as: UTF8.self) }
}
