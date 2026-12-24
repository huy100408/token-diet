// Local stand-in for the model APIs, used only to render the launch kit. Prints its port, then serves forever.
// Reported input tokens are the request's bytes / 4, the same estimate the app uses, so no number is invented.
import Foundation
import Network

func reply(to path: String, bodyBytes: Int) -> [String: Any] {
    let input = (bodyBytes + 3) / 4
    let text = "Fixed: the discount is now applied before tax, and the tests pass."
    if path.hasSuffix("/messages") {
        return ["type": "message", "role": "assistant", "model": "claude-sonnet-5-6",
                "content": [["type": "text", "text": text]], "usage": ["input_tokens": input, "output_tokens": 18]]
    }
    if path.contains(":generateContent") {
        return ["candidates": [["content": ["role": "model", "parts": [["text": text]]]]],
                "usageMetadata": ["promptTokenCount": input, "candidatesTokenCount": 18]]
    }
    return ["object": "response", "model": "gpt-6.1-sol",
            "output": [["type": "message", "content": [["type": "output_text", "text": text]]]],
            "usage": ["input_tokens": input, "output_tokens": 18]]
}

func serve(_ connection: NWConnection, _ buffer: Data) {
    if let split = buffer.range(of: Data("\r\n\r\n".utf8)) {
        let head = String(decoding: buffer[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let length = head.first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        if buffer.count - split.upperBound >= length {
            let path = head.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let body = (try? JSONSerialization.data(withJSONObject: reply(to: path, bodyBytes: length))) ?? Data()
            var out = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
            out.append(body)
            connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
    }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
        guard let data, error == nil, buffer.count < 1 << 24 else { return connection.cancel() }
        if done && data.isEmpty { return connection.cancel() }
        serve(connection, buffer + data)
    }
}

let parameters = NWParameters.tcp
parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
let listener = try NWListener(using: parameters)
listener.newConnectionHandler = { connection in
    connection.start(queue: .main)
    serve(connection, Data())
}
listener.stateUpdateHandler = { state in
    if case .ready = state, let port = listener.port {
        print(port.rawValue)
        fflush(stdout)
    }
    if case .failed = state { exit(1) }
}
listener.start(queue: .main)
dispatchMain()
