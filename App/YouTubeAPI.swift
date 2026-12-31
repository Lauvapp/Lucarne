import Foundation

struct Page<T: Decodable>: Decodable { var items: [T]?; var nextPageToken: String? }

struct Thumbs: Decodable {
    struct T: Decodable { var url: URL }
    var medium: T?; var high: T?; var `default`: T?
    var best: URL? { (medium ?? high ?? `default`)?.url }
}

struct VideoItem: Decodable {
    struct Snippet: Decodable {
        var title: String, description: String, channelId: String, channelTitle: String, publishedAt: String
        var thumbnails: Thumbs?; var liveBroadcastContent: String?
    }
    struct Details: Decodable { var duration: String? }
    struct Player: Decodable { var embedWidth: Size?; var embedHeight: Size? }
    /// L'API renvoie ces entiers sous forme de texte.
    struct Size: Decodable {
        var value: Double
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            value = try (try? c.decode(Double.self)) ?? Double(c.decode(String.self)) ?? 0
        }
    }
    var id: String; var snippet: Snippet; var contentDetails: Details?; var player: Player?

    var video: Video {
        var ratio: Double?
        if let w = player?.embedWidth?.value, let h = player?.embedHeight?.value, w > 0, h > 0 { ratio = w / h }
        return Video(id: id, title: snippet.title, channelID: snippet.channelId, channelTitle: snippet.channelTitle,
                     description: snippet.description, published: parseDate(snippet.publishedAt) ?? .distantPast,
                     duration: parseDuration(contentDetails?.duration ?? ""), thumbnail: snippet.thumbnails?.best,
                     aspectRatio: ratio, live: snippet.liveBroadcastContent ?? "none")
    }
}

private struct SubscriptionItem: Decodable {
    struct S: Decodable { struct R: Decodable { var channelId: String }; var title: String; var resourceId: R; var thumbnails: Thumbs? }
    var snippet: S
}
private struct PlaylistItem: Decodable {
    struct S: Decodable { var title: String; var thumbnails: Thumbs? }
    struct D: Decodable { var itemCount: Int }
    struct P: Decodable { var privacyStatus: String }
    var id: String; var snippet: S?; var contentDetails: D?; var status: P?
}
private struct EntryItem: Decodable {
    struct D: Decodable { var videoId: String; var videoPublishedAt: String? }
    var contentDetails: D
}
private struct SearchItem: Decodable { struct I: Decodable { var videoId: String? }; var id: I }
private struct RatingItem: Decodable { var rating: String }
private struct Ignored: Decodable {}

struct Cursor: Sendable { var playlist: String?; var token: String }
struct Batch: Sendable { var videos: [Video]; var next: Cursor? }

struct NotFound: Error {}

@MainActor
struct YouTubeAPI {
    let account: Account
    private let signOuts: Int
    /// Faux si le compte a été déconnecté depuis le début de l'opération.
    var isCurrent: Bool { account.signOuts == signOuts }

    init(account: Account) { self.account = account; signOuts = account.signOuts }

    // MARK: Lecture

    func subscriptions() async throws -> [Channel] {
        try await all("subscriptions", ["part": "snippet", "mine": "true", "order": "alphabetical"], of: SubscriptionItem.self)
            .map { Channel(id: $0.snippet.resourceId.channelId, title: $0.snippet.title, thumbnail: $0.snippet.thumbnails?.best) }
    }

    func playlists() async throws -> [Playlist] {
        try await all("playlists", ["part": "snippet,contentDetails", "mine": "true"], of: PlaylistItem.self)
            .map { Playlist(id: $0.id, title: $0.snippet?.title ?? "Playlist", count: $0.contentDetails?.itemCount ?? 0, thumbnail: $0.snippet?.thumbnails?.best) }
    }

    func liked(after c: Cursor?) async throws -> Batch {
        let p: Page<VideoItem> = try await get("videos", Self.videoParts.merging(["myRating": "like", "maxResults": "50"]) { $1 }, page: c?.token)
        return Batch(videos: Self.clean(p.items ?? []), next: p.nextPageToken.map { Cursor(token: $0) })
    }

    /// nil si la vidéo est un Short ou n'existe plus.
    func video(_ id: String) async throws -> Video? { try await details([id]).first }

    func search(_ q: String, after c: Cursor?) async throws -> Batch {
        let p: Page<SearchItem> = try await get("search", ["part": "id", "type": "video", "maxResults": "50", "q": q], page: c?.token)
        return Batch(videos: try await details((p.items ?? []).compactMap(\.id.videoId)), next: p.nextPageToken.map { Cursor(token: $0) })
    }

    func playlist(_ id: String, after c: Cursor?) async throws -> Batch {
        let (entries, next) = try await entries(id, count: 50, page: c?.token)
        return Batch(videos: try await details(entries.map(\.id)), next: next.map { Cursor(playlist: id, token: $0) })
    }

    func channel(_ id: String, after c: Cursor?) async throws -> Batch {
        if let c, let list = c.playlist { return try await playlist(list, after: c) }
        do { return try await playlist(Self.uploads(id, longOnly: true), after: nil) }
        catch is NotFound { return try await playlist(Self.uploads(id, longOnly: false), after: nil) }
    }

    /// Une requête par chaîne, huit à la fois ; une chaîne en panne ne bloque pas les autres.
    func feed(_ channels: [Channel]) async throws -> [Video] {
        var found: [(id: String, date: Date)] = [], failure: Error?, ok = 0
        try await withThrowingTaskGroup(of: Result<[(id: String, date: Date)], Error>.self) { group in
            var rest = channels.makeIterator()
            func add() {
                guard let c = rest.next() else { return }
                group.addTask {
                    do { return .success(try await recent(c.id)) } catch { return .failure(error) }
                }
            }
            for _ in 0..<8 { add() }
            while let r = try await group.next() {
                switch r {
                case .success(let v): found += v; ok += 1
                case .failure(let e):
                    if let e = e as? AppError, e == .quota || e == .signedOut { throw e }
                    failure = e
                }
                add()
            }
        }
        if ok == 0, let failure { throw failure }
        let newest = found.sorted { $0.date > $1.date }.prefix(200).map(\.id)
        return try await details(newest).sorted { $0.published > $1.published }
    }

    private func recent(_ channel: String) async throws -> [(id: String, date: Date)] {
        for longOnly in [true, false] {
            do { return try await entries(Self.uploads(channel, longOnly: longOnly), count: 10, page: nil).0 }
            catch is NotFound { continue }
        }
        return []
    }

    /// « UU… » contient toutes les vidéos d'une chaîne, « UULF… » les vidéos longues seulement.
    /// Le second n'est pas documenté par YouTube : s'il manque, on prend le premier et `isShort` filtre.
    nonisolated static func uploads(_ channel: String, longOnly: Bool) -> String {
        (longOnly ? "UULF" : "UU") + channel.dropFirst(2)
    }

    private func entries(_ playlist: String, count: Int, page: String?) async throws -> ([(id: String, date: Date)], String?) {
        let p: Page<EntryItem> = try await get("playlistItems", ["part": "contentDetails", "playlistId": playlist, "maxResults": "\(count)"], page: page)
        return ((p.items ?? []).map { ($0.contentDetails.videoId, $0.contentDetails.videoPublishedAt.flatMap(parseDate) ?? .distantPast) }, p.nextPageToken)
    }

    private static let videoParts = ["part": "snippet,contentDetails,player", "maxHeight": "720"]

    private static func clean(_ items: [VideoItem]) -> [Video] { items.map(\.video).filter { !$0.isShort } }

    /// Garde l'ordre demandé et retire les Shorts.
    private func details(_ ids: [String]) async throws -> [Video] {
        var out: [Video] = []
        for start in stride(from: 0, to: ids.count, by: 50) {
            let chunk = Array(ids[start..<min(start + 50, ids.count)])
            let p: Page<VideoItem> = try await get("videos", Self.videoParts.merging(["id": chunk.joined(separator: ",")]) { $1 })
            let byID = Dictionary(Self.clean(p.items ?? []).map { ($0.id, $0) }) { a, _ in a }
            out += chunk.compactMap { byID[$0] }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
    }

    // MARK: Actions

    func isLiked(_ id: String) async throws -> Bool {
        let p: Page<RatingItem> = try await get("videos/getRating", ["id": id])
        return p.items?.first?.rating == "like"
    }

    func setLiked(_ id: String, _ liked: Bool) async throws {
        _ = try await send("videos/rate", ["id": id, "rating": liked ? "like" : "none"], method: "POST")
    }

    /// Ajoute à la playlist privée « À voir », créée au premier usage.
    func addToWatchList(_ id: String) async throws {
        let list: String
        // Une playlist publique du même nom montrerait la vidéo à tout le monde.
        if let existing = try await all("playlists", ["part": "snippet,status", "mine": "true"], of: PlaylistItem.self)
            .first(where: { $0.snippet?.title == "À voir" && $0.status?.privacyStatus == "private" }) {
            list = existing.id
            let p: Page<EntryItem> = try await get("playlistItems", ["part": "contentDetails", "playlistId": list, "videoId": id])
            if p.items?.isEmpty == false { return }
        } else {
            let body: [String: Any] = ["snippet": ["title": "À voir"], "status": ["privacyStatus": "private"]]
            let data = try await send("playlists", ["part": "snippet,status"], method: "POST", body: body)
            list = try JSONDecoder().decode(PlaylistItem.self, from: data).id
        }
        let body: [String: Any] = ["snippet": ["playlistId": list, "resourceId": ["kind": "youtube#video", "videoId": id]]]
        _ = try await send("playlistItems", ["part": "snippet"], method: "POST", body: body)
    }

    // MARK: Réseau

    private func all<T: Decodable>(_ path: String, _ query: [String: String], of: T.Type) async throws -> [T] {
        var out: [T] = [], token: String?
        repeat {
            let p: Page<T> = try await get(path, query.merging(["maxResults": "50"]) { $1 }, page: token)
            out += p.items ?? []
            token = p.nextPageToken
        } while token != nil
        return out
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String], page: String? = nil) async throws -> T {
        var query = query
        query["pageToken"] = page
        return try JSONDecoder().decode(T.self, from: try await send(path, query))
    }

    private struct Failure: Decodable {
        struct E: Decodable { struct R: Decodable { var reason: String? }; var message: String?; var errors: [R]? }
        var error: E
    }

    private func send(_ path: String, _ query: [String: String], method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
        var c = URLComponents(string: "https://www.googleapis.com/youtube/v3/\(path)")!
        c.queryItems = query.map { URLQueryItem(name: $0, value: $1) }
        // URLComponents laisse « + » tel quel, que le serveur lirait comme une espace.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var token = try await account.token()
        for attempt in 0..<2 {
            guard isCurrent else { throw CancellationError() }
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: r)
            guard isCurrent else { throw CancellationError() }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if 200..<300 ~= status { return data }
            if status == 401, attempt == 0 { token = try await account.token(rejected: token); continue }
            let e = try? JSONDecoder().decode(Failure.self, from: data).error
            switch e?.errors?.first?.reason {
            case "quotaExceeded", "dailyLimitExceeded": throw AppError.quota
            case "accessNotConfigured": throw AppError("Active « YouTube Data API v3 » dans ton projet Google Cloud, puis réessaie dans quelques minutes.")
            case "youtubeSignupRequired": throw AppError("Ce compte Google n'a pas encore de chaîne YouTube.")
            default: break
            }
            if status == 404 { throw NotFound() }
            if status == 401 { throw AppError.signedOut }
            throw AppError("YouTube a répondu par une erreur (\(status)). \(e?.message ?? "")")
        }
        throw AppError.signedOut
    }
}
