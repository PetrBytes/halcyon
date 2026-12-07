import Foundation
import Network

/// A TCP connection that sends and receives length-prefixed frames.
/// All callbacks run on one private serial queue; the async API hops back to the caller.
final class FramedConnection: @unchecked Sendable {
    /// Hard caps checked before buffering: handshake frames are tiny, session frames
    /// (process lists, mixer state) stay well under a megabyte.
    static let handshakeLimit = 8 * 1024
    static let sessionLimit = 1024 * 1024

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "Halcyon.link.connection")
    private var decoder = FrameDecoder(maxFrame: FramedConnection.handshakeLimit)
    private var pending: [Data] = []
    private var waiter: CheckedContinuation<Data, Error>?
    private var waiterToken: UInt64 = 0
    private var failure: Error?
    private var receiving = false

    init(endpoint: NWEndpoint) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 6
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = false
        connection = NWConnection(to: endpoint, using: parameters)
    }

    /// The address actually reached (for "last seen at" and reconnecting without Bonjour).
    var remoteHostPort: (String, UInt16)? {
        guard case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint else { return nil }
        var text = "\(host)"
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }   // drop IPv6 scope
        return (text, port.rawValue)
    }

    func open(timeout: TimeInterval = 8) async throws {
        final class Once: @unchecked Sendable { var done = false }
        let once = Once()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // Every path below runs on `queue`, so `once` needs no lock.
            let finish: @Sendable (Result<Void, Error>) -> Void = { result in
                guard !once.done else { return }
                once.done = true
                continuation.resume(with: result)
            }
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    finish(.success(()))
                    self?.receiveLoop()
                case let .failed(error):
                    finish(.failure(error))
                    self?.fail(error)
                case let .waiting(error):
                    finish(.failure(error))
                    self?.fail(error)
                    self?.connection.cancel()
                case .cancelled:
                    finish(.failure(LinkError.closed))
                    self?.fail(LinkError.closed)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard !once.done else { return }
                finish(.failure(LinkError.timeout))
                self?.connection.cancel()
            }
        }
    }

    /// After the handshake, allow bigger frames.
    func enterSession() {
        queue.sync { decoder.maxFrame = Self.sessionLimit }
    }

    func send(_ payload: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: FrameDecoder.encode(payload), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// Next frame, or throws when the connection fails or `timeout` passes.
    func receive(timeout: TimeInterval? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            queue.async { [self] in
                if !pending.isEmpty {
                    continuation.resume(returning: pending.removeFirst())
                } else if let failure {
                    continuation.resume(throwing: failure)
                } else if waiter != nil {
                    continuation.resume(throwing: LinkError.protocolError("Two readers on one connection"))
                } else {
                    waiter = continuation
                    waiterToken &+= 1
                    let token = waiterToken
                    if let timeout {
                        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                            guard let self, self.waiterToken == token, let waiter = self.waiter else { return }
                            self.waiter = nil
                            waiter.resume(throwing: LinkError.timeout)
                        }
                    }
                }
            }
        }
    }

    func close() {
        connection.cancel()
    }

    // MARK: Queue-only

    private func receiveLoop() {
        guard !receiving else { return }
        receiving = true
        readMore()
    }

    private func readMore() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for frame in try self.decoder.append(data) { self.deliver(frame) }
                } catch {
                    self.fail(error)
                    self.connection.cancel()
                    return
                }
            }
            if let error {
                self.fail(error)
            } else if isComplete {
                self.fail(LinkError.closed)
            } else {
                self.readMore()
            }
        }
    }

    private func deliver(_ frame: Data) {
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: frame)
        } else {
            pending.append(frame)
            // A peer that floods us without us reading is misbehaving.
            if pending.count > 256 { fail(LinkError.protocolError("Too many queued messages")); connection.cancel() }
        }
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        if let waiter {
            self.waiter = nil
            waiter.resume(throwing: error)
        }
    }
}
