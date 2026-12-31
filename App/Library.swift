import Observation
import SwiftUI

enum Place: Hashable {
    case feed, playlists, liked
    case channel(Channel), playlist(Playlist), search(String)

    var title: String {
        switch self {
        case .feed: "Abonnements"
        case .playlists: "Playlists"
        case .liked: "J'aime"
        case .channel(let c): c.title
        case .playlist(let p): p.title
        case .search(let q): "« \(q) »"
        }
    }
}

@MainActor @Observable
final class Listing {
    var videos: [Video] = []
    var next: Cursor?
    var loading = false
    var error: String?
    var loadedAt: Date?
}

@MainActor @Observable
final class Library {
    let account = Account()
    var place: Place? = .feed { didSet { if place != oldValue { path = [] } } }
    var path: [Route] = [] { didSet { if path != oldValue { players.pause() } } }
    @ObservationIgnored let players = Players()
    var channels: [Channel] = []
    var playlists: [Playlist] = []
    var searchRequests = 0
    var sidebarError: String?
    let demo: Bool
    @ObservationIgnored private var listings: [Place: Listing] = [:]
    @ObservationIgnored private var channelTask: Task<[Channel], Error>?

    enum Route: Hashable { case video(Video), playlist(Playlist), channel(Channel) }

    private var api: YouTubeAPI { YouTubeAPI(account: account) }
    var isReady: Bool { usesAPI || browser != nil }
    var usesAPI: Bool { demo || account.isSignedIn }
    /// Présent quand l'utilisateur est connecté directement à YouTube.
    private(set) var browser: SiteBrowser?
    private(set) var checkedSite = false

    func restoreSite() async {
        if !usesAPI, browser == nil, await SiteSession.isSignedIn() { browser = SiteBrowser() }
        checkedSite = true
    }

    init(demo: Bool = CommandLine.arguments.contains("--demo")) {
        self.demo = demo
        if demo { channels = Demo.channels; playlists = Demo.playlists } else { account.restore() }
        account.onSignOut = { [weak self] in self?.clear() }
    }

    func listing(_ p: Place) -> Listing {
        if let l = listings[p] { return l }
        let l = Listing()
        listings[p] = l
        return l
    }

    func loadChannels(force: Bool = false) async throws -> [Channel] {
        if demo || (!force && !channels.isEmpty) { return channels }
        if let channelTask { return try await channelTask.value }
        let task = Task { try await api.subscriptions() }
        channelTask = task
        defer { channelTask = nil }
        channels = try await task.value
        return channels
    }

    func loadSidebar(force: Bool = false) async {
        guard !demo else { return }
        let api = api
        sidebarError = nil
        do {
            _ = try await loadChannels(force: force)
            if force || playlists.isEmpty { playlists = try await api.playlists() }
        } catch { if api.isCurrent { sidebarError = Self.text(error) } }
    }

    /// Recharge au plus tous les quarts d'heure, sauf demande explicite, pour ménager le quota.
    func load(_ p: Place, force: Bool = false) async {
        let l = listing(p)
        if l.loading || (!force && l.loadedAt.map { $0 > .now - 900 } == true) { return }
        await fetch(p, l, after: nil)
    }

    func loadMore(_ p: Place) async {
        let l = listing(p)
        guard !l.loading, let next = l.next else { return }
        await fetch(p, l, after: next)
    }

    private func fetch(_ p: Place, _ l: Listing, after: Cursor?) async {
        l.loading = true; l.error = nil
        defer { l.loading = false }
        do {
            // Tâche à part : quitter la page ne perd pas une requête déjà payée en quota.
            let b = try await Task { try await batch(p, after) }.value
            if after == nil { l.videos = b.videos } else {
                let known = Set(l.videos.map(\.id))
                l.videos += b.videos.filter { !known.contains($0.id) }
            }
            l.next = b.next
            l.loadedAt = .now
        } catch { l.error = Self.text(error) }
    }

    private func batch(_ p: Place, _ c: Cursor?) async throws -> Batch {
        if demo { return Batch(videos: Demo.videos(p), next: nil) }
        switch p {
        case .feed: return Batch(videos: try await api.feed(try await loadChannels()), next: nil)
        case .liked: return try await api.liked(after: c)
        case .channel(let ch): return try await api.channel(ch.id, after: c)
        case .playlist(let pl): return try await api.playlist(pl.id, after: c)
        case .search(let q): return try await api.search(q, after: c)
        case .playlists: return Batch(videos: [], next: nil)
        }
    }

    func refresh() async {
        if !usesAPI, let browser { browser.reload(); return }
        let current: Place? = switch path.last {
        case .playlist(let p): .playlist(p)
        case .channel(let c): .channel(c)
        case .video: nil
        case nil: place
        }
        await loadSidebar(force: true)
        if let current, current != .playlists { await load(current, force: true) }
    }

    /// Le lecteur a enchaîné sur une autre vidéo : la page suit, sauf si c'est un Short.
    func follow(_ id: String, from old: Video) async {
        let video: Video?
        // Une panne de réseau ou de quota ne dit pas que c'est un Short : la lecture continue.
        do { video = demo ? Demo.all.first { $0.id == id } : try await api.video(id) } catch { return }
        guard case .video(let current) = path.last, current.id == old.id else { return }
        if let video { path[path.count - 1] = .video(video) } else { path.removeLast() }
    }

    func suggest(_ q: String) async throws -> [Hit] {
        guard demo else { return try await Suggestions.find(q) }
        return channels.filter { $0.title.localizedCaseInsensitiveContains(q) }.map { Hit(kind: .channel, id: $0.id, title: $0.title, detail: "Chaîne") }
            + Demo.videos(.search(q)).map { Hit(kind: .video, id: $0.id, title: $0.title, detail: "\($0.channelTitle) · \($0.badge)", image: $0.thumbnail) }
    }

    func open(_ h: Hit) async {
        if h.kind == .channel { place = .channel(Channel(id: h.id, title: h.title, thumbnail: h.image)); path = []; return }
        let api = api
        let video = demo ? Demo.all.first { $0.id == h.id } : try? await api.video(h.id)
        guard api.isCurrent else { return }
        if let video { path = [.video(video)] } else { place = .search(h.title); path = [] }
    }

    func isLiked(_ v: Video) async -> Bool { demo ? false : (try? await api.isLiked(v.id)) ?? false }

    func setLiked(_ v: Video, _ on: Bool) async throws {
        guard !demo else { return }
        try await api.setLiked(v.id, on)
        listing(.liked).loadedAt = nil
    }

    func addToWatchList(_ v: Video) async throws {
        guard !demo else { return }
        let api = api
        try await api.addToWatchList(v.id)
        playlists = try await api.playlists()
        for (p, l) in listings { if case .playlist = p { l.loadedAt = nil } }
    }

    private func clear() {
        channelTask?.cancel()
        listings = [:]; channels = []; playlists = []; path = []; place = .feed
    }

    func signOut() async {
        await account.signOut()
        // Les réponses de l'API (abonnements, vidéos aimées) y restent sinon sur le disque.
        URLCache.shared.removeAllCachedResponses()
        browser?.stop()
        browser = nil
        await SiteSession.signOut()
    }

    static func text(_ e: Error) -> String {
        if e is NotFound { return "Ce contenu n'existe plus ou n'est pas accessible." }
        if e is DecodingError { return "YouTube a renvoyé une réponse inattendue." }
        return e.localizedDescription
    }
}

/// Données d'exemple (`--demo`) pour voir l'interface sans compte.
enum Demo {
    static let channels = ["Atelier Nord", "Cuisine Lente", "Orbite", "Studio Boucle"].enumerated().map { Channel(id: "UCdemo\($0)", title: $1) }
    static let playlists = [Playlist(id: "p1", title: "À voir", count: 3), Playlist(id: "p2", title: "Espace", count: 2)]
    private static let samples: [(id: String, title: String, duration: Int, ratio: Double)] = [
        ("aqz-KE-bpKQ", "Big Buck Bunny", 635, 1.78), ("M7lc1UVf-VE", "YouTube Developers Live", 1344, 1.78),
        ("eRsGyueVLvQ", "Sintel", 888, 1.78), ("R6MlUcmOul8", "Tears of Steel", 734, 1.78),
        ("TLkA0RELQ1g", "Elephants Dream", 654, 1.78), ("jNQXAC9IVRw", "Me at the zoo", 19, 1.33),
        ("demoShort01", "Ceci est un Short et ne doit pas apparaître", 30, 0.56),
    ]
    static let all: [Video] = samples.enumerated().map { i, v in
        let channel = channels[i % channels.count]
        let age = Double(i * 9 + 2) * 3600
        return Video(id: v.id, title: v.title, channelID: channel.id, channelTitle: channel.title,
                     description: "Description d'exemple.\nhttps://www.youtube.com", published: Date.now.addingTimeInterval(-age),
                     duration: v.duration, thumbnail: URL(string: "https://i.ytimg.com/vi/\(v.id)/mqdefault.jpg"), aspectRatio: v.ratio)
    }.filter { !$0.isShort }

    static func videos(_ p: Place) -> [Video] {
        switch p {
        case .feed: all
        case .liked: Array(all.suffix(3))
        case .channel(let c): all.filter { $0.channelID == c.id }
        case .playlist: Array(all.prefix(3))
        case .search(let q): all.filter { $0.title.localizedCaseInsensitiveContains(q) }
        case .playlists: []
        }
    }
}
