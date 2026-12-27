import Foundation

/// Sends one message over one SMTP connection.
public struct SMTPClient {
    private let transport: Transport
    private let security: ConnectionSecurity

    public init(transport: Transport, security: ConnectionSecurity) {
        self.transport = transport
        self.security = security
    }

    private final class Reader {
        let transport: Transport
        var buffer = Data()
        init(_ t: Transport) { transport = t }

        /// A reply is one or more "250-text" lines ending with "250 text".
        func reply() async throws -> (code: Int, lines: [String]) {
            var lines: [String] = []
            while true {
                while let nl = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    buffer = Data(buffer[buffer.index(after: nl)...])
                    guard line.count >= 3, let code = Int(line.prefix(3)) else { throw MailError.protocolError(line) }
                    lines.append(String(line.dropFirst(4)))
                    if !line.dropFirst(3).hasPrefix("-") { return (code, lines) }
                }
                buffer.append(try await transport.read(timeout: 120))
            }
        }
    }

    /// Connects securely and lists the server's features, without signing in.
    func features() async throws -> [String] {
        let r = Reader(transport)
        defer { transport.close() }
        try await open(r)
        return try await command(r, "EHLO localhost", expect: 2)
    }

    /// Connects and signs in without sending anything, to check an account's settings.
    public func verify(user: String, _ credential: Credential) async throws {
        let r = Reader(transport)
        defer { transport.close() }
        try await open(r)
        try await signIn(r, user, credential)
        _ = try? await command(r, "QUIT", expect: 2)
    }

    public func send(_ message: Data, from: String, to: [String], user: String, _ credential: Credential) async throws {
        guard !to.isEmpty else { throw MailError.missing("Add at least one recipient.") }
        for a in [from] + to where !Address(email: a).isValid { throw MailError.missing("“\(a)” isn't a valid address.") }
        let r = Reader(transport)
        defer { transport.close() }
        try await open(r)
        try await signIn(r, user, credential)
        try await command(r, "MAIL FROM:<\(from)>", expect: 2)
        // All or nothing: a refused recipient stops the send before any content goes out.
        for a in Set(to).sorted() { try await command(r, "RCPT TO:<\(a)>", expect: 2) }
        try await command(r, "DATA", expect: 3)
        try await transport.write(Self.stuffed(message))
        let done = try await r.reply()
        guard done.code / 100 == 2 else { throw MailError.server(done.lines.joined(separator: " ")) }
        _ = try? await command(r, "QUIT", expect: 2)
    }

    private func open(_ r: Reader) async throws {
        try await transport.connect()
        let hello = try await r.reply()
        guard hello.code == 220 else { throw MailError.server(hello.lines.joined(separator: " ")) }
        if security == .startTLS {
            try await command(r, "EHLO localhost", expect: 2)
            try await command(r, "STARTTLS", expect: 2)
            r.buffer = Data()   // nothing sent before the handshake can be trusted
            try await transport.startTLS()
        }
    }

    private func signIn(_ r: Reader, _ user: String, _ credential: Credential) async throws {
        let features = try await command(r, "EHLO localhost", expect: 2).map { $0.uppercased() }
        guard let auth = features.first(where: { $0.hasPrefix("AUTH") }) else {
            if security == .none { return }
            throw MailError.authentication("the server offers no sign-in method.")
        }
        do {
            switch credential {
            case .token(let token):
                try await command(r, "AUTH XOAUTH2 " + Credential.xoauth2(user: user, token: token), expect: 2)
            case .password(let password) where auth.contains("PLAIN"):
                try await command(r, "AUTH PLAIN " + Data("\0\(user)\0\(password)".utf8).base64EncodedString(), expect: 2)
            case .password(let password):
                try await command(r, "AUTH LOGIN", expect: 3)
                try await command(r, Data(user.utf8).base64EncodedString(), expect: 3)
                try await command(r, Data(password.utf8).base64EncodedString(), expect: 2)
            }
        } catch MailError.server(let text) {
            throw MailError.authentication(text)
        }
    }

    @discardableResult
    private func command(_ r: Reader, _ line: String, expect: Int) async throws -> [String] {
        try await transport.write(Data((line + "\r\n").utf8))
        let reply = try await r.reply()
        guard reply.code / 100 == expect else { throw MailError.server(reply.lines.joined(separator: " ")) }
        return reply.lines
    }

    /// Doubles leading dots and adds the final "." line.
    static func stuffed(_ message: Data) -> Data {
        var out = Data(), lineStart = true
        out.reserveCapacity(message.count + 64)
        for b in message {
            if lineStart, b == 46 { out.append(46) }
            out.append(b)
            lineStart = b == 10
        }
        if !lineStart { out.append(contentsOf: [13, 10]) }
        out.append(contentsOf: [46, 13, 10])
        return out
    }
}
