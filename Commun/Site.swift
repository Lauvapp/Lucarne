import SwiftUI
import WebKit

enum SiteSection: String, CaseIterable, Identifiable {
    case home, subscriptions, history, playlists, later, liked
    var id: Self { self }

    var title: String {
        switch self {
        case .home: "Accueil"
        case .subscriptions: "Abonnements"
        case .history: "Historique"
        case .playlists: "Playlists"
        case .later: "À regarder plus tard"
        case .liked: "J'aime"
        }
    }
    var icon: String {
        switch self {
        case .home: "house"
        case .subscriptions: "play.rectangle.on.rectangle"
        case .history: "clock.arrow.circlepath"
        case .playlists: "list.and.film"
        case .later: "clock"
        case .liked: "hand.thumbsup"
        }
    }
    var path: String {
        switch self {
        case .home: "/"
        case .subscriptions: "/feed/subscriptions"
        case .history: "/feed/history"
        case .playlists: "/feed/playlists"
        case .later: "/playlist?list=WL"
        case .liked: "/playlist?list=LL"
        }
    }
    /// Nom de la page pour YouTube.
    var browseID: String {
        switch self {
        case .home: "FEwhat_to_watch"
        case .subscriptions: "FEsubscriptions"
        case .history: "FEhistory"
        case .playlists: "FEplaylist_aggregation"
        case .later: "VLWL"
        case .liked: "VLLL"
        }
    }
    /// Page affichée à l'ouverture de l'app.
    static var start: Self { UserDefaults.standard.string(forKey: "start").flatMap(Self.init) ?? .home }
    var url: URL { URL(string: "https://www.youtube.com" + path)! }

    init?(url: URL?) {
        guard let url, ["www.youtube.com", "m.youtube.com"].contains(url.host()) else { return nil }
        let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "list" }?.value
        let key = url.path() == "/playlist" ? "/playlist?list=\(list ?? "")" : (url.path().isEmpty ? "/" : url.path())
        guard let s = Self.allCases.first(where: { $0.path == key }) else { return nil }
        self = s
    }
}

/// Session ouverte sur youtube.com dans l'app. Ses cookies restent dans le stockage web de Lucarne, que le lecteur partage.
@MainActor enum SiteSession {
    /// YouTube ne pose ce cookie qu'une fois connecté. Seule sa présence est vérifiée, jamais sa valeur.
    static func isSignedIn() async -> Bool {
        await WKWebsiteDataStore.default().httpCookieStore.allCookies().contains {
            $0.name == "LOGIN_INFO" && ($0.domain == "youtube.com" || $0.domain.hasSuffix(".youtube.com"))
        }
    }

    /// Efface seulement les données web de Lucarne, pas celles de Safari.
    static func signOut() async {
        NewVideos.shared.forget()
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

extension Color {
    /// Rouge YouTube.
    static let brand = Color(red: 1, green: 0, blue: 0.2)
}

extension SiteBrowser {
    static let tools = try! String(contentsOf: Bundle.main.url(forResource: "tools", withExtension: "js")!, encoding: .utf8)

    /// Les pages refermées dès qu'elles s'ouvrent : un Short, un post, ou l'onglet des posts d'une chaîne.
    nonisolated static func isHidden(_ url: URL?) -> Bool {
        url?.path().range(of: "^/(shorts|post)/|^/(@[^/]+|(c|channel|user)/[^/]+)/(posts|community)/?$", options: .regularExpression) != nil
    }

    nonisolated static func searched(_ url: URL?) -> String? {
        guard let url, url.path() == "/results", var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // YouTube écrit les espaces avec des +.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        return c.queryItems?.first { $0.name == "search_query" }?.value
    }

    /// « (3) Ma vidéo - YouTube » -> « Ma vidéo »
    nonisolated static func clean(_ t: String) -> String {
        let s = t.replacingOccurrences(of: #"^\(\d+\+?\)\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*-\s*YouTube$"#, with: "", options: .regularExpression)
        return s.isEmpty ? "YouTube" : s
    }

    nonisolated static func isYouTube(_ h: String) -> Bool { h == "youtube.com" || h.hasSuffix(".youtube.com") }
    /// La connexion passe par le Google du pays : google.fr, google.co.uk, google.com.br…
    nonisolated static func isGoogle(_ h: String) -> Bool {
        isYouTube(h) || h.range(of: #"^(.+\.)?google\.(com|[a-z]{2}|com?\.[a-z]{2})$"#, options: .regularExpression) != nil
    }

    func policy(for a: WKNavigationAction, in w: WKWebView) -> WKNavigationActionPolicy {
        guard a.targetFrame?.isMainFrame == true, let url = a.request.url else { return .allow }
        if url.scheme == "mailto" { Self.open(url); return .cancel }
        guard let host = url.host() else { return .allow }
        // Lien, redirection ou script : l'app n'affiche pas l'adresse, un autre site pourrait se faire passer pour YouTube.
        if !Self.isGoogle(host) { Self.open(url, over: w.window); return .cancel }
        // Refusée avant de charger, la page en cours reste en place.
        if Self.isHidden(url), w.url != nil { return .cancel }
        // Même parade que dans SiteLogin : sinon macOS peut confier la page à l'app web « YouTube ».
        if a.request.httpMethod == "GET", Self.isYouTube(host), host != w.url?.host(), url != reissued {
            reissued = url
            let request = a.request
            Task { w.load(request) }
            return .cancel
        }
        return .allow
    }

    func openPopup(_ a: WKNavigationAction, in w: WKWebView) {
        guard let url = a.request.url else { return }
        if url.path() == "/redirect", let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value,
           let target = URL(string: q) { Self.open(target, over: w.window) }
        else if let h = url.host(), Self.isGoogle(h) { w.load(a.request) }
        else { Self.open(url, over: w.window) }
    }
}
