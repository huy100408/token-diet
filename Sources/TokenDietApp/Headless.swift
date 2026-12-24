import AppKit
import TokenDietCore
import TokenDietInstaller
import TokenDietUI

/// `--render-launch-kit <dir>`: sends scripts/samples through a sandboxed proxy and a mock upstream, then renders
/// the dashboard offscreen. Opens no window and refuses to run against the real home directory.
@MainActor
enum Headless {
    static func run(output: URL) -> Never {
        let environment = ProcessInfo.processInfo.environment
        guard let root = environment["TOKEN_DIET_HOME"], !root.isEmpty,
              let upstream = environment["MOCK_UPSTREAM"], !upstream.isEmpty else {
            fail("Set TOKEN_DIET_HOME and MOCK_UPSTREAM (see scripts/prepare-launch-kit.sh)")
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                try await render(root: URL(fileURLWithPath: root, isDirectory: true), upstream: upstream, output: output)
                exit(0)
            } catch {
                fail("\(error)")
            }
        }
        app.run()
        exit(1)
    }

    private static func render(root: URL, upstream: String, output: URL) async throws {
        let home = root.appendingPathComponent("fake-home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try await CLIInstaller(home: home).install()
        // Replaces the snapshot install() just took, so no sample can reach a real API.
        try UpstreamConfig(global: Dictionary(uniqueKeysWithValues: APIProvider.allCases.map { ($0.rawValue, upstream) })).save()

        let suite = "dev.tokendiet.launchkit.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.featureUnsupported) }
        defer { defaults.removePersistentDomain(forName: suite) }

        let port = try freePort()
        let model = try makeModel(port: port, home: home, defaults: defaults)
        await model.start()
        for (file, path) in [
            ("gemini", "/_td/gemini/v1beta/models/gemini-3-flash:generateContent"),
            ("codex", "/_td/codex/v1/responses"),
            ("claude", "/_td/claude/v1/messages"),
        ] {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try Data(contentsOf: URL(fileURLWithPath: "scripts/samples/\(file).json"))
            let (_, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        }
        try await Task.sleep(for: .seconds(1)) // the dashboard coalesces refreshes
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try LaunchKitRenderer.render(model: model, to: output)
    }

    private static func freePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 ? getsockname(descriptor, $0, &length) : -1
            }
        }
        guard status == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        return UInt16(bigEndian: address.sin_port)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(2)
    }
}
