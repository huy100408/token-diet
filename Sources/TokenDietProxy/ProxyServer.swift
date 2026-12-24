import Foundation
import Network
import TokenDietCore
import os

/// Loopback-only HTTP/1.1 + SSE forwarding proxy. Never logs headers or bodies.
public final class ProxyServer: ProxyServing {
    public let events: AsyncStream<ProxyEvent>

    private struct State {
        var listener: NWListener?
        var clients: [UUID: (connection: NWConnection, task: Task<Void, Never>)] = [:]
    }

    private let requestedPort: UInt16
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let continuation: AsyncStream<ProxyEvent>.Continuation
    private let queue = DispatchQueue(label: "tokendiet.proxy")
    private let forwarder: Forwarder

    public init(port: UInt16 = TokenDiet.port,
                compressor: any PromptCompressing,
                pricing: any PricingProviding,
                telemetry: any TelemetryStoring,
                settings: @escaping @Sendable () -> CompressionSettings,
                upstreams: @escaping @Sendable () -> UpstreamConfig) {
        requestedPort = port
        (events, continuation) = AsyncStream.makeStream(of: ProxyEvent.self, bufferingPolicy: .bufferingNewest(256))
        let continuation = continuation
        forwarder = Forwarder(compressor: compressor, pricing: pricing, telemetry: telemetry,
                              settings: settings, upstreams: upstreams, emit: { continuation.yield($0) })
    }

    deinit {
        state.withLockUnchecked { state in
            state.listener?.cancel()
            state.clients.values.forEach { $0.connection.cancel(); $0.task.cancel() }
        }
        forwarder.session.invalidateAndCancel()
        continuation.finish()
    }

    public func start() async throws {
        if state.withLockUnchecked({ $0.listener != nil }) { return }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = false
            parameters.requiredLocalEndpoint = .hostPort(
                host: .ipv4(.loopback),
                port: requestedPort == 0 ? .any : NWEndpoint.Port(rawValue: requestedPort) ?? .any)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                guard let self, let port = listener?.port?.rawValue else { return connection.cancel() }
                self.accept(connection, port: port)
            }
            try await ready(listener)
            state.withLockUnchecked { $0.listener = listener }
            continuation.yield(.started(port: listener.port?.rawValue ?? requestedPort))
        } catch {
            let failure = ProxyError(port: requestedPort, underlying: error)
            continuation.yield(.failed(failure.localizedDescription))
            throw failure
        }
    }

    public func stop() async {
        let listener = state.withLockUnchecked { state in
            defer { state.listener = nil }
            return state.listener
        }
        // Listener first, so nothing new can be accepted while the clients are closed.
        if let listener {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                listener.stateUpdateHandler = { if case .cancelled = $0 { done.resume() } }
                listener.cancel()
            }
        }
        let clients = state.withLockUnchecked { Array($0.clients.values) }
        clients.forEach { $0.connection.cancel(); $0.task.cancel() }
        for client in clients { await client.task.value }
        if listener != nil { continuation.yield(.stopped) }
    }

    private func ready(_ listener: NWListener) async throws {
        let resumed = OSAllocatedUnfairLock(initialState: false)
        let events = continuation
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                let error: NWError?
                switch state {
                case .ready: error = nil
                case .failed(let e), .waiting(let e): error = e
                default: return
                }
                let first = resumed.withLock { flag in defer { flag = true }; return !flag }
                if first {
                    if let error {
                        listener.cancel()
                        done.resume(throwing: error)
                    } else {
                        done.resume()
                    }
                } else if case .failed(let e) = state {
                    events.yield(.failed(e.localizedDescription))
                }
            }
            listener.start(queue: queue)
        }
    }

    private func accept(_ connection: NWConnection, port: UInt16) {
        let id = UUID()
        connection.start(queue: queue)
        state.withLockUnchecked { state in
            let task = Task { [forwarder, weak self] in
                await forwarder.serve(ClientIO(connection), port: port)
                self?.state.withLockUnchecked { $0.clients[id] = nil }
            }
            state.clients[id] = (connection, task)
        }
    }
}

struct ProxyError: LocalizedError {
    let port: UInt16
    let underlying: Error
    var errorDescription: String? {
        if case .posix(.EADDRINUSE) = underlying as? NWError {
            return "Port \(port) is already in use. Quit the other process (or other Token Diet instance) and try again."
        }
        return "Could not start the proxy on 127.0.0.1:\(port): \(underlying.localizedDescription)"
    }
}
