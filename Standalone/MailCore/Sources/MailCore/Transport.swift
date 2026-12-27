import Foundation

public enum ConnectionSecurity: String, Codable, CaseIterable, Sendable {
    case tls, startTLS
    /// Only accepted for localhost (used by the tests).
    case none
}

public enum MailError: LocalizedError, Equatable {
    case connectionClosed
    case insecureConnection
    case authentication(String)
    case server(String)
    case protocolError(String)
    case missing(String)
    /// The connection broke after the whole message went out, so it may have been sent.
    case unconfirmed

    public var errorDescription: String? {
        switch self {
        case .connectionClosed: "The server closed the connection."
        case .insecureConnection: "The server doesn't offer an encrypted connection."
        case .authentication(let s): "Sign-in failed: \(s)"
        case .server(let s): "The server refused: \(s)"
        case .protocolError(let s): "Unexpected server response: \(s)"
        case .missing(let s): s
        case .unconfirmed: "The connection was lost before the server confirmed it. It may have been sent: look in Sent before sending it again."
        }
    }
}

/// A byte stream to a mail server.
public protocol Transport: AnyObject, Sendable {
    func connect() async throws
    /// Returns at least one byte, or throws.
    func read(timeout: TimeInterval) async throws -> Data
    func write(_ data: Data) async throws
    func startTLS() async throws
    func close()
}

/// URLSessionStreamTask is used because, unlike NWConnection, it can upgrade an open
/// connection to TLS, which STARTTLS servers (e.g. iCloud's SMTP) need.
public final class StreamTransport: Transport, @unchecked Sendable {
    private let task: URLSessionStreamTask
    private let session: URLSession
    private let security: ConnectionSecurity

    public init(host: String, port: Int, security: ConnectionSecurity) throws {
        if security == .none, !["localhost", "127.0.0.1"].contains(host) { throw MailError.insecureConnection }
        self.security = security
        session = URLSession(configuration: .ephemeral)
        task = session.streamTask(withHostName: host, port: port)
    }

    public func connect() async throws {
        task.resume()
        if security == .tls { task.startSecureConnection() }
    }

    public func read(timeout: TimeInterval) async throws -> Data {
        let (data, atEOF) = try await task.readData(ofMinLength: 1, maxLength: 1 << 17, timeout: timeout)
        if let data, !data.isEmpty { return data }
        _ = atEOF
        throw MailError.connectionClosed
    }

    public func write(_ data: Data) async throws {
        try await task.write(data, timeout: 60)
    }

    public func startTLS() async throws { task.startSecureConnection() }

    public func close() {
        task.cancel()
        session.invalidateAndCancel()
    }
}

/// Serialises async work. Actors alone don't, because they can interleave at every `await`.
public actor AsyncLock {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func acquire() async {
        if !locked { locked = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    public func release() {
        if waiters.isEmpty { locked = false } else { waiters.removeFirst().resume() }
    }
}
