import SwiftUI
import UserNotifications
import WebKit

@MainActor @Observable
final class NewVideos: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NewVideos()

    private let defaults: UserDefaults
    var enabled: Bool? { didSet { defaults.set(enabled, forKey: "newVideosEnabled") } }
    var refused = false
    var opened: Hit?
    private(set) var channels: Set<String> {
        didSet {
            defaults.set(Array(channels), forKey: "newVideosChannels")
            // Une chaîne ajoutée compte dès maintenant : la première vérification peut n'avoir lieu que des heures plus tard.
            latest = Dictionary(uniqueKeysWithValues: channels.map { ($0, latest[$0] ?? .now) })
        }
    }
    private var readAt: Date? { didSet { defaults.set(readAt, forKey: "newVideosReadAt") } }
    private var latest: [String: Date] { didSet { defaults.set(latest, forKey: "newVideosLatest") } }
    @ObservationIgnored private var updating = false
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var account = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "newVideosEnabled") as? Bool
        let savedChannels = Set(defaults.stringArray(forKey: "newVideosChannels") ?? [])
        channels = savedChannels
        readAt = defaults.object(forKey: "newVideosReadAt") as? Date
        latest = (defaults.dictionary(forKey: "newVideosLatest") as? [String: Date] ?? [:])
            .filter { savedChannels.contains($0.key) }
    }

    func turnOn() async {
        enabled = true
        let center = UNUserNotificationCenter.current()
        refused = await center.notificationSettings().authorizationStatus == .denied
        let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        if enabled == true { enabled = allowed }
    }

    func update(in webView: WKWebView) async {
        guard !updating, webView.url?.host() == "www.youtube.com",
              readAt.map({ Date.now.timeIntervalSince($0) >= 6 * 3_600 }) ?? true else { return }
        updating = true
        defer { updating = false }
        let previousEdits = edits
        // Une réponse en vol pourrait écraser un changement de cloche ou une déconnexion.
        guard let ids = try? await webView.callAsyncJavaScript(Self.script, contentWorld: .defaultClient) as? [String],
              edits == previousEdits, !Task.isCancelled else { return }
        channels = Set(ids)
        readAt = .now
    }

    func set(_ channel: String, on: Bool) {
        edits += 1
        if on { channels.insert(channel) }
        else { channels.remove(channel) }
    }

    func forget() {
        edits += 1
        account += 1
        channels = []
        readAt = nil
        opened = nil
    }

    func check() async {
        guard enabled == true, !checking, !channels.isEmpty else { return }
        checking = true
        defer { checking = false }
        let currentAccount = account
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let ids = Array(channels)
        for start in stride(from: 0, to: ids.count, by: 8) {
            guard enabled == true, account == currentAccount, !Task.isCancelled else { return }
            await withTaskGroup(of: (String, [Entry]).self) { group in
                for id in ids[start..<min(start + 8, ids.count)] {
                    group.addTask { (id, await Self.feed(for: id, in: session)) }
                }
                for await (id, entries) in group {
                    guard enabled == true, account == currentAccount, !Task.isCancelled else {
                        group.cancelAll()
                        return
                    }
                    await notify(entries, for: id, account: currentAccount)
                }
            }
        }
    }

    private func notify(_ entries: [Entry], for id: String, account currentAccount: Int) async {
        let now = Date.now
        guard channels.contains(id), let newest = entries.map(\.published).filter({ $0 <= now }).max() else { return }
        let center = UNUserNotificationCenter.current()
        for entry in Self.fresh(entries, after: latest[id], now: now) {
            guard enabled == true, !Task.isCancelled else { return }
            let content = UNMutableNotificationContent()
            content.title = entry.channel
            content.body = entry.title
            content.sound = .default
            content.threadIdentifier = id
            content.userInfo = ["id": entry.id]
            // Garder cette vidéo à vérifier si le système n'a pas accepté la notification.
            do { try await center.add(UNNotificationRequest(identifier: entry.id, content: content, trigger: nil)) }
            catch { return }
            guard account == currentAccount, channels.contains(id) else { return }
            latest[id] = entry.published
        }
        if newest > (latest[id] ?? .distantPast) { latest[id] = newest }
    }

    private nonisolated static func feed(for id: String, in session: URLSession) async -> [Entry] {
        guard id.hasPrefix("UC"), let url = URL(string: "https://www.youtube.com/feeds/videos.xml?playlist_id=UULF\(id.dropFirst(2))"),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return entries(data)
    }

    struct Entry: Equatable, Sendable {
        let id, channel, title: String
        let published: Date
    }

    nonisolated static func entries(_ xml: Data) -> [Entry] {
        let parser = XMLParser(data: xml), delegate = AtomEntries()
        parser.delegate = delegate
        return parser.parse() ? delegate.entries : []
    }

    nonisolated static func fresh(_ entries: [Entry], after last: Date?, now: Date) -> [Entry] {
        guard let last else { return [] }
        let cutoff = max(last, now.addingTimeInterval(-24 * 3_600))
        return entries.filter { $0.published > cutoff && $0.published <= now }.sorted { $0.published < $1.published }
    }

    nonisolated static let script = """
    function find(item, match) {
      return item && typeof item === 'object' && (match(item) || Object.values(item).some(value => find(value, match)));
    }

    for (let i = 0; i < 2; i++) {
      const res = await fetch('/feed/channels', { credentials: 'include' });
      if (!res.ok) throw new Error('YouTube a répondu ' + res.status);
      const html = await res.text(), marker = html.indexOf('var ytInitialData = ');
      const start = html.indexOf('{', marker), end = html.indexOf(';</script>', start);
      if (marker < 0 || start < 0 || end < 0) continue;

      const channels = new Set();
      let found = false;
      find(JSON.parse(html.slice(start, end)), item => {
        const button = item.subscribeButtonRenderer;
        if (button) {
          found = true;
          if (typeof button.channelId === 'string' && find(button.notificationPreferenceButton, item => {
            const bell = item.menuServiceItemRenderer;
            return bell?.isSelected === true && bell.icon?.iconType === 'NOTIFICATIONS_ACTIVE';
          })) channels.add(button.channelId);
        }
        return false;
      });
      if (!found) throw new Error('Page sans boutons d’abonnement');
      return [...channels];
    }
    throw new Error('Page sans données');
    """

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { completion([.banner, .list, .sound]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping () -> Void) {
        let content = response.notification.request.content
        let id = content.userInfo["id"] as? String, title = content.body, channel = content.title
        DispatchQueue.main.async {
            if let id { self.opened = Hit(kind: .video, id: id, title: title, detail: channel) }
            completion()
        }
    }
}

private final class AtomEntries: NSObject, XMLParserDelegate {
    var entries: [NewVideos.Entry] = []
    private var path: [String] = []
    private var fields: [String: String] = [:]
    private var text = ""
    private let date = ISO8601DateFormatter()

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        path.append(elementName)
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        defer { path.removeLast() }
        switch path {
        case ["feed", "entry", "yt:videoId"], ["feed", "entry", "title"], ["feed", "entry", "published"],
             ["feed", "entry", "author", "name"]:
            fields[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case ["feed", "entry"]:
            defer { fields.removeAll() }
            guard let id = fields["yt:videoId"], !id.isEmpty, let channel = fields["name"], let title = fields["title"],
                  let published = fields["published"].flatMap(date.date(from:)) else { return }
            entries.append(NewVideos.Entry(id: id, channel: channel, title: title, published: published))
        default: break
        }
    }
}

extension View {
    func newVideos(in webView: WKWebView, open: @escaping (Hit) -> Void) -> some View {
        @Bindable var videos = NewVideos.shared
        return alert("Recevoir les nouvelles vidéos ?", isPresented: Binding { videos.enabled == nil } set: { _ in }) {
            Button("Oui") {
                videos.enabled = true
                Task { await videos.turnOn() }
            }
            Button("Non merci", role: .cancel) { videos.enabled = false }
        } message: {
            Text("Lucarne t'avertit quand une chaîne dont la cloche est sur « Toutes » publie une vidéo.")
        }
        .alert("Notifications bloquées", isPresented: $videos.refused) {
            Button("OK") {}
        } message: {
            Text("Autorise Lucarne dans les réglages de notifications de ton appareil, puis réactive l'option.")
        }
        .task(id: videos.enabled) {
            guard videos.enabled == true else { return }
            // Au démarrage sur Mac, le site peut s'ouvrir après la vue.
            for _ in 0..<20 {
                if webView.url?.host() == "www.youtube.com", !webView.isLoading { break }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
            while !Task.isCancelled {
                await videos.update(in: webView)
                await videos.check()
                try? await Task.sleep(for: .seconds(15 * 60))
            }
        }
        .onChange(of: videos.opened, initial: true) {
            guard let hit = videos.opened else { return }
            videos.opened = nil
            open(hit)
        }
    }
}

struct NewVideosToggle: View {
    var detail: String? = nil

    var body: some View {
        let videos = NewVideos.shared
        Toggle(isOn: Binding { videos.enabled == true } set: { on in
            if on { Task { await videos.turnOn() } }
            else { videos.enabled = false }
        }) {
            Text("Nouvelles vidéos")
            if let detail { Text(detail) }
        }
    }
}
