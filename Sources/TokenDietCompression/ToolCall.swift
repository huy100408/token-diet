/// What a tool result came from. Anything not positively identified as command output counts as a file read.
struct ToolCall {
    var name = "tool"
    var path: String?
    var command: String?
    var isCommandOutput = false
    /// Grep-like lookups; a lockfile hit from one of these is exactly what the model asked for.
    var isTargeted = false
    /// The result is known to start at line 1 and be the whole file.
    var isWholeFile = false
    /// Raw argument text, used to see whether a later call touches the same file.
    var arguments: [UInt8] = []

    var label: String {
        let subject = path ?? command
        return subject.map { "\(name) result for \(String($0.prefix(100)))" } ?? "\(name) result"
    }

    private static let shellTools: Set<String> = [
        "bash", "shell", "exec", "exec_command", "terminal", "run_command", "run_shell_command", "local_shell",
        "execute_command", "shell_command", "run_terminal_cmd", "powershell", "bashoutput",
    ]
    private static let readTools: Set<String> = ["read", "read_file", "view", "cat", "read_file_ide"]
    /// Programs whose output is a log. Everything else might be printing a source file, which must stay exact
    /// because coding agents edit files by matching their text.
    private static let logPrograms: Set<String> = [
        "swift", "xcodebuild", "npm", "npx", "pnpm", "yarn", "bun", "deno", "jest", "vitest", "mocha", "playwright", "tsc",
        "eslint", "vite", "next", "webpack", "cargo", "rustc", "go", "pytest", "tox", "pip", "pip3", "uv", "poetry", "ruff",
        "mypy", "make", "cmake", "ninja", "bazel", "gradle", "gradlew", "mvn", "mvnw", "java", "dotnet", "rspec", "bundle",
        "rake", "phpunit", "composer", "flutter", "dart", "pod", "fastlane", "docker", "brew", "terraform", "ls", "ps", "df", "du",
    ]
    /// Print nothing worth protecting, so they do not change what the rest of the command is.
    private static let quietPrograms: Set<String> = [
        "cd", "echo", "export", "set", "true", "sleep", "mkdir", "touch", "rm", "source", ".", "pwd", "date", "exit",
    ]
    private static let filePrinters: Set<String> = ["cat", "sed", "head", "tail", "nl", "less", "more", "bat"]

    /// `args` is the parsed argument object, `bytes` the buffer it was parsed from.
    init(name: String, args: JSONNode?, bytes: [UInt8]) {
        self.name = name
        if let args { arguments = Array(bytes[args.range]) }
        func arg(_ keys: [String]) -> String? {
            keys.lazy.compactMap { args?[$0]?.string(in: bytes) }.first
        }
        path = arg(["file_path", "path", "filePath", "absolute_path", "target_file", "filename"])
        let lower = name.lowercased()
        isTargeted = lower.contains("grep") || lower.contains("search")
        if Self.shellTools.contains(where: { lower == $0 || lower.hasSuffix("." + $0) || lower.hasSuffix("__" + $0) })
            || lower == "terminal_ide" {
            let node = args?["command"] ?? args?["cmd"]
            var command = node?.string(in: bytes)
            if let parts = node?.items.compactMap({ $0.string(in: bytes) }), !parts.isEmpty {
                let isWrapper = parts.count == 3 && parts[1].hasPrefix("-") && parts[1].hasSuffix("c")
                command = isWrapper ? parts[2] : parts.joined(separator: " ")
            }
            if let command { classify(command) }
        } else if Self.readTools.contains(lower) {
            isWholeFile = ["offset", "limit", "start_line", "end_line", "view_range", "ranges"].allSatisfy { args?[$0] == nil }
            // An explicit line range is as targeted as a grep.
            isTargeted = !isWholeFile
        }
    }

    init() {}

    private mutating func classify(_ command: String) {
        self.command = command
        var sawLog = false, onlyLogs = true
        let statements = command.replacingOccurrences(of: "&&", with: "\n").replacingOccurrences(of: "||", with: "\n")
            .split { $0 == "\n" || $0 == ";" }
        for statement in statements {
            let stages = statement.split(separator: "|").map {
                $0.split(whereSeparator: \.isWhitespace).map(String.init)
            }
            for stage in stages where ["grep", "rg", "jq", "yq", "awk", "egrep", "sed", "head", "tail"].contains(where: stage.contains) {
                isTargeted = true
            }
            guard var words = stages.first else { continue }
            while let first = words.first,
                  first.contains("=") || ["sudo", "time", "nice", "env", "command", "("].contains(first) {
                words.removeFirst()
            }
            guard let first = words.first else { continue }
            let program = String(first.split(separator: "/").last ?? "")
            let gitLog = program == "git" && words.count > 1
                && ["status", "fetch", "pull", "push", "clone", "commit", "checkout", "merge", "rebase"].contains(words[1])
            let prints = words.contains("cat") || statement.contains("$(") || statement.contains("`")
                || stages.contains { $0.first == "xargs" || $0.first == "tee" }
            if !prints, Self.quietPrograms.contains(program) { continue }
            if !prints, gitLog || Self.logPrograms.contains(program) { sawLog = true; continue }
            onlyLogs = false
            if path == nil, Self.filePrinters.contains(program), words.count > 1, let last = words.last, !last.hasPrefix("-") {
                path = last.trimmingCharacters(in: .init(charactersIn: "\"'"))
            }
            if program == "cat", words.count == 2, statements.count == 1, stages.count == 1 { isWholeFile = true }
        }
        isCommandOutput = sawLog && onlyLogs
    }
}
