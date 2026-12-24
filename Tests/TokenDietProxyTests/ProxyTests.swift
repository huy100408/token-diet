import Foundation
import Network
import TokenDietCore
import XCTest
import os
@testable import TokenDietProxy

// MARK: - Raw socket helpers

private final class Socket: @unchecked Sendable {
    let connection: NWConnection
    private var buffer = Data()

    init(_ connection: NWConnection) {
        self.connection = connection
        connection.start(queue: .global())
    }
    convenience init(port: UInt16) {
        self.init(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any, using: .tcp))
    }

    func send(_ text: String) { send(Data(text.utf8)) }
    func send(_ data: Data) { connection.send(content: data, completion: .idempotent) }
    func close() { connection.cancel() }

    /// False at end of stream.
    func receive() async -> Bool {
        await withCheckedContinuation { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                if let data { self.buffer.append(data) }
                done.resume(returning: data?.isEmpty == false)
            }
        }
    }

    var text: String { String(decoding: buffer, as: UTF8.self) }

    func read(until marker: String) async -> String {
        while !text.contains(marker) { if await !receive() { break } }
        return text
    }

    /// Reads one framed response, leaving any following bytes buffered.
    func response() async -> (status: Int, head: String, body: String) {
        let end = Data("\r\n\r\n".utf8)
        while buffer.range(of: end) == nil { if await !receive() { return (0, text, "") } }
        guard let split = buffer.range(of: end) else { return (0, "", "") }
        let head = String(decoding: buffer[buffer.startIndex..<split.lowerBound], as: UTF8.self)
        buffer = Data(buffer[split.upperBound...])
        let status = Int(head.split(separator: " ").dropFirst().first ?? "") ?? 0
        var body = Data()
        if head.lowercased().contains("transfer-encoding: chunked") {
            while true {
                while buffer.range(of: Data("\r\n".utf8)) == nil { if await !receive() { return (status, head, "") } }
                guard let line = buffer.range(of: Data("\r\n".utf8)) else { break }
                let size = Int(String(decoding: buffer[buffer.startIndex..<line.lowerBound], as: UTF8.self), radix: 16) ?? 0
                buffer = Data(buffer[line.upperBound...])
                while buffer.count < size + 2 { if await !receive() { return (status, head, "") } }
                body.append(buffer.prefix(size))
                buffer = Data(buffer.dropFirst(size + 2))
                if size == 0 { break }
            }
        } else if let line = head.lowercased().components(separatedBy: "\r\n").first(where: { $0.hasPrefix("content-length:") }),
                  let size = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) {
            while buffer.count < size { if await !receive() { break } }
            body = Data(buffer.prefix(size))
            buffer = Data(buffer.dropFirst(size))
        }
        return (status, head, String(decoding: body, as: UTF8.self))
    }
}

private struct Seen: Sendable {
    var head: String
    var body: Data
    var line: String { head.components(separatedBy: "\r\n").first ?? "" }
}

private final class Upstream: Sendable {
    typealias Handler = @Sendable (Seen, Socket) async -> Void
    let listener: NWListener
    private let log = OSAllocatedUnfairLock<[Seen]>(initialState: [])
    var requests: [Seen] { log.withLock { $0 } }
    var url: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(_ handler: @escaping Handler) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let log = log
        listener.newConnectionHandler = { connection in
            let socket = Socket(connection)
            Task {
                let text = await socket.read(until: "\r\n\r\n")
                guard text.contains("\r\n\r\n") else { return }
                let request = await socket.requestAfterHead()
                log.withLock { $0.append(request) }
                await handler(request, socket)
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { done.resume() } }
            listener.start(queue: .global())
        }
    }
    deinit { listener.cancel() }
}

private extension Socket {
    func requestAfterHead() async -> Seen {
        let end = Data("\r\n\r\n".utf8)
        guard let split = buffer.range(of: end) else { return Seen(head: "", body: Data()) }
        let head = String(decoding: buffer[buffer.startIndex..<split.lowerBound], as: UTF8.self)
        let length = head.lowercased().components(separatedBy: "\r\n")
            .first { $0.hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        while buffer.distance(from: split.upperBound, to: buffer.endIndex) < length { if await !receive() { break } }
        return Seen(head: head, body: Data(buffer[split.upperBound...]))
    }

    func answer(_ body: String, status: String = "200 OK", type: String = "application/json", headers: String = "") {
        send("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n\(headers)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)")
    }
}

// MARK: - Fakes

private struct FakeCompressor: PromptCompressing {
    func compress(body: Data, provider: APIProvider, settings: CompressionSettings) -> CompressionResult {
        let out = Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: "FAT", with: "").utf8)
        return CompressionResult(body: out, report: CompressionReport(rawTokens: 100, dietTokens: 70, stagesApplied: [.whitespace]))
    }
}
private struct FakePricing: PricingProviding {
    func price(for model: String) -> ModelPrice? { nil }
    func savedUSD(model: String, savedTokens: Int, usage: TokenUsage) -> Double { Double(savedTokens) }
}
private final class Store: TelemetryStoring {
    let records = OSAllocatedUnfairLock<[RequestRecord]>(initialState: [])
    let fails: Bool
    init(fails: Bool = false) { self.fails = fails }
    func record(_ record: RequestRecord) throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        records.withLock { $0.append(record) }
    }
    func recent(limit: Int) throws -> [RequestRecord] { [] }
    func summary(_ range: TimeRange) throws -> UsageSummary { UsageSummary() }
    func series(_ range: TimeRange) throws -> [UsagePoint] { [] }
    func byCLI(_ range: TimeRange) throws -> [CLIUsage] { [] }
    func clear() throws {}
}

// MARK: - Tests

final class ProxyTests: XCTestCase {
    private var proxy: ProxyServer?

    override func tearDown() async throws {
        await proxy?.stop()
        proxy = nil
    }

    private func start(_ upstream: String, store: Store = Store(), bypass: Bool = false) async throws -> UInt16 {
        let server = ProxyServer(
            port: 0, compressor: FakeCompressor(), pricing: FakePricing(), telemetry: store,
            settings: { CompressionSettings(bypassMode: bypass) },
            upstreams: { UpstreamConfig(global: ["anthropic": upstream + "/v1", "openai": upstream, "gemini": upstream]) })
        proxy = server
        try await server.start()
        for await event in server.events { if case .started(let port) = event { return port } }
        throw CocoaError(.featureUnsupported)
    }

    private func completed() async -> RequestRecord? {
        guard let proxy else { return nil }
        for await event in proxy.events { if case .completed(let record) = event { return record } }
        return nil
    }

    private func post(_ path: String, _ body: String, headers: String = "") -> String {
        "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\n\(headers)Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    func testURLJoining() {
        let table: [(String, APIProvider, String, String)] = [
            ("https://api.anthropic.com", .anthropic, "/v1/messages?beta=true", "https://api.anthropic.com/v1/messages?beta=true"),
            ("http://localhost:20128/v1", .anthropic, "/v1/messages", "http://localhost:20128/v1/messages"),
            ("http://localhost:20128/v1/", .anthropic, "/v1/messages/count_tokens", "http://localhost:20128/v1/messages/count_tokens"),
            ("https://api.openai.com/v1", .openai, "/v1/responses", "https://api.openai.com/v1/responses"),
            ("https://api.openai.com", .openai, "/v1/chat/completions", "https://api.openai.com/v1/chat/completions"),
            ("https://chatgpt.com/backend-api/codex", .openai, "/v1/responses", "https://chatgpt.com/backend-api/codex/responses"),
            ("https://g.example/v1beta", .gemini, "/v1beta/models/g:streamGenerateContent?alt=sse&key=a%2Fb+c%3D",
             "https://g.example/v1beta/models/g:streamGenerateContent?alt=sse&key=a%2Fb+c%3D"),
            ("https://h.example/api%20x/v1", .openai, "/v1/files/a%2Fb?q=%e2%9c%93&e=", "https://h.example/api%20x/v1/files/a%2Fb?q=%e2%9c%93&e="),
        ]
        for (base, provider, target, expected) in table {
            XCTAssertEqual(Routing.url(base: base, provider: provider, target: target)?.absoluteString, expected)
        }
        XCTAssertNil(Routing.url(base: "file:///etc", provider: .openai, target: "/v1/x"))
        for own in ["http://127.0.0.1:4848", "http://localhost:4848/v1", "http://[::1]:4848", "http://127.1:4848"] {
            XCTAssertTrue(Routing.isSelf(URL(string: own)!, port: 4848), own)
        }
        XCTAssertFalse(Routing.isSelf(URL(string: "http://localhost:20128")!, port: 4848))
    }

    func testCallerAndProvider() {
        func request(_ target: String, _ headers: [(name: String, value: String)] = []) -> HTTPRequest {
            HTTPRequest(method: "GET", target: target, isHTTP11: true, headers: headers)
        }
        let prefixed = Routing.caller(for: request("/_td/codex/v1/responses", [("X-Token-Diet-CLI", "aider")]))
        XCTAssertEqual(prefixed.cli, .codex)
        XCTAssertEqual(prefixed.target, "/v1/responses")
        XCTAssertEqual(Routing.caller(for: request("/v1/x", [("X-Token-Diet-CLI", "aider"), ("User-Agent", "claude-cli/1")])).cli, .aider)
        XCTAssertEqual(Routing.caller(for: request("/v1/x", [("User-Agent", "claude-cli/1")])).cli, .claude)
        XCTAssertEqual(Routing.provider(path: "/v1/models", request: request("/"), cli: .unknown), .openai)
        XCTAssertEqual(Routing.provider(path: "/v1/models", request: request("/", [("anthropic-version", "1")]), cli: .unknown), .anthropic)
    }

    func testSSEArrivesIncrementallyAndAnthropicUsage() async throws {
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let released = OSAllocatedUnfairLock(initialState: false)
        let upstream = try await Upstream { _, socket in
            socket.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n")
            socket.send("event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":10,\"cache_read_input_tokens\":200,\"cache_creation_input_tokens\":5,\"output_tokens\":1}}}\n\n")
            await withCheckedContinuation { continuation in
                if released.withLock({ $0 }) { continuation.resume() } else { gate.withLock { $0 = continuation } }
            }
            socket.send("event: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":42}}\n\n")
            socket.connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        }
        let store = Store()
        let port = try await start(upstream.url, store: store)
        let client = Socket(port: port)
        client.send(post("/_td/claude/v1/messages", "{\"model\":\"m\",\"x\":\"FAT\"}", headers: "Authorization: Bearer k\r\nAccept-Encoding: gzip\r\n"))
        // Upstream is blocked until this returns, so passing proves the first event was not held back.
        let early = await client.read(until: "message_start")
        XCTAssertTrue(early.contains("message_start"))
        XCTAssertFalse(early.contains("message_delta"))
        released.withLock { $0 = true }
        gate.withLock { $0?.resume(); $0 = nil }
        let rest = await client.read(until: "0\r\n\r\n")
        XCTAssertTrue(rest.contains("message_delta"))

        let record = await completed()
        XCTAssertEqual(record?.dietInputTokens, 215)
        XCTAssertEqual(record?.rawInputTokens, 245)
        XCTAssertEqual(record?.savedTokens, 30)
        XCTAssertEqual(record?.outputTokens, 42)
        XCTAssertEqual(record?.cachedTokens, 200)
        XCTAssertEqual(record?.cli, .claude)
        XCTAssertEqual(store.records.withLock { $0.count }, 1)

        let seen = try XCTUnwrap(upstream.requests.first)
        XCTAssertEqual(seen.line, "POST /v1/messages HTTP/1.1")
        XCTAssertEqual(String(decoding: seen.body, as: UTF8.self), "{\"model\":\"m\",\"x\":\"\"}")
        XCTAssertTrue(seen.head.contains("Authorization: Bearer k"))
        XCTAssertTrue(seen.head.lowercased().contains("accept-encoding: identity"))
    }

    func testOpenAIAndGeminiUsage() async throws {
        let upstream = try await Upstream { request, socket in
            if request.line.contains("chat") && request.line.contains("plain") {
                socket.answer("data: {\"choices\":[{\"delta\":{\"content\":\"abcdefgh\"}}]}\n\ndata: [DONE]\n\n", type: "text/event-stream")
            } else if request.line.contains("chat") {
                socket.answer("{\"model\":\"o\",\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":7,\"prompt_tokens_details\":{\"cached_tokens\":60}}}")
            } else if request.line.contains("responses") {
                socket.answer("event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":300,\"output_tokens\":9,\"input_tokens_details\":{\"cached_tokens\":250}}}}\n\n", type: "text/event-stream")
            } else {
                socket.answer("[{\"usageMetadata\":{\"promptTokenCount\":500,\"cachedContentTokenCount\":100,\"candidatesTokenCount\":3,\"thoughtsTokenCount\":4}}]")
            }
        }
        let port = try await start(upstream.url)
        let client = Socket(port: port)
        // (path, diet, cached, output)
        let cases: [(String, Int, Int, Int)] = [
            ("/v1/chat/completions", 100, 60, 7),
            ("/v1/chat/completions?plain", 70, 0, 2),
            ("/v1/responses", 300, 250, 9),
            ("/v1beta/models/gemini-x:generateContent", 500, 100, 7),
        ]
        for (path, diet, cached, output) in cases {
            client.send(post(path, "{}"))
            let response = await client.response()
            XCTAssertEqual(response.status, 200, path)
            let record = await completed()
            XCTAssertEqual(record?.dietInputTokens, diet, path)
            XCTAssertEqual(record?.cachedTokens, cached, path)
            XCTAssertEqual(record?.outputTokens, output, path)
        }
    }

    func testChunkedSplitExpectAndPipelinedRequests() async throws {
        let upstream = try await Upstream { _, socket in socket.answer("{}") }
        let port = try await start(upstream.url)
        let client = Socket(port: port)
        client.send("POST /v1/embeddings HTTP/1.1\r\nHo")
        try await Task.sleep(for: .milliseconds(30))
        client.send("st: localhost:1\r\nTransfer-Encoding: chunked\r\nExpect: 100-continue\r\n\r\n")
        let interim = await client.response()
        XCTAssertEqual(interim.status, 100)
        for part in ["5;x=1\r", "\nhel", "lo\r\n6\r\n world\r\n0\r\nX-T: 1\r\n\r",
                     "\nGET /_td/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"] {
            client.send(part)
            try await Task.sleep(for: .milliseconds(20))
        }
        let first = await client.response()
        XCTAssertEqual(first.status, 200)
        let health = await client.response()
        XCTAssertEqual(health.body, "{\"ok\":true}")
        XCTAssertEqual(upstream.requests.map { String(decoding: $0.body, as: UTF8.self) }, ["hello world"])
    }

    func testBypassAndEncodedBodiesPassUntouched() async throws {
        let upstream = try await Upstream { _, socket in socket.answer("{}") }
        var port = try await start(upstream.url, bypass: true)
        var client = Socket(port: port)
        client.send(post("/v1/responses", "{\"a\":\"FAT\"}"))
        _ = await client.response()
        let record = await completed()
        XCTAssertEqual(record?.savedTokens, 0)
        await proxy?.stop()

        port = try await start(upstream.url)
        client = Socket(port: port)
        client.send(post("/v1/responses", "FAT-zstd", headers: "Content-Encoding: zstd\r\n"))
        _ = await client.response()
        client.send(post("/v1/messages/count_tokens", "{\"a\":\"FAT\"}"))
        _ = await client.response()
        XCTAssertEqual(upstream.requests.map { String(decoding: $0.body, as: UTF8.self) },
                       ["{\"a\":\"FAT\"}", "FAT-zstd", "{\"a\":\"FAT\"}"])
    }

    func testRejections() async throws {
        let upstream = try await Upstream { _, socket in socket.answer("{}") }
        let port = try await start(upstream.url)
        let cases: [(String, Int)] = [
            ("GET /v1/models HTTP/1.1\r\nHost: evil.example\r\n\r\n", 403),
            ("GET /v1/models HTTP/1.1\r\n\r\n", 403),
            ("GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: http://localhost\r\n\r\n", 403),
            ("GET /v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n", 426),
            ("POST /v1/x HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 268435457\r\n\r\n", 413),
            ("POST /v1/x HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\nffffffffffffffffff\r\n", 413),
            ("POST /v1/x HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: -1\r\n\r\n", 400),
            ("POST /v1/x HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n", 400),
            ("garbage\r\n\r\n", 400),
        ]
        for (raw, status) in cases {
            let client = Socket(port: port)
            client.send(raw)
            let response = await client.response()
            XCTAssertEqual(response.status, status, raw)
        }
        XCTAssertTrue(upstream.requests.isEmpty)
    }

    func testErrorsAndRedirectsPassThroughAndTelemetryFailureIsHarmless() async throws {
        let upstream = try await Upstream { request, socket in
            if request.line.contains("messages") {
                socket.answer("{\"error\":\"slow down\"}\n", status: "429 Too Many Requests", headers: "Retry-After: 7\r\n")
            } else {
                socket.answer("moved", status: "307 Temporary Redirect", headers: "Location: http://127.0.0.1:1/elsewhere\r\n")
            }
        }
        let port = try await start(upstream.url, store: Store(fails: true))
        let client = Socket(port: port)
        client.send(post("/v1/messages", "{}"))
        let limited = await client.response()
        XCTAssertEqual(limited.status, 429)
        XCTAssertEqual(limited.body, "{\"error\":\"slow down\"}\n")
        XCTAssertTrue(limited.head.contains("Retry-After: 7"))
        let record = await completed()
        XCTAssertEqual(record?.savedTokens, 0)
        XCTAssertEqual(record?.statusCode, 429)
        client.send(post("/v1/files", "{}"))
        let redirect = await client.response()
        XCTAssertEqual(redirect.status, 307)
        XCTAssertEqual(redirect.body, "moved")
    }

    func testDisconnectCancelsUpstream() async throws {
        let cancelled = expectation(description: "upstream socket closed")
        let upstream = try await Upstream { _, socket in
            socket.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: 1\n\n")
            while await socket.receive() {}
            cancelled.fulfill()
        }
        let port = try await start(upstream.url)
        let client = Socket(port: port)
        client.send(post("/v1/responses", "{}"))
        _ = await client.read(until: "data: 1")
        client.close()
        await fulfillment(of: [cancelled], timeout: 5)
    }

    func testTwentyConcurrentRequests() async throws {
        let arrived = OSAllocatedUnfairLock(initialState: 0)
        let upstream = try await Upstream { request, socket in
            arrived.withLock { $0 += 1 }
            // Nothing is answered until all 20 are in flight at once.
            for _ in 0..<500 where arrived.withLock({ $0 }) < 20 { try? await Task.sleep(for: .milliseconds(10)) }
            guard arrived.withLock({ $0 }) == 20 else { return socket.close() }
            socket.answer(String(decoding: request.body, as: UTF8.self))
        }
        let port = try await start(upstream.url)
        let requests = (0..<20).map { post("/v1/responses", "{\"n\":\($0)}") }
        let bodies = await withTaskGroup(of: (Int, String).self) { group in
            for (n, raw) in requests.enumerated() {
                group.addTask {
                    let client = Socket(port: port)
                    client.send(raw)
                    return (n, await client.response().body)
                }
            }
            return await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        XCTAssertEqual(bodies, Dictionary(uniqueKeysWithValues: (0..<20).map { ($0, "{\"n\":\($0)}") }))
    }

    func testSelfUpstreamPortInUseAndRestart() async throws {
        let upstream = try await Upstream { _, socket in socket.answer("{}") }
        let port = try await start(upstream.url)
        let held = Socket(port: port)
        held.send("GET /_td/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        _ = await held.response()
        // A server-closed connection leaves TIME_WAIT on the port, which must not block a restart.
        let closed = Socket(port: port)
        closed.send("GET /_td/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
        _ = await closed.response()
        while await closed.receive() {}
        closed.close()

        let looped = ProxyServer(port: port, compressor: FakeCompressor(), pricing: FakePricing(), telemetry: Store(),
                                 settings: { CompressionSettings() },
                                 upstreams: { UpstreamConfig(global: ["openai": "http://127.0.0.1:\(port)/v1"]) })
        do {
            try await looped.start()
            XCTFail("second listener on a busy port must throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("\(port)"), error.localizedDescription)
        }

        // stop() closes the open keep-alive connection; the same port can then be bound again.
        await proxy?.stop()
        let open = await held.receive()
        XCTAssertFalse(open)
        try await looped.start()
        let client = Socket(port: port)
        client.send(post("/v1/responses", "{}"))
        let response = await client.response()
        XCTAssertEqual(response.status, 502)
        XCTAssertTrue(response.body.contains("points back"))
        await looped.stop()
    }
}
