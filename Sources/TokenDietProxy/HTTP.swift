import Foundation
import Network

/// One client socket. At most one receive is outstanding, so bytes stay ordered.
actor ClientIO {
    private let connection: NWConnection
    private(set) var buffer = Data()
    private var ended = false
    private var receiving = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var onEnd: (@Sendable () -> Void)?

    init(_ connection: NWConnection) { self.connection = connection }

    private func pump() {
        // The cap bounds pipelined input buffered while a response is in flight.
        guard !receiving, !ended, buffer.count < 1 << 20 else { return }
        receiving = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, complete, error in
            Task { await self.received(data, ended: complete || error != nil) }
        }
    }

    private func received(_ data: Data?, ended: Bool) {
        receiving = false
        if let data { buffer.append(data) }
        if ended {
            self.ended = true
            onEnd?()
        }
        waiter?.resume()
        waiter = nil
        if onEnd != nil { pump() }
    }

    /// Waits until there is more than the `seen` bytes the caller looked at. False once the client has closed.
    func fill(beyond seen: Int) async -> Bool {
        // A receive left over from `watch` may have landed since the caller looked.
        if buffer.count > seen { return true }
        if ended { return false }
        await withCheckedContinuation { continuation in
            waiter = continuation
            pump()
        }
        return buffer.count > seen || !ended
    }

    func take(_ count: Int) -> Data {
        let head = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return head
    }

    /// Calls `handler` when the client goes away, until cleared with nil.
    // ponytail: a client that half-closes after sending counts as gone; real HTTP clients don't.
    func watch(_ handler: (@Sendable () -> Void)?) {
        onEnd = handler
        guard let handler else { return }
        if ended { handler() } else { pump() }
    }

    nonisolated func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    /// FIN first, then drain, so an early error response is not destroyed by a TCP reset.
    func close() async {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        let connection = connection
        let deadline = Task {
            try await Task.sleep(for: .seconds(2))
            connection.cancel()
        }
        onEnd = nil
        repeat { buffer = Data() } while await fill(beyond: 0)
        deadline.cancel()
        connection.cancel()
    }
}

struct HTTPRequest: Sendable {
    var method: String
    var target: String
    var isHTTP11: Bool
    var headers: [(name: String, value: String)]
    var body = Data()

    func values(_ name: String) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }
    func header(_ name: String) -> String? { values(name).first }
    /// Comma-separated header tokens, lowercased.
    func tokens(_ name: String) -> [String] {
        values(name).joined(separator: ",").lowercased()
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    var keepAlive: Bool { isHTTP11 && !tokens("connection").contains("close") }
}

struct HTTPFailure: Error {
    let status: Int
    let message: String
    static func bad(_ message: String) -> HTTPFailure { HTTPFailure(status: 400, message: message) }
}

enum HTTPReader {
    static let maxHead = 64 * 1024
    static let maxBody = 256 * 1024 * 1024
    private static let crlf = Data("\r\n".utf8)
    private static let tokenCharacters = CharacterSet(charactersIn:
        "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// Nil when the client closed between requests.
    static func head(_ io: ClientIO) async throws -> HTTPRequest? {
        let end = Data("\r\n\r\n".utf8)
        while true {
            let buffer = await io.buffer
            // Tolerate blank lines between pipelined requests.
            if buffer.starts(with: crlf) { _ = await io.take(2); continue }
            if let range = buffer.range(of: end) {
                let length = buffer.distance(from: buffer.startIndex, to: range.lowerBound)
                guard length <= maxHead else { break }
                let head = await io.take(length + 4)
                return try parse(head.prefix(length))
            }
            guard buffer.count <= maxHead else { break }
            if await !io.fill(beyond: buffer.count) {
                if await io.buffer.isEmpty { return nil }
                throw HTTPFailure.bad("Incomplete request")
            }
        }
        throw HTTPFailure(status: 431, message: "Request headers too large")
    }

    private static func parse(_ data: Data) throws -> HTTPRequest {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw HTTPFailure.bad("Unreadable request")
        }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard first.count == 3, !first[0].isEmpty, first[0].unicodeScalars.allSatisfy(tokenCharacters.contains),
              first[1].hasPrefix("/"), first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0" else {
            throw HTTPFailure.bad("Malformed request line")
        }
        let headers = try lines.map { line -> (name: String, value: String) in
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line[..<colon].unicodeScalars.allSatisfy(tokenCharacters.contains),
                  !line.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
                throw HTTPFailure.bad("Malformed header")
            }
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return HTTPRequest(method: first[0], target: first[1], isHTTP11: first[2] == "HTTP/1.1", headers: headers)
    }

    static func body(_ io: ClientIO, for request: HTTPRequest) async throws -> Data {
        let encodings = request.tokens("transfer-encoding")
        let lengths = Set(request.values("content-length"))
        var length = 0
        if !encodings.isEmpty {
            guard encodings == ["chunked"], lengths.isEmpty else { throw HTTPFailure.bad("Unsupported framing") }
        } else if let value = lengths.first {
            guard lengths.count == 1, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                throw HTTPFailure.bad("Bad Content-Length")
            }
            guard let parsed = Int(value), parsed <= maxBody else { throw tooLarge }
            length = parsed
        }
        if request.isHTTP11, request.tokens("expect").contains("100-continue") {
            try await io.send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }
        var body = Data()
        if encodings.isEmpty {
            try await read(io, count: length, into: &body)
            return body
        }
        while true {
            let line = try await line(io)
            let digits = line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
            guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit) else { throw HTTPFailure.bad("Bad chunk size") }
            guard let size = Int(digits, radix: 16), size <= maxBody - body.count else { throw tooLarge }
            if size == 0 { break }
            try await read(io, count: size, into: &body)
            guard try await self.line(io).isEmpty else { throw HTTPFailure.bad("Bad chunk terminator") }
        }
        var trailerBytes = 0
        while true {
            let trailer = try await line(io)
            if trailer.isEmpty { return body }
            trailerBytes += trailer.utf8.count
            guard trailerBytes <= maxHead else { throw HTTPFailure.bad("Trailers too large") }
        }
    }

    private static var tooLarge: HTTPFailure { HTTPFailure(status: 413, message: "Request body too large") }

    private static func read(_ io: ClientIO, count: Int, into body: inout Data) async throws {
        var remaining = count
        while remaining > 0 {
            let part = await io.take(remaining)
            if part.isEmpty {
                guard await io.fill(beyond: 0) else { throw HTTPFailure.bad("Truncated body") }
            } else {
                body.append(part)
                remaining -= part.count
            }
        }
    }

    private static func line(_ io: ClientIO) async throws -> String {
        while true {
            let buffer = await io.buffer
            if let range = buffer.range(of: crlf) {
                let length = buffer.distance(from: buffer.startIndex, to: range.lowerBound)
                let line = await io.take(length + 2).prefix(length)
                return String(decoding: line, as: UTF8.self)
            }
            guard buffer.count <= 8192, await io.fill(beyond: buffer.count) else { throw HTTPFailure.bad("Bad chunked body") }
        }
    }
}
