import AppKit
import AuthenticationServices
import MailCore

/// Shows Microsoft's sign-in page in the browser's own sheet, so the app never sees the password.
@MainActor
final class MicrosoftSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// From the app's registration with Microsoft. It isn't a secret. See the README.
    static var clientID: String? {
        let id = Bundle.main.object(forInfoDictionaryKey: "MicrosoftClientID") as? String ?? ""
        return UUID(uuidString: id) == nil ? nil : id
    }

    private static let scheme = "msauth." + (Bundle.main.bundleIdentifier ?? "")
    private var session: ASWebAuthenticationSession?

    static func oauth() throws -> MicrosoftOAuth {
        guard let clientID else { throw MailError.missing("This copy of Expiry isn't registered with Microsoft yet. The README explains how.") }
        return MicrosoftOAuth(clientID: clientID, redirectURI: scheme + "://auth")
    }

    /// Keeps the refresh token in the Keychain, where other accounts have their password.
    static func tokens(for account: Account) throws -> MicrosoftTokens {
        let id = account.id
        return MicrosoftTokens(oauth: try oauth(), load: { try Keychain.password(for: id) }, save: { try Keychain.set($0, for: id) })
    }

    /// Returns nil if the user closes the page.
    func signIn(email: String) async throws -> (refreshToken: String, identity: MicrosoftOAuth.Identity)? {
        let oauth = try Self.oauth()
        let attempt = oauth.attempt(email: email)
        let callback: URL
        do {
            callback = try await withCheckedThrowingContinuation { done in
                let s = ASWebAuthenticationSession(url: attempt.url, callback: .customScheme(Self.scheme)) { url, error in
                    if let url { done.resume(returning: url) } else { done.resume(throwing: error ?? MailError.connectionClosed) }
                }
                s.presentationContextProvider = self
                session = s
                s.start()   // if it can't start, it calls the handler with an error
            }
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin { return nil }
        session = nil
        let (tokens, identity) = try await oauth.finish(attempt, callback: callback)
        return (tokens.refresh ?? "", identity)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}
