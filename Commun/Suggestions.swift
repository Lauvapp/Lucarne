import SwiftUI

/// Un aperçu sous le champ de recherche : une chaîne ou une vidéo.
struct Hit: Identifiable, Hashable {
    enum Kind: Hashable { case channel, video, playlist }
    let kind: Kind, id, title, detail: String
    var image: URL?
    var badge: String? = nil
    var channelID: String? = nil
    var url: URL {
        let path = switch kind { case .channel: "/channel/"; case .video: "/watch?v="; case .playlist: "/playlist?list=" }
        return URL(string: "https://www.youtube.com" + path + id)!
    }
}

/// La recherche du site, sans compte ni cookies : taper dans le champ ne remplit pas l'historique et n'use pas le quota de l'API.
enum Suggestions {
    private static let session = URLSession(configuration: .ephemeral)

    static func find(_ q: String) async throws -> [Hit] {
        async let channels = answer(q, filter: "EgIQAg==")
        async let videos = answer(q, filter: "EgIQAQ==")
        return try await hits(channels: channels, videos: videos, for: q)
    }

    private static func answer(_ q: String, filter: String) async throws -> Data {
        var r = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false")!, timeoutInterval: 8)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20261201.00.00", "hl": "fr", "gl": "FR"]], "query": q, "params": filter])
        return try await session.data(for: r).0
    }

    /// Dépend de la structure des réponses de YouTube : à revoir ici si elle change.
    static func hits(channels: Data, videos: Data, for q: String) throws -> [Hit] {
        let plain = { (s: String) in s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber } }
        let wanted = plain(q)
        let c = try all("channelRenderer", in: channels).compactMap { r -> Hit? in
            guard let id = r["channelId"] as? String, let title = text(r["title"]) else { return nil }
            // YouTube range le pseudo dans « abonnés », et les abonnés dans « vidéos ».
            let handle = text(r["subscriberCountText"]) ?? ""
            // Sans ressemblance avec le nom, c'est une vidéo qu'on cherche.
            guard !wanted.isEmpty, plain(title).contains(wanted) || plain(handle).contains(wanted) else { return nil }
            return Hit(kind: .channel, id: id, title: title, detail: text(r["videoCountText"]) ?? "Chaîne", image: image(r))
        }
        let v = try all("videoRenderer", in: videos).compactMap { r -> Hit? in
            guard let id = r["videoId"] as? String, let title = text(r["title"]), !link(r).hasPrefix("/shorts/") else { return nil }
            return Hit(kind: .video, id: id, title: title, detail: [text(r["ownerText"]), text(r["lengthText"])].compactMap { $0 }.joined(separator: " · "), image: image(r))
        }
        return Array(c.prefix(2) + v.prefix(5))
    }

    private static func all(_ key: String, in data: Data) throws -> [[String: Any]] {
        func walk(_ x: Any) -> [[String: Any]] {
            if let a = x as? [Any] { return a.flatMap(walk) }
            guard let d = x as? [String: Any] else { return [] }
            if let found = d[key] as? [String: Any] { return [found] }
            return d.values.flatMap(walk)
        }
        return walk(try JSONSerialization.jsonObject(with: data))
    }
    private static func text(_ x: Any?) -> String? {
        let d = x as? [String: Any]
        return d?["simpleText"] as? String ?? (d?["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
    }
    private static func image(_ r: [String: Any]) -> URL? {
        let list = (r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
        return (list?.first?["url"] as? String).flatMap { URL(string: $0.hasPrefix("//") ? "https:" + $0 : $0) }
    }
    private static func link(_ r: [String: Any]) -> String {
        let m = (r["navigationEndpoint"] as? [String: Any])?["commandMetadata"] as? [String: Any]
        return (m?["webCommandMetadata"] as? [String: Any])?["url"] as? String ?? ""
    }
}

extension View {
    /// Sur une seule ligne : un retour à la ligne, comme celui de la dictée, pousserait le texte hors du champ. Le contenu de la fenêtre garde les siennes.
    func searchField(_ query: Binding<String>) -> some View {
        lineLimit(nil).searchable(text: query, placement: .toolbar, prompt: "Rechercher sur YouTube").lineLimit(1)
    }
    func suggestions(_ query: Binding<String>, active: Bool, find: @escaping (String) async throws -> [Hit], open: @escaping (Hit) -> Void) -> some View {
        modifier(SuggestionList(query: query, active: active, find: find, open: open))
    }
}

private struct SuggestionList: ViewModifier {
    @Binding var query: String
    let active: Bool
    let find: (String) async throws -> [Hit]
    let open: (Hit) -> Void
    @State private var hits: [Hit] = []

    func body(content: Content) -> some View {
        content
            .searchSuggestions {
                ForEach(active ? hits : []) { h in
                    Button { query = ""; open(h) } label: { HitRow(hit: h) }
                }
            }
            .task(id: query) {
                let q = query.trimmingCharacters(in: .whitespaces)
                guard q.count > 1 else { hits = []; return }
                // Une pause dans la frappe, pour ne pas interroger YouTube à chaque lettre.
                do { try await Task.sleep(for: .milliseconds(200)); hits = try await find(q) }
                catch { if !Task.isCancelled { hits = [] } }
            }
    }
}

private struct HitRow: View {
    let hit: Hit
    var body: some View {
        let channel = hit.kind == .channel
        HStack(spacing: 10) {
            AsyncImage(url: hit.image) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.2) }
                .frame(width: channel ? 36 : 64, height: 36)
                .clipShape(.rect(cornerRadius: channel ? 18 : 5))
                .frame(width: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(hit.title).lineLimit(1)
                Text(hit.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
