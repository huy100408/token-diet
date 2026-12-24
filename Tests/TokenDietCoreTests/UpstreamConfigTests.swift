import XCTest
@testable import TokenDietCore

final class UpstreamConfigTests: XCTestCase {
    func testLookupOrderAndRoundTrip() throws {
        let config = UpstreamConfig(global: ["anthropic": "http://global"], perCLI: ["claude": ["anthropic": "http://localhost:20128/v1"]])
        XCTAssertEqual(config.upstream(for: .anthropic, cli: .claude), "http://localhost:20128/v1")
        XCTAssertEqual(config.upstream(for: .anthropic, cli: .aider), "http://global")
        XCTAssertEqual(config.upstream(for: .gemini, cli: .gemini), APIProvider.gemini.defaultUpstream)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())/upstreams.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try config.save(to: url)
        XCTAssertEqual(try UpstreamConfig.load(from: url), config)
    }
}
