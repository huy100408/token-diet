import Network
import TokenDietCore
import XCTest
@testable import TokenDietInstaller

final class CLIInstallerTests: XCTestCase {
    private var base: URL!
    private var home: URL!
    private var root: URL!
    private var tools: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        // Spaces and quotes in every path the scripts embed.
        base = fm.temporaryDirectory.appendingPathComponent("td it's \"q\" $x \(UUID().uuidString)")
        home = base.appendingPathComponent("home dir")
        root = home.appendingPathComponent(".token-diet")
        tools = base.appendingPathComponent("real tools")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: base) }

    private func installer(env: [String: String] = [:], proxy: String = "http://127.0.0.1:1") -> CLIInstaller {
        var environment = ["PATH": tools.path]
        environment.merge(env) { $1 }
        return CLIInstaller(home: home, root: root, environment: environment, proxyBase: proxy, systemDirs: [])
    }

    private func put(_ path: String, _ text: String, mode: Int = 0o644) throws {
        let url = home.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private func read(_ path: String) -> Data? { try? Data(contentsOf: home.appendingPathComponent(path)) }

    private func fakeCLI(_ name: String) throws {
        let script = """
        #!/bin/sh
        if [ "$1" = --version ]; then echo "\(name) 1.2.3"; exit 0; fi
        for a in "$@"; do printf 'ARG=%s\\n' "$a"; done
        for v in X_TOKEN_DIET_CLI ANTHROPIC_BASE_URL ANTHROPIC_API_BASE OPENAI_BASE_URL OPENAI_API_BASE GOOGLE_GEMINI_BASE_URL; do
          eval "printf '%s=%s\\n' $v \\"\\${$v-<unset>}\\""
        done
        """
        let url = tools.appendingPathComponent(name)
        try Data(script.utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @discardableResult
    private func sh(_ shell: String, _ args: [String], env: [String: String] = [:]) throws -> (Int32, [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = args
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path, "TMPDIR": base.path].merging(env) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,
                String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
    }

    private func shim(_ cli: String, _ args: [String] = [], env: [String: String] = [:]) throws -> (args: [String], env: [String: String]) {
        let (status, lines) = try sh("/bin/sh", [root.appendingPathComponent("bin/\(cli)").path] + args, env: env)
        XCTAssertEqual(status, 0)
        var argv: [String] = [], vars: [String: String] = [:]
        for line in lines {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if pair[0] == "ARG" { argv.append(pair[1]) } else if pair.count == 2 { vars[pair[0]] = pair[1] }
        }
        return (argv, vars)
    }

    private func healthServer() throws -> (NWListener, String) {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                let reply = Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8)
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: .global())
        XCTAssertEqual(ready.wait(timeout: .now() + 5), .success)
        return (listener, "http://127.0.0.1:\(try XCTUnwrap(listener.port).rawValue)")
    }

    // MARK: rc files

    func testRoundTripIsByteIdentical() async throws {
        for content in ["", "a=1", "a=1\n", "a=1\n\n\n", "a=1\r\nb=2\r\n", "a=1\r\n\r\n", "\n", "# \u{FFFD} é"] {
            for name in [".zshrc", ".bashrc", ".config/fish/config.fish"] { try put(name, content, mode: 0o600) }
            try await installer().install()
            try await installer().uninstall()
            for name in [".zshrc", ".bashrc", ".config/fish/config.fish"] {
                XCTAssertEqual(read(name), Data(content.utf8), "\(name) \(content.debugDescription)")
                let mode = try fm.attributesOfItem(atPath: home.appendingPathComponent(name).path)[.posixPermissions]
                XCTAssertEqual(mode as? Int, 0o600)
            }
        }
    }

    func testMissingFilesAndCreatedZshrc() async throws {
        let subject = installer()
        try await subject.install()
        XCTAssertTrue(subject.isInstalled())
        XCTAssertNotNil(read(".zshrc"))
        XCTAssertNil(read(".bashrc"))
        XCTAssertNil(read(".config/fish/config.fish"))
        try Data("db".utf8).write(to: root.appendingPathComponent("telemetry.db"))
        try await subject.uninstall()
        XCTAssertFalse(subject.isInstalled())
        XCTAssertNil(read(".zshrc"))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("telemetry.db").path))
    }

    func testSymlinkedRCIsWrittenThrough() async throws {
        try put("dotfiles/zshrc", "alias x=y", mode: 0o640)
        let link = home.appendingPathComponent(".zshrc")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "dotfiles/zshrc")
        try await installer().install()
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), "dotfiles/zshrc")
        XCTAssertTrue(String(decoding: try XCTUnwrap(read("dotfiles/zshrc")), as: UTF8.self).contains(RCBlock.begin))
        try await installer().uninstall()
        XCTAssertEqual(read("dotfiles/zshrc"), Data("alias x=y".utf8))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), "dotfiles/zshrc")
    }

    func testIdempotentAndUserLinesAfterBlockSurvive() async throws {
        try put(".zshrc", "one")
        try await installer().install()
        let first = try XCTUnwrap(read(".zshrc"))
        try await installer().install()
        XCTAssertEqual(read(".zshrc"), first)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("backups/zshrc")), Data("one".utf8))
        try put(".zshrc", String(decoding: first, as: UTF8.self) + "two\n")
        try await installer().uninstall()
        XCTAssertEqual(read(".zshrc"), Data("one\ntwo\n".utf8))
    }

    func testHalfBlockNeverEatsUserContent() async throws {
        for content in ["a\n\(RCBlock.begin)\nkeep\n", "a\n\(RCBlock.end)\nkeep\n"] {
            try put(".zshrc", content)
            try await installer().install()
            try await installer().install()
            try await installer().uninstall()
            XCTAssertEqual(read(".zshrc"), Data(content.utf8))
        }
    }

    func testRCSyntaxAndShellBehaviour() async throws {
        let (listener, up) = try healthServer()
        defer { listener.cancel() }
        try put(".zshrc", "export ANTHROPIC_BASE_URL=https://mine.example")
        try put(".bashrc", "")
        try await installer(proxy: up).install()
        let zshrc = home.appendingPathComponent(".zshrc").path
        XCTAssertEqual(try sh("/bin/zsh", ["-n", zshrc]).0, 0)
        XCTAssertEqual(try sh("/bin/bash", ["-n", home.appendingPathComponent(".bashrc").path]).0, 0)

        let probe = ". \"$HOME/.zshrc\"; echo \"$ANTHROPIC_BASE_URL\"; echo \"$OPENAI_BASE_URL\"; echo \"${PATH%%:*}\""
        for shell in ["/bin/zsh", "/bin/bash"] {
            let lines = try sh(shell, shell.hasSuffix("zsh") ? ["-f", "-c", probe] : ["-c", probe]).1
            XCTAssertEqual(lines, [up, up + "/v1", root.appendingPathComponent("bin").path])
        }
        listener.cancel()
        // A child of a routed shell, opened after the app quit, gets the user's own values back.
        let inherited = ["ANTHROPIC_BASE_URL": up, "TOKEN_DIET_ORIG_ANTHROPIC_BASE_URL": "https://mine.example",
                         "OPENAI_BASE_URL": up + "/v1"]
        try await Task.sleep(nanoseconds: 200_000_000)
        let lines = try sh("/bin/zsh", ["-f", "-c", ". \"$HOME/.bashrc\"; echo \"$ANTHROPIC_BASE_URL\"; echo \"${OPENAI_BASE_URL-unset}\""], env: inherited).1
        XCTAssertEqual(lines, ["https://mine.example", "unset"])
    }

    func testFailureRollsBack() async throws {
        try fakeCLI("claude")
        try put(".zshrc", "z")
        try put(".config/fish/config.fish", "f")
        let fish = home.appendingPathComponent(".config/fish").path
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fish)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fish) }
        do {
            try await installer().install()
            XCTFail("expected failure")
        } catch {}
        XCTAssertEqual(read(".zshrc"), Data("z".utf8))
        XCTAssertEqual(read(".config/fish/config.fish"), Data("f".utf8))
        XCTAssertNil(read(".token-diet/bin/claude"))
        XCTAssertNil(read(".token-diet/upstreams.json"))
    }

    // MARK: upstreams

    func testSnapshotSourcesAndPrecedence() async throws {
        try put(".zshrc", "export ANTHROPIC_BASE_URL=\"https://rc.example\" # c\nexport OPENAI_BASE_URL='https://rc-openai.example/v1'\nexport GEMINI_API_BASE_URL=$OTHER\n")
        try put(".claude/settings.json", #"{"env":{"ANTHROPIC_BASE_URL":"http://localhost:20128/v1"}}"#)
        try put(".codex/auth.json", #"{"auth_mode":"chatgpt","tokens":{"access_token":"secret"}}"#)
        try put(".codex/config.toml", "model = \"m\"\n[profiles.x]\nopenai_base_url = \"https://nope\"\n")
        try put(".hermes/config.yaml", "model:\n  provider: custom\n  base_url: https://hermes.example/v1\nother:\n  base_url: https://nope\n")
        try await installer(env: ["ANTHROPIC_BASE_URL": "https://env.example"]).install()

        let url = root.appendingPathComponent("upstreams.json")
        var config = try UpstreamConfig.load(from: url)
        XCTAssertEqual(config.global, ["anthropic": "https://env.example", "openai": "https://rc-openai.example/v1"])
        XCTAssertEqual(config.upstream(for: .anthropic, cli: .claude), "http://localhost:20128/v1")
        XCTAssertEqual(config.upstream(for: .openai, cli: .codex), "https://chatgpt.com/backend-api/codex")
        XCTAssertEqual(config.upstream(for: .openai, cli: .hermes), "https://hermes.example/v1")
        XCTAssertFalse(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("secret"))

        // Everything now points at ourselves: the good snapshot stays.
        try put(".claude/settings.json", #"{"env":{"ANTHROPIC_BASE_URL":"http://localhost:4848/_td/claude"}}"#)
        try put(".codex/config.toml", "openai_base_url = \"http://127.0.0.1:4848/v1\"\n")
        try put(".zshrc", "")
        try await installer(env: ["ANTHROPIC_BASE_URL": "http://127.0.0.1:4848"]).install()
        config = try UpstreamConfig.load(from: url)
        XCTAssertEqual(config.upstream(for: .anthropic, cli: .claude), "http://localhost:20128/v1")
        XCTAssertEqual(config.upstream(for: .anthropic, cli: .unknown), "https://env.example")
        XCTAssertEqual(config.upstream(for: .openai, cli: .codex), "https://chatgpt.com/backend-api/codex")
    }

    // MARK: shims

    func testScanStatusAndShimSkipping() async throws {
        for cli in CLIKind.supported { try fakeCLI(cli.rawValue) }
        try await installer().install()
        let path = root.appendingPathComponent("bin").path + ":" + tools.path
        let statuses = await installer(env: ["PATH": path]).scan()
        for status in statuses {
            XCTAssertEqual(status.path, tools.appendingPathComponent(status.cli.rawValue).path)
            XCTAssertEqual(status.version, "\(status.cli.rawValue) 1.2.3")
        }
        XCTAssertEqual(statuses.filter(\.hooked).map(\.cli), [.claude, .codex, .aider])
        XCTAssertTrue(statuses.filter { !$0.hooked }.allSatisfy { $0.note != nil })
        let mode = try fm.attributesOfItem(atPath: root.appendingPathComponent("bin/claude").path)[.posixPermissions]
        XCTAssertEqual(mode as? Int, 0o755)
    }

    func testShimsWithProxyUpAndDown() async throws {
        let (listener, up) = try healthServer()
        defer { listener.cancel() }
        for cli in CLIKind.supported { try fakeCLI(cli.rawValue) }
        try put(".gemini/settings.json", #"{"security":{"auth":{"selectedType":"gemini-api-key"}}}"#)
        try await installer(proxy: up).install()
        let tricky = ["a b", "it's", "$HOME", "*", ""]
        let inline = #"{"env":{"ANTHROPIC_BASE_URL":"\#(up)/_td/claude"}}"#

        var out = try shim("claude", tricky)
        XCTAssertEqual(out.args, ["--settings", inline] + tricky)
        XCTAssertEqual(out.env["ANTHROPIC_BASE_URL"], up + "/_td/claude")
        XCTAssertEqual(out.env["X_TOKEN_DIET_CLI"], "claude")
        XCTAssertEqual(try shim("claude", ["update"]).args, ["update"])

        out = try shim("codex", ["exec", "hi there"])
        XCTAssertEqual(out.args, ["-c", "openai_base_url=\"\(up)/_td/codex/v1\"", "exec", "hi there"])
        XCTAssertEqual(try shim("codex", ["login"]).args, ["login"])

        out = try shim("aider")
        XCTAssertEqual(out.env["OPENAI_API_BASE"], up + "/_td/aider/v1")
        XCTAssertEqual(out.env["ANTHROPIC_API_BASE"], up + "/_td/aider")
        XCTAssertEqual(try shim("gemini").env["GOOGLE_GEMINI_BASE_URL"], up + "/_td/gemini")

        // Hooks cannot route Hermes: args pass through and the shell block's proxy URL is removed.
        out = try shim("hermes", ["gateway", "run"], env: ["OPENAI_BASE_URL": up + "/v1"])
        XCTAssertEqual(out.args, ["gateway", "run"])
        XCTAssertEqual(out.env["OPENAI_BASE_URL"], "<unset>")

        listener.cancel()
        try await Task.sleep(nanoseconds: 200_000_000)
        let env = ["ANTHROPIC_BASE_URL": up, "TOKEN_DIET_ORIG_ANTHROPIC_BASE_URL": "https://mine.example",
                   "OPENAI_BASE_URL": "https://own.example/v1"]
        for cli in ["claude", "codex", "aider", "gemini"] {
            out = try shim(cli, tricky, env: env)
            XCTAssertEqual(out.args, tricky, cli)
            XCTAssertEqual(out.env["ANTHROPIC_BASE_URL"], "https://mine.example", cli)
            XCTAssertEqual(out.env["OPENAI_BASE_URL"], "https://own.example/v1", cli)
            XCTAssertEqual(out.env["X_TOKEN_DIET_CLI"], cli)
        }
    }

    func testClaudeUserSettingsAreMerged() async throws {
        let (listener, up) = try healthServer()
        defer { listener.cancel() }
        try fakeCLI("claude")
        try await installer(proxy: up).install()
        let url = up + "/_td/claude"

        func merged(_ json: String) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        }
        for input in ["{}", #"{"model":"m"}"#, #"{"env":{}}"#, #"{"env":{"K":"v"},"model":"m"}"#] {
            let out = try shim("claude", ["--settings", input, "-p"])
            XCTAssertEqual(out.args.count, 3, input)
            let result = try merged(out.args[1])
            XCTAssertEqual((result["env"] as? [String: String])?["ANTHROPIC_BASE_URL"], url, input)
            XCTAssertEqual(result["model"] as? String, try merged(input)["model"] as? String)
        }

        let file = base.appendingPathComponent("my settings.json")
        try Data(#"{"env":{"KEY":"secret"}}"#.utf8).write(to: file)
        let out = try shim("claude", ["--settings=\(file.path)"])
        XCTAssertEqual(out.args.count, 1)
        XCTAssertFalse(out.args[0].contains("secret"))
        let copy = try String(contentsOfFile: String(out.args[0].dropFirst("--settings=".count)), encoding: .utf8)
        XCTAssertEqual((try merged(copy)["env"] as? [String: String]), ["KEY": "secret", "ANTHROPIC_BASE_URL": url])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"env":{"KEY":"secret"}}"#)

        for untouched in [#"{"env":{"ANTHROPIC_BASE_URL":"https://own"}}"#, "/nonexistent.json", "{broken"] {
            XCTAssertEqual(try shim("claude", ["--settings", untouched]).args, ["--settings", untouched])
        }
    }

    func testShimFindsMovedBinaryWithoutRecursing() async throws {
        try fakeCLI("aider")
        try await installer().install()
        let moved = base.appendingPathComponent("moved")
        try fm.moveItem(at: tools, to: moved)
        let bin = root.appendingPathComponent("bin").path
        let out = try shim("aider", ["x"], env: ["PATH": "\(bin):\(moved.path):/usr/bin:/bin"])
        XCTAssertEqual(out.args, ["x"])
        XCTAssertEqual(try sh("/bin/sh", [bin + "/aider"], env: ["PATH": "\(bin):/usr/bin:/bin"]).0, 127)
    }
}
