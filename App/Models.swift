import Foundation

struct Video: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var channelID: String
    var channelTitle: String
    var description: String = ""
    var published: Date
    var duration: Int
    var thumbnail: URL?
    /// Largeur / hauteur, si YouTube la connaît.
    var aspectRatio: Double?
    var live: String = "none"

    /// YouTube n'indique pas quelles vidéos sont des Shorts. Un Short dure au plus 3 minutes
    /// et il est vertical ou carré. Sans format connu, on masque : mieux vaut perdre une vidéo courte.
    var isShort: Bool {
        guard live == "none", duration > 0, duration <= 180 else { return false }
        if (title + " " + description).range(of: #"#shorts?\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let aspectRatio else { return true }
        return aspectRatio <= 1.01
    }

    var badge: String {
        switch live {
        case "live": "En direct"
        case "upcoming": "À venir"
        default: Self.clock(duration)
        }
    }

    static func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                  : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct Channel: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var thumbnail: URL?
}

struct Playlist: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var count: Int
    var thumbnail: URL?
}

/// « PT1H2M3S » -> 3723
func parseDuration(_ iso: String) -> Int {
    var total = 0, number = 0
    for c in iso {
        if let d = c.wholeNumberValue { number = number * 10 + d; continue }
        switch c {
        case "W": total += number * 604_800
        case "D": total += number * 86_400
        case "H": total += number * 3_600
        case "M": total += number * 60
        case "S": total += number
        default: break
        }
        number = 0
    }
    return total
}

func parseDate(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    if let d = f.date(from: s) { return d }
    f.formatOptions.insert(.withFractionalSeconds)
    return f.date(from: s)
}
