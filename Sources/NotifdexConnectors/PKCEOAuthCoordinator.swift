import Foundation
import CryptoKit
import Security
#if canImport(AuthenticationServices) && !os(watchOS)
import AuthenticationServices
#endif
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Strictly non-PII errors emitted by PKCE OAuth authorization helpers.
public enum PKCEOAuthError: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case randomGenerationFailed
    case invalidAuthorizationURL
    case cancelled
    case stateMismatch
    case missingAuthorizationCode
    case authorizationDenied(errorCode: String)
    case sessionStartFailed
    case unsupportedPlatform

    public var description: String {
        switch self {
        case .randomGenerationFailed:
            return "pkce_oauth_random_failed"
        case .invalidAuthorizationURL:
            return "pkce_oauth_invalid_url"
        case .cancelled:
            return "pkce_oauth_cancelled"
        case .stateMismatch:
            return "pkce_oauth_state_mismatch"
        case .missingAuthorizationCode:
            return "pkce_oauth_missing_code"
        case let .authorizationDenied(errorCode):
            return "pkce_oauth_denied(code=\(errorCode))"
        case .sessionStartFailed:
            return "pkce_oauth_session_start_failed"
        case .unsupportedPlatform:
            return "pkce_oauth_unsupported_platform"
        }
    }

    public var errorDescription: String? { description }
}

/// RFC 7636 Proof Key for Code Exchange (S256) verifier/challenge pair.
public struct PKCEChallenge: Equatable, Sendable {
    public let verifier: String
    public let challenge: String
    public let method: String

    public init(verifier: String, challenge: String, method: String = "S256") {
        self.verifier = verifier
        self.challenge = challenge
        self.method = method
    }

    /// Generates a cryptographically random PKCE S256 verifier and challenge pair.
    /// `byteLength` is clamped to `[32, 96]` (producing 43–128 Base64URL characters per RFC 7636).
    public static func generate(byteLength: Int = 32) throws -> PKCEChallenge {
        let clampedLength = max(32, min(byteLength, 96))
        var bytes = [UInt8](repeating: 0, count: clampedLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw PKCEOAuthError.randomGenerationFailed
        }
        let verifier = Self.base64URLEncode(Data(bytes))
        return Self.from(verifier: verifier)
    }

    /// Deterministically computes the S256 challenge for a given RFC 7636 verifier.
    public static func from(verifier: String) -> PKCEChallenge {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Self.base64URLEncode(Data(digest))
        return PKCEChallenge(verifier: verifier, challenge: challenge, method: "S256")
    }

    /// Generates a cryptographically random opaque OAuth `state` parameter.
    public static func generateState(byteLength: Int = 24) throws -> String {
        let clampedLength = max(16, min(byteLength, 64))
        var bytes = [UInt8](repeating: 0, count: clampedLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw PKCEOAuthError.randomGenerationFailed
        }
        return Self.base64URLEncode(Data(bytes))
    }

    internal static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Parameters required to construct an OAuth 2.0 Authorization Code + PKCE request URL.
public struct OAuthAuthorizationRequest: Equatable, Sendable {
    public let authorizationEndpoint: URL
    public let clientID: String
    public let redirectURI: URL
    public let scopes: [String]
    public let state: String
    public let pkce: PKCEChallenge
    public let additionalQueryItems: [URLQueryItem]

    public init(
        authorizationEndpoint: URL,
        clientID: String,
        redirectURI: URL,
        scopes: [String],
        state: String,
        pkce: PKCEChallenge,
        additionalQueryItems: [URLQueryItem] = []
    ) {
        self.authorizationEndpoint = authorizationEndpoint
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
        self.state = state
        self.pkce = pkce
        self.additionalQueryItems = additionalQueryItems
    }

    public func buildAuthorizationURL() throws -> URL {
        guard var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false) else {
            throw PKCEOAuthError.invalidAuthorizationURL
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: pkce.method)
        ])
        if !scopes.isEmpty {
            items.append(URLQueryItem(name: "scope", value: scopes.joined(separator: " ")))
        }
        items.append(contentsOf: additionalQueryItems)
        components.queryItems = items
        guard let url = components.url else {
            throw PKCEOAuthError.invalidAuthorizationURL
        }
        return url
    }
}

/// Parsed authorization code and verified state from an OAuth redirect callback URL.
public struct OAuthCallbackResult: Equatable, Sendable {
    public let code: String
    public let state: String

    public init(code: String, state: String) {
        self.code = code
        self.state = state
    }

    public static func parse(callbackURL: URL, expectedState: String) throws -> OAuthCallbackResult {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw PKCEOAuthError.invalidAuthorizationURL
        }
        let items = components.queryItems ?? []
        let map = Dictionary(items.compactMap { item -> (String, String)? in
            guard let value = item.value else { return nil }
            return (item.name, value)
        }, uniquingKeysWith: { _, latest in latest })

        if let oauthError = map["error"], !oauthError.isEmpty {
            let safeError = Self.sanitizeOAuthErrorCode(oauthError)
            throw PKCEOAuthError.authorizationDenied(errorCode: safeError)
        }

        guard let returnedState = map["state"], returnedState == expectedState else {
            throw PKCEOAuthError.stateMismatch
        }
        guard let code = map["code"], !code.isEmpty else {
            throw PKCEOAuthError.missingAuthorizationCode
        }
        return OAuthCallbackResult(code: code, state: returnedState)
    }

    private static func sanitizeOAuthErrorCode(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let filtered = raw.unicodeScalars.filter { allowed.contains($0) }
        let code = String(String.UnicodeScalarView(filtered)).prefix(64)
        return code.isEmpty ? "unknown" : String(code)
    }
}

#if canImport(AuthenticationServices) && !os(watchOS)
@MainActor
private final class PresentationContextBridge: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchorProvider: @MainActor () -> ASPresentationAnchor

    init(anchorProvider: @escaping @MainActor () -> ASPresentationAnchor) {
        self.anchorProvider = anchorProvider
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchorProvider()
    }
}
#endif

/// Reusable PKCE OAuth 2.0 session coordinator backed by `ASWebAuthenticationSession` on macOS and iOS.
public final class PKCEOAuthCoordinator: Sendable {
    public init() {}

    #if canImport(AuthenticationServices) && !os(watchOS)
    @MainActor
    public func authorize(
        request: OAuthAuthorizationRequest,
        callbackURLScheme: String,
        prefersEphemeralWebBrowserSession: Bool = false,
        presentationAnchorProvider: (@MainActor () -> ASPresentationAnchor)? = nil
    ) async throws -> OAuthCallbackResult {
        let authURL = try request.buildAuthorizationURL()
        let expectedState = request.state
        let resolvedProvider: @MainActor () -> ASPresentationAnchor = presentationAnchorProvider ?? {
            Self.defaultPresentationAnchor()
        }

        return try await withCheckedThrowingContinuation { continuation in
            let bridge = PresentationContextBridge(anchorProvider: resolvedProvider)
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: callbackURLScheme
            ) { callbackURL, error in
                // Keep bridge strongly referenced until session completes.
                withExtendedLifetime(bridge) {}
                if let error {
                    let nsError = error as NSError
                    if nsError.domain == ASWebAuthenticationSessionErrorDomain,
                       nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        continuation.resume(throwing: PKCEOAuthError.cancelled)
                    } else {
                        continuation.resume(throwing: PKCEOAuthError.sessionStartFailed)
                    }
                    return
                }
                guard let callbackURL else {
                    continuation.resume(throwing: PKCEOAuthError.missingAuthorizationCode)
                    return
                }
                do {
                    let parsed = try OAuthCallbackResult.parse(
                        callbackURL: callbackURL,
                        expectedState: expectedState
                    )
                    continuation.resume(returning: parsed)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            session.presentationContextProvider = bridge
            session.prefersEphemeralWebBrowserSession = prefersEphemeralWebBrowserSession
            if !session.start() {
                continuation.resume(throwing: PKCEOAuthError.sessionStartFailed)
            }
        }
    }

    @MainActor
    private static func defaultPresentationAnchor() -> ASPresentationAnchor {
        #if os(macOS)
        return NSApplication.shared.keyWindow
            ?? NSApplication.shared.windows.first
            ?? ASPresentationAnchor()
        #elseif os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let key = scene.windows.first(where: \.isKeyWindow) {
                return key
            }
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
        #endif
    }
    #else
    public func authorize(
        request: OAuthAuthorizationRequest,
        callbackURLScheme: String,
        prefersEphemeralWebBrowserSession: Bool = false
    ) async throws -> OAuthCallbackResult {
        throw PKCEOAuthError.unsupportedPlatform
    }
    #endif
}
