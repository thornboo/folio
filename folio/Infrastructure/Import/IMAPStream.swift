import Foundation
import Network
import Security

protocol IMAPStream: Sendable {
    func connect() async throws
    func write(_ data: Data) async throws
    func receive() async throws -> Data
    func close()
}

/// One sequential IMAP session. The serial connection queue owns all mutable
/// state, including the race between network callbacks, cancellation and timeout.
final class IMAPTLSStream: IMAPStream, @unchecked Sendable {
    private enum Phase { case fresh, opening, ready, closed }
    private typealias Outcome = Result<Data, any Error>

    private let queue = DispatchQueue(label: "folio.imap.tls")
    private let connection: NWConnection
    private var phase = Phase.fresh
    private var pending: CheckedContinuation<Outcome, Never>?
    private var timeout: DispatchWorkItem?

    init(host: String, port: UInt16) throws {
        guard !host.isEmpty, !host.utf8.contains(0), port != 0,
            let endpointPort = NWEndpoint.Port(rawValue: port)
        else { throw MailboxError.connection }

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
        connection = NWConnection(host: .init(host), port: endpointPort, using: NWParameters(tls: tls))
    }

    deinit { connection.cancel() }

    func connect() async throws {
        _ = try await perform(connecting: true) { [self] in
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, self.phase == .opening else { return }
                switch state {
                case .ready: self.finish(.success(Data()))
                case .failed, .cancelled: self.finish(.failure(MailboxError.connection))
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    func write(_ data: Data) async throws {
        _ = try await perform { [self] in
            connection.send(
                content: data,
                completion: .contentProcessed { [weak self] error in
                    self?.finish(error == nil ? .success(Data()) : .failure(MailboxError.connection))
                })
        }
    }

    func receive() async throws -> Data {
        try await perform { [self] in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
                [weak self] data, _, end, error in
                guard let data, !data.isEmpty else {
                    self?.finish(.failure(MailboxError.connection))
                    return
                }
                // A final chunk may arrive alongside EOF. Deliver it exactly once.
                self?.finish(.success(data), eof: end || error != nil)
            }
        }
    }

    func close() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    private func perform(connecting: Bool = false, _ start: @escaping @Sendable () -> Void) async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result: Outcome = await withCheckedContinuation { continuation in
                queue.async { [self] in
                    guard pending == nil, phase == (connecting ? .fresh : .ready) else {
                        continuation.resume(returning: .failure(MailboxError.connection))
                        return
                    }
                    if connecting { phase = .opening }
                    pending = continuation
                    let timer = DispatchWorkItem { [weak self] in self?.finish(.failure(MailboxError.timeout)) }
                    timeout = timer
                    queue.asyncAfter(deadline: .now() + 30, execute: timer)
                    start()
                }
            }
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            self.close()
        }
    }

    private func finish(_ result: Outcome, eof: Bool = false) {
        guard phase != .closed else { return }
        timeout?.cancel()
        timeout = nil
        if case .success = result, !eof {
            phase = .ready
        } else {
            phase = .closed
            connection.forceCancel()
        }
        pending?.resume(returning: result)
        pending = nil
    }
}
