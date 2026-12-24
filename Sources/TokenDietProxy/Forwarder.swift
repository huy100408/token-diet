import Foundation
import TokenDietCore

/// Relays redirects to the client instead of following them with its credentials.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct Forwarder: Sendable {
    let compressor: any PromptCompressing
    let pricing: any PricingProviding
    let telemetry: any TelemetryStoring
    let settings: @Sendable () -> CompressionSettings
    let upstreams: @Sendable () -> UpstreamConfig
    let emit: @Sendable (ProxyEvent) -> Void
    let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 900
        configuration.httpMaximumConnectionsPerHost = 256
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    func serve(_ io: ClientIO, port: UInt16) async {
        while !Task.isCancelled, await serveOne(io, port: port) {}
        await io.close()
    }

    /// True to keep the connection for another request.
    private func serveOne(_ io: ClientIO, port: UInt16) async -> Bool {
        var request: HTTPRequest
        do {
            guard let head = try await HTTPReader.head(io) else { return false }
            request = head
            // DNS rebinding and browser abuse: this proxy forwards credentials.
            let hosts = request.values("host")
            guard hosts.count <= 1 else { throw HTTPFailure.bad("Multiple Host headers") }
            let parts = (hosts.first ?? "").lowercased().split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2, ["127.0.0.1", "localhost"].contains(parts.first.map(String.init) ?? ""),
                  request.header("origin") == nil else {
                throw HTTPFailure(status: 403, message: "Only local, non-browser clients are allowed")
            }
            if request.tokens("upgrade").contains("websocket") {
                throw HTTPFailure(status: 426, message: "WebSocket is not supported; use HTTP")
            }
            request.body = try await HTTPReader.body(io, for: request)
        } catch let failure as HTTPFailure {
            try? await reply(io, status: failure.status, message: failure.message, keepAlive: false)
            return false
        } catch {
            return false
        }

        let work = Task { [request] in await forward(request, to: io, port: port) }
        await io.watch { work.cancel() }
        let keep = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        await io.watch(nil)
        return keep
    }

    private func reply(_ io: ClientIO, status: Int, message: String, keepAlive: Bool, head: Bool = false) async throws {
        let payload: [String: Any] = status == 200 ? ["ok": true]
            : ["error": ["type": "token_diet_error", "message": message]]
        let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        var data = Data(("HTTP/1.1 \(status) \(Self.reason(status))\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nConnection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n").utf8)
        if !head { data.append(body) }
        try await io.send(data)
    }

    private static func reason(_ status: Int) -> String {
        if status == 200 { return "OK" }
        return HTTPURLResponse.localizedString(forStatusCode: status).capitalized
    }

    private struct Exchange {
        var cli: CLIKind
        var provider: APIProvider
        var model: String
        var report: CompressionReport
    }

    private func forward(_ request: HTTPRequest, to io: ClientIO, port: UInt16) async -> Bool {
        let keepAlive = request.keepAlive
        let isHead = request.method == "HEAD"
        let (cli, target) = Routing.caller(for: request)
        let path = Routing.path(of: target)

        func fail(_ status: Int, _ message: String) async -> Bool {
            do { try await reply(io, status: status, message: message, keepAlive: keepAlive, head: isHead) }
            catch { return false }
            return keepAlive
        }

        if request.method == "GET", Routing.path(of: request.target) == TokenDiet.healthPath {
            return await fail(200, "")
        }

        let provider = Routing.provider(path: path, request: request, cli: cli)
        let base = upstreams().upstream(for: provider, cli: cli)
        guard let url = Routing.url(base: base, provider: provider, target: target) else {
            return await fail(502, "The configured \(provider.rawValue) upstream URL or request path is invalid")
        }
        guard !Routing.isSelf(url, port: port) else {
            return await fail(502, "The \(provider.rawValue) upstream points back at Token Diet; set it to the real API")
        }

        var body = request.body
        var exchange: Exchange?
        if Routing.isGeneration(method: request.method, path: path) {
            let settings = settings()
            let encoded = request.tokens("content-encoding").contains { $0 != "identity" }
            let json = encoded ? nil : (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let pathModel = path.range(of: "/models/").map { String(path[$0.upperBound...].prefix { $0 != ":" }) }
            let estimate = TokenEstimator.estimate(utf8Count: body.count)
            var report = CompressionReport(rawTokens: estimate, dietTokens: estimate)
            if json != nil, !settings.bypassMode {
                let result = compressor.compress(body: body, provider: provider, settings: settings)
                body = result.body
                report = result.report
                emit(.compressed(cli: cli, report: report))
            }
            exchange = Exchange(cli: cli, provider: provider,
                                model: json?["model"] as? String ?? pathModel ?? "", report: report)
        }

        var upstream = URLRequest(url: url)
        upstream.httpMethod = request.method
        upstream.timeoutInterval = 900
        if !body.isEmpty { upstream.httpBody = body }
        let dropped = Routing.hopByHop.union(request.tokens("connection")).union(
            ["host", "content-length", "expect", "accept-encoding", TokenDiet.cliHeader.lowercased()])
        for (name, value) in request.headers where !dropped.contains(name.lowercased()) {
            if name.lowercased() == "cookie", let previous = upstream.value(forHTTPHeaderField: name) {
                upstream.setValue(previous + "; " + value, forHTTPHeaderField: name)
            } else {
                upstream.addValue(value, forHTTPHeaderField: name)
            }
        }
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let bytes: URLSession.AsyncBytes
        let response: HTTPURLResponse
        do {
            let (stream, raw) = try await session.bytes(for: upstream)
            guard let http = raw as? HTTPURLResponse else {
                stream.task.cancel()
                return await fail(502, "Upstream did not answer with HTTP")
            }
            (bytes, response) = (stream, http)
        } catch {
            if Task.isCancelled { return false }
            let status = (error as? URLError)?.code == .timedOut ? 504 : 502
            if let exchange { record(exchange, status: status, parser: nil) }
            return await fail(status, "Upstream request failed: \(error.localizedDescription)")
        }
        defer { bytes.task.cancel() }

        let status = response.statusCode
        let hasBody = !isHead && status != 204 && status != 304
        let chunked = hasBody && request.isHTTP11
        var parser = exchange.map {
            UsageParser(provider: $0.provider, contentType: response.value(forHTTPHeaderField: "Content-Type") ?? "")
        }
        let complete: Bool
        do {
            try await io.send(responseHead(response, chunked: chunked, keepAlive: keepAlive && (chunked || !hasBody),
                                           keepLength: isHead))
            if hasBody {
                try await withTaskCancellationHandler {
                    var buffer = Data()
                    buffer.reserveCapacity(16 * 1024)
                    func flush() async throws {
                        guard !buffer.isEmpty else { return }
                        parser?.feed(buffer)
                        var frame = buffer
                        if chunked {
                            frame = Data("\(String(buffer.count, radix: 16))\r\n".utf8)
                            frame.append(buffer)
                            frame.append(contentsOf: [13, 10])
                        }
                        buffer.removeAll(keepingCapacity: true)
                        try await io.send(frame)
                    }
                    for try await byte in bytes {
                        buffer.append(byte)
                        if byte == 0x0A || buffer.count >= 16 * 1024 { try await flush() }
                    }
                    try Task.checkCancellation()
                    try await flush()
                    if chunked { try await io.send(Data("0\r\n\r\n".utf8)) }
                } onCancel: {
                    bytes.task.cancel()
                }
            }
            complete = true
        } catch {
            // Headers are out: closing without the last chunk is the only honest way to signal truncation.
            complete = false
        }
        if let exchange { record(exchange, status: status, parser: parser) }
        return complete && keepAlive && (chunked || !hasBody)
    }

    private func responseHead(_ response: HTTPURLResponse, chunked: Bool, keepAlive: Bool, keepLength: Bool) -> Data {
        let connection = response.value(forHTTPHeaderField: "Connection")?.lowercased()
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        var dropped = Routing.hopByHop.union(connection)
        if !keepLength { dropped.insert("content-length") }
        // URLSession already decoded these; anything else passes through still encoded.
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? ""
        if ["gzip", "x-gzip", "deflate", "br", "identity"].contains(encoding) {
            dropped.formUnion(["content-encoding", "content-length"])
        }
        var head = "HTTP/1.1 \(response.statusCode) \(Self.reason(response.statusCode))\r\n"
        for (key, value) in response.allHeaderFields {
            guard let name = key as? String, let value = value as? String, !dropped.contains(name.lowercased()) else {
                continue
            }
            // Foundation joins repeated Set-Cookie headers with ", "; split them again.
            let values = name.lowercased() == "set-cookie"
                ? value.replacing(#/, (?=[^;,=\s]+=)/#, with: "\n").split(separator: "\n").map(String.init)
                : [value]
            for value in values { head += "\(name): \(value)\r\n" }
        }
        if chunked { head += "Transfer-Encoding: chunked\r\n" }
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        return Data(head.utf8)
    }

    private func record(_ exchange: Exchange, status: Int, parser: UsageParser?) {
        var parser = parser
        let result = parser?.finish()
        let usage = result?.usage.flatMap { $0.totalInput > 0 ? $0 : nil }
        let succeeded = (200..<300).contains(status)
        let report = exchange.report
        let diet = usage?.totalInput ?? report.dietTokens
        let saved = succeeded ? report.savedTokens : 0
        let model = exchange.model.isEmpty ? parser?.model ?? "" : exchange.model
        let record = RequestRecord(
            cli: exchange.cli, provider: exchange.provider, model: model,
            rawInputTokens: diet + saved, dietInputTokens: diet,
            outputTokens: usage?.output ?? (succeeded ? result?.estimatedOutput ?? 0 : 0),
            cachedTokens: usage?.cacheRead ?? 0, savedTokens: saved,
            savedUSD: saved > 0 ? pricing.savedUSD(model: model, savedTokens: saved,
                                                   usage: usage ?? TokenUsage(input: diet)) : 0,
            compressionMs: report.durationMs,
            stagesApplied: succeeded ? report.stagesApplied : [],
            statusCode: status, hunks: succeeded ? report.hunks : [])
        // Telemetry must never break a response.
        try? telemetry.record(record)
        emit(.completed(record))
    }
}
