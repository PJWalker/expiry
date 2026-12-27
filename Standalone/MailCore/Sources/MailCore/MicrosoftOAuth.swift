import CryptoKit
import Foundation

/// What an account signs in with.
public enum Credential: Sendable, Equatable {
    case password(String)
    /// A short-lived OAuth access token.
    case token(String)

    /// The SASL XOAUTH2 message that carries a token to an IMAP or SMTP server.
    static func xoauth2(user: String, token: String) -> String {
        Data("user=\(user)\u{1}auth=Bearer \(token)\u{1}\u{1}".utf8).base64EncodedString()
    }
}

/// Microsoft's sign-in for Outlook.com and Microsoft 365 (OAuth authorization code flow with PKCE).
/// The user types their password on Microsoft's own page. The app only ever sees tokens.
public struct MicrosoftOAuth: Sendable {
    public typealias HTTP = @Sendable (URLRequest) async throws -> (Data, Int)

    /// One access token works for one of these.
    public enum Resource: Sendable, Hashable {
        /// IMAP and SMTP
        case mail
        /// Microsoft Graph, which can send when SMTP is turned off for the mailbox
        case graph

        var scopes: [String] {
            switch self {
            case .mail: ["https://outlook.office.com/IMAP.AccessAsUser.All", "https://outlook.office.com/SMTP.Send"]
            case .graph: ["https://graph.microsoft.com/Mail.Send"]
            }
        }
    }

    public struct Tokens: Sendable {
        public var access: String
        public var refresh: String?
        public var expires: Date
        var id: String?
    }

    public struct Identity: Equatable, Sendable {
        /// What the mail servers call the user. On work accounts it can differ from the address.
        public var username: String
        public var email: String
        public var name: String
        /// Outlook.com, Hotmail and the like, rather than a work or school account.
        public var isPersonal: Bool
    }

    /// One trip to the sign-in page.
    public struct Attempt: Sendable {
        public let url: URL
        let state: String
        let verifier: String
    }

    static let authority = "https://login.microsoftonline.com/common/oauth2/v2.0"
    private static let personalTenant = "9188040d-6c67-4c5b-b112-36a304b66dad"

    let clientID: String
    let redirectURI: String
    let http: HTTP

    public init(clientID: String, redirectURI: String, http: @escaping HTTP = MicrosoftOAuth.urlSession) {
        self.clientID = clientID; self.redirectURI = redirectURI; self.http = http
    }

    public static let urlSession: HTTP = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: Signing in

    public func attempt(email: String = "") -> Attempt {
        let verifier = Self.random(), state = Self.random()
        // Consent can cover both resources at once. Tokens are then fetched for each.
        let scopes = ["openid", "profile", "email", "offline_access"] + Resource.mail.scopes + Resource.graph.scopes
        var items = [
            "client_id": clientID, "response_type": "code", "redirect_uri": redirectURI, "response_mode": "query",
            "scope": scopes.joined(separator: " "), "state": state,
            "code_challenge": Self.challenge(verifier), "code_challenge_method": "S256",
        ]
        // Without a hint, let the user choose: the browser may be signed in to another account.
        if email.isEmpty { items["prompt"] = "select_account" } else { items["login_hint"] = email }
        return Attempt(url: URL(string: Self.authority + "/authorize?" + Self.form(items))!, state: state, verifier: verifier)
    }

    /// Trades the address the sign-in page returned to for tokens.
    public func finish(_ attempt: Attempt, callback: URL) async throws -> (Tokens, Identity) {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == attempt.state else { throw MailError.authentication("the answer didn't come from this sign-in.") }
        if let error = value("error") {
            throw MailError.authentication(Self.firstLine(value("error_description")?.replacingOccurrences(of: "+", with: " ") ?? error))
        }
        guard let code = value("code") else { throw MailError.authentication("Microsoft returned no sign-in code.") }
        let tokens = try await request([
            "grant_type": "authorization_code", "code": code, "redirect_uri": redirectURI, "code_verifier": attempt.verifier,
            "scope": (["openid", "profile", "email", "offline_access"] + Resource.mail.scopes).joined(separator: " "),
        ])
        guard tokens.refresh != nil, let id = tokens.id, let who = Self.identity(idToken: id) else {
            throw MailError.authentication("Microsoft's answer was incomplete.")
        }
        return (tokens, who)
    }

    func refresh(_ token: String, for resource: Resource) async throws -> Tokens {
        try await request(["grant_type": "refresh_token", "refresh_token": token,
                           "scope": (["offline_access"] + resource.scopes).joined(separator: " ")])
    }

    private func request(_ fields: [String: String]) async throws -> Tokens {
        var r = URLRequest(url: URL(string: Self.authority + "/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(Self.form(fields.merging(["client_id": clientID]) { a, _ in a }).utf8)
        let (data, status) = try await http(r)
        struct Answer: Decodable {
            var access_token: String?, refresh_token: String?, id_token: String?, expires_in: Double?
            var error: String?, error_description: String?
        }
        let a = try? JSONDecoder().decode(Answer.self, from: data)
        if let access = a?.access_token {
            return Tokens(access: access, refresh: a?.refresh_token, expires: Date().addingTimeInterval(a?.expires_in ?? 3600), id: a?.id_token)
        }
        let text = Self.firstLine(a?.error_description ?? a?.error ?? "HTTP \(status)")
        // Only these mean that the user has to act. Anything else, such as an outage, may pass.
        if ["invalid_grant", "interaction_required", "consent_required", "invalid_client", "unauthorized_client"].contains(a?.error) {
            throw MailError.authentication("sign in to Microsoft again in Settings > Accounts. (\(text))")
        }
        throw MailError.server(text)
    }

    // MARK: Helpers

    /// The token comes straight from Microsoft over TLS, so its signature needn't be checked.
    static func identity(idToken: String) -> Identity? {
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        struct Claims: Decodable { var preferred_username: String?, email: String?, name: String?, tid: String? }
        guard let data = Data(base64Encoded: b64), let c = try? JSONDecoder().decode(Claims.self, from: data),
              let user = c.preferred_username ?? c.email else { return nil }
        let email = [c.email, user].compactMap { $0 }.first { Address(email: $0).isValid } ?? user
        return Identity(username: user, email: email, name: c.name ?? "", isPersonal: c.tid == personalTenant)
    }

    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    private static func random() -> String { base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }

    private static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
    }

    /// Microsoft adds trace ids and timestamps on further lines.
    private static func firstLine(_ s: String) -> String { s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s }
}

/// Keeps one account's access tokens fresh.
public actor MicrosoftTokens {
    private let oauth: MicrosoftOAuth
    private let load: @Sendable () throws -> String
    private let save: @Sendable (String) throws -> Void
    private var cache: [MicrosoftOAuth.Resource: MicrosoftOAuth.Tokens] = [:]
    private let lock = AsyncLock()

    /// `load` and `save` keep the refresh token, which stands in for a password.
    public init(oauth: MicrosoftOAuth, load: @escaping @Sendable () throws -> String, save: @escaping @Sendable (String) throws -> Void) {
        self.oauth = oauth; self.load = load; self.save = save
    }

    /// - replacing: a token the server refused, so that it isn't handed out again.
    public func access(_ resource: MicrosoftOAuth.Resource, replacing refused: String? = nil) async throws -> String {
        // One at a time: connections often ask together, and Microsoft may replace the refresh token.
        await lock.acquire()
        do {
            let token = try await current(resource, refused)
            await lock.release()
            return token
        } catch {
            await lock.release()
            throw error
        }
    }

    private func current(_ resource: MicrosoftOAuth.Resource, _ refused: String?) async throws -> String {
        if let t = cache[resource], t.access != refused, t.expires.timeIntervalSinceNow > 120 { return t.access }
        let old = try load()
        let new = try await oauth.refresh(old, for: resource)
        if let r = new.refresh, r != old { try save(r) }
        cache[resource] = new
        return new.access
    }
}

/// Sends mail over HTTPS, for mailboxes where SMTP is turned off: new Outlook.com ones and many companies'.
struct GraphSender {
    /// Graph takes requests up to 4 MB, and base64 adds a third.
    static let limit = 3_000_000
    let http: MicrosoftOAuth.HTTP

    /// `message` must have its Bcc header, because there is no separate list of recipients.
    func send(_ message: Data, token: String) async throws {
        guard message.count <= Self.limit else {
            throw MailError.missing("This message is too large. SMTP is turned off for this mailbox, and without it Microsoft accepts up to 3 MB, attachments included.")
        }
        var r = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/sendMail")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 120
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        r.httpBody = message.base64EncodedData()
        let (data, status) = try await http(r)
        guard status / 100 != 2 else { return }
        struct Failure: Decodable { struct Detail: Decodable { var message: String? }; var error: Detail? }
        let text = (try? JSONDecoder().decode(Failure.self, from: data))?.error?.message ?? "HTTP \(status)"
        throw status == 401 ? MailError.authentication(text) : MailError.server(text)
    }
}
