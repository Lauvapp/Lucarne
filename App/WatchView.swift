import SwiftUI
import WebKit

struct WatchView: View {
    let video: Video
    @Environment(Library.self) private var library
    @State private var liked = false
    @State private var saved = false
    @State private var busy = false
    @State private var error: String?
    /// Le lecteur est sur une autre vidéo que la page : ses boutons viseraient la mauvaise.
    @State private var moved = false

    private var channel: Channel {
        library.channels.first { $0.id == video.channelID } ?? Channel(id: video.channelID, title: video.channelTitle)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Player(id: video.id, players: library.players) { id in
                    Task {
                        moved = id != video.id
                        if moved { await library.follow(id, from: video) }
                    }
                }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 12))
                Text(video.title).font(.title2.bold()).textSelection(.enabled)
                HStack {
                    NavigationLink(value: Library.Route.channel(channel)) {
                        HStack { Avatar(channel: channel, size: 34); Text(video.channelTitle).font(.headline) }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    if liked { likeButton.buttonStyle(.borderedProminent) } else { likeButton.buttonStyle(.bordered) }
                    Button(saved ? "Ajoutée" : "À voir", systemImage: saved ? "checkmark" : "plus") {
                        run { try await library.addToWatchList(video); saved = true }
                    }
                    .buttonStyle(.bordered).disabled(busy || saved).help("Ajouter à ta playlist privée « À voir »")
                    ShareLink(item: video.webURL).labelStyle(.iconOnly).buttonStyle(.bordered)
                }
                .controlSize(.large).disabled(moved)
                if let error { Text(error).foregroundStyle(.red) }
                VStack(alignment: .leading, spacing: 8) {
                    Text(video.published, format: .dateTime.day().month(.wide).year()).font(.headline)
                    if !video.description.isEmpty { Text(linked(video.description)).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.quinary, in: .rect(cornerRadius: 12))
            }
            .frame(maxWidth: 1100)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .modifier(PageBackground())
        .navigationTitle(video.title)
        .task { liked = await library.isLiked(video) }
        // Les liens de la description.
        .environment(\.openURL, OpenURLAction { PageDialogs.open($0); return .handled })
    }

    private var likeButton: some View {
        Button("J'aime", systemImage: liked ? "hand.thumbsup.fill" : "hand.thumbsup") {
            run { try await library.setLiked(video, !liked); liked.toggle() }
        }
        .disabled(busy).accessibilityAddTraits(liked ? .isSelected : [])
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = Library.text(error) }
        }
    }

    private func linked(_ s: String) -> AttributedString {
        let m = NSMutableAttributedString(string: s)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        detector?.enumerateMatches(in: s, range: NSRange(location: 0, length: m.length)) { r, _, _ in
            if let r, let url = r.url, ["http", "https"].contains(url.scheme) { m.addAttribute(.link, value: url, range: r.range) }
        }
        return AttributedString(m)
    }
}

/// SwiftUI ne prévient pas une page recouverte par une autre : la navigation met donc les lecteurs en pause elle-même.
@MainActor final class Players {
    private let all = NSHashTable<WKWebView>.weakObjects()
    func add(_ w: WKWebView) { all.add(w) }
    func pause() { for w in all.allObjects { w.pauseAllMediaPlayback() } }
}

/// La page de la vidéo sur youtube.com, réduite à son lecteur : mêmes commandes, qualité et pubs que sur le site.
struct Player: NSViewRepresentable {
    let id: String
    let players: Players
    /// Le lecteur est passé à cette vidéo (suggestion de fin, lecture automatique, retour).
    let onOpen: (String) -> Void

    /// Dépend de la structure du site : à revoir ici si YouTube la change.
    private static let css = """
    html, body, ytd-app { background: #000 !important; overflow: hidden !important; }
    #masthead-container, tp-yt-app-drawer, ytd-mini-guide-renderer, #secondary, #below, #comments, ytd-miniplayer, .ytp-size-button { display: none !important; }
    #movie_player:not(:fullscreen) { position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important; z-index: 2000 !important; border-radius: 0 !important; }
    """

    static func videoID(_ url: URL?) -> String? {
        guard let url, let host = url.host(), SiteBrowser.isYouTube(host), url.path() == "/watch" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
    }

    final class PlayerWebView: WKWebView {
        var dialogOpen = false
        // La molette fait défiler l'app, sauf dans le choix des cookies et les menus du lecteur.
        override func scrollWheel(with event: NSEvent) {
            if Player.videoID(url) != nil, !dialogOpen { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
        }
    }

    @MainActor final class Coordinator: NSObject, WKUIDelegate, WKScriptMessageHandler {
        var watcher: NSKeyValueObservation?
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            (m.webView as? PlayerWebView)?.dialogOpen = m.body as? Bool ?? false
        }
        func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = a.request.url { PageDialogs.open(url, over: w.window) }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WebContainer {
        let c = WKWebViewConfiguration()
        c.mediaTypesRequiringUserActionForPlayback = []
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.enablePictureInPicture()
        // Sans version de Safari, YouTube croit à un navigateur trop ancien.
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        c.userContentController.addUserScript(WKUserScript(source: """
        if (location.hostname === 'www.youtube.com') {
          const s = document.createElement('style'); s.textContent = `\(Self.css + WKWebView.glassCSS)`;
          document.documentElement.appendChild(s);
          let open = null;
          setInterval(() => {
            const now = [...document.querySelectorAll('tp-yt-paper-dialog, .ytp-settings-menu')].some(e => e.offsetHeight > 0);
            if (now !== open) webkit.messageHandlers.dialog.postMessage(open = now);
          }, 500);
          addEventListener('yt-navigate-finish', () => dispatchEvent(new Event('resize')));
        }
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        c.userContentController.add(context.coordinator, name: "dialog")
        let w = PlayerWebView(frame: .zero, configuration: c)
        w.enableGlass()
        w.uiDelegate = context.coordinator
        players.add(w)
        w.underPageBackgroundColor = .black
        context.coordinator.watcher = w.observe(\.url) { [onOpen] w, _ in
            MainActor.assumeIsolated { if let id = Player.videoID(w.url) { onOpen(id) } }
        }
        var u = URLComponents(string: "https://www.youtube.com/watch")!
        u.queryItems = [.init(name: "v", value: id)]
        w.load(URLRequest(url: u.url!))
        return WebContainer(w)
    }

    func updateNSView(_ v: WebContainer, context: Context) {}

    static func dismantleNSView(_ v: WebContainer, coordinator: Coordinator) {
        coordinator.watcher = nil
        v.webView.loadHTMLString("", baseURL: nil)
    }
}
