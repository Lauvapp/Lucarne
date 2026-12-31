import AppKit
import AuthenticationServices
import CryptoKit
import Observation
import Security

struct AppError: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
    static let signedOut = AppError("Ta connexion a expiré. Reconnecte-toi à ton compte YouTube.")
    static let quota = AppError("La limite quotidienne de l'API YouTube est atteinte. Elle se réinitialise vers 9 h (heure de Paris).")
}

/// OAuth 2 avec PKCE, sans code secret : client Google de type « iOS ».
enum OAuth {
    static func scheme(clientID: String) -> String? {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix) else { return nil }
        let id = clientID.dropLast(suffix.count)
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return "com.googleusercontent.apps.\(id)"
    }

    static func random() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    static func challenge(_ verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func code(from url: URL, state: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { items.first { $0.name == n }?.value }
        guard value("state") == state else { throw AppError("La réponse de Google ne correspond pas à la demande. Réessaie.") }
        guard let code = value("code") else { throw AppError("Google n'a pas autorisé la connexion.") }
        return code
    }

    static func form(_ fields: KeyValuePairs<String, String>) -> Data {
        let ok = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: ok)!)" }.joined(separator: "&").utf8)
    }
}

enum Keychain {
    private static let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword,
                                               kSecAttrService: "fr.lucarne.app", kSecAttrAccount: "google-refresh-token"]
    static func read() -> String? {
        var out: CFTypeRef?
        let q = base.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ token: String?) throws {
        SecItemDelete(base as CFDictionary)
        guard let token else { return }
        let status = SecItemAdd(base.merging([kSecValueData: Data(token.utf8)]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw AppError("Impossible d'enregistrer la connexion dans le trousseau (erreur \(status)).") }
    }
}

@MainActor @Observable
final class Account: NSObject, ASWebAuthenticationPresentationContextProviding {
    private(set) var isSignedIn = false
    private var refreshToken: String?
    var access: (token: String, expires: Date)?
    /// Change à chaque déconnexion, voulue ou non : une requête commencée avant ne concerne plus le compte suivant.
    @ObservationIgnored var signOuts = 0 { didSet { onSignOut() } }
    @ObservationIgnored var onSignOut: () -> Void = {}
    private var refreshing: Task<String, Error>?
    private var session: ASWebAuthenticationSession?

    private struct Tokens: Decodable { var access_token: String; var expires_in: Double; var refresh_token: String? }
    private struct Failure: Decodable { var error: String; var error_description: String? }

    static var clientID: String {
        get { UserDefaults.standard.string(forKey: "clientID") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "clientID") }
    }

    func restore() {
        refreshToken = Keychain.read()
        isSignedIn = refreshToken != nil
    }

    func signIn() async throws {
        let id = Self.clientID
        guard let scheme = OAuth.scheme(clientID: id) else {
            throw AppError("Cet identifiant n'est pas valide. Il doit finir par « .apps.googleusercontent.com ».")
        }
        let verifier = OAuth.random(), state = OAuth.random(), redirect = "\(scheme):/oauth2redirect"
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: id), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: "https://www.googleapis.com/auth/youtube"),
            .init(name: "code_challenge", value: OAuth.challenge(verifier)), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
        ]
        let url = c.url!
        let callback: URL = try await withCheckedThrowingContinuation { k in
            let s = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { @Sendable url, error in
                if let url { k.resume(returning: url) } else { k.resume(throwing: error ?? AppError("Connexion interrompue.")) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() { /* le gestionnaire ci-dessus reçoit l'erreur */ }
        }
        session = nil
        let t = try await requestTokens(["client_id": id, "code": OAuth.code(from: callback, state: state), "code_verifier": verifier,
                                         "redirect_uri": redirect, "grant_type": "authorization_code"])
        guard let refresh = t.refresh_token else { throw AppError("Google n'a pas fourni de connexion durable. Réessaie.") }
        try Keychain.write(refresh)
        refreshToken = refresh
        isSignedIn = true
    }

    func signOut() async {
        let token = refreshToken
        forget()
        guard let token else { return }
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = OAuth.form(["token": token])
        _ = try? await URLSession.shared.data(for: r)
    }

    private func forget() {
        // Une réponse encore attendue ne doit pas rendre un accès à ce compte.
        refreshing?.cancel(); refreshing = nil
        try? Keychain.write(nil)
        refreshToken = nil; access = nil; isSignedIn = false
        signOuts += 1
    }

    /// Un seul renouvellement à la fois, même si plusieurs requêtes l'attendent.
    func token(rejected: String? = nil) async throws -> String {
        if let access, access.expires > .now, access.token != rejected { return access.token }
        if let refreshing { return try await refreshing.value }
        guard let refreshToken else { throw AppError.signedOut }
        let task = Task { [self] in
            defer { refreshing = nil }
            return try await requestTokens(["client_id": Self.clientID, "refresh_token": refreshToken, "grant_type": "refresh_token"]).access_token
        }
        refreshing = task
        return try await task.value
    }

    private func requestTokens(_ fields: KeyValuePairs<String, String>) async throws -> Tokens {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = OAuth.form(fields)
        let (data, _) = try await URLSession.shared.data(for: r)
        if let t = try? JSONDecoder().decode(Tokens.self, from: data) {
            access = (t.access_token, .now + t.expires_in - 60)
            return t
        }
        let f = try? JSONDecoder().decode(Failure.self, from: data)
        if f?.error == "invalid_grant" { forget(); throw AppError.signedOut }
        throw AppError("Google a refusé la connexion : \(f?.error_description ?? f?.error ?? "réponse inattendue").")
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}
