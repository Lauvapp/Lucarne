import Observation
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
        guard let url, url.host() == "www.youtube.com" else { return nil }
        let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "list" }?.value
        let key = url.path() == "/playlist" ? "/playlist?list=\(list ?? "")" : (url.path().isEmpty ? "/" : url.path())
        guard let s = Self.allCases.first(where: { $0.path == key }) else { return nil }
        self = s
    }
}

/// Le site YouTube, avec la session de l'utilisateur, sans son en-tête, son menu, les Shorts ni les posts.
@MainActor @Observable
final class SiteBrowser: PageDialogs, WKNavigationDelegate, WKScriptMessageHandler {
    private(set) var title = "YouTube"
    private(set) var section: SiteSection?
    /// Le texte cherché, sur une page de résultats.
    private(set) var searched: String?
    private(set) var canGoBack = false
    private(set) var loading = false
    private(set) var failure: String?
    let downloader = Downloader()
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private var watchers: [NSKeyValueObservation] = []
    @ObservationIgnored private var reissued: URL?
    @ObservationIgnored private let sponsorBlock = SponsorBlock()
    @ObservationIgnored private var ready: Task<Void, Never>?

    static let tools = try! String(contentsOf: Bundle.main.url(forResource: "tools", withExtension: "js")!, encoding: .utf8)

    /// Dépend de la structure du site : à revoir ici si YouTube la change.
    private static let css = """
    ytd-app { --ytd-masthead-height: 0px !important; --ytd-toolbar-height: 0px !important; }
    #masthead-container, tp-yt-app-drawer, ytd-mini-guide-renderer { display: none !important; }
    #frosted-glass { display: none !important; }
    #frosted-glass.with-chipbar { display: block !important; height: 56px !important; }
    ytd-page-manager { margin-top: 0 !important; margin-left: 0 !important; }
    ytd-reel-shelf-renderer, ytd-rich-shelf-renderer[is-shorts], .lucarne-short,
    grid-shelf-view-model:has(a[href^="/shorts/"]),
    :is(ytd-rich-item-renderer, ytd-video-renderer, ytd-grid-video-renderer, ytd-compact-video-renderer,
        ytd-playlist-video-renderer, yt-lockup-view-model):has(a[href^="/shorts/"]),
    yt-tab-shape[tab-title="Shorts"] { display: none !important; }
    /* Les posts des chaînes, avec le bloc qui les contient. Le nom de l'onglet dépend de la langue du compte. */
    ytd-post-renderer, ytd-backstage-post-thread-renderer,
    :is(ytd-rich-section-renderer, ytd-rich-item-renderer, ytd-shelf-renderer):has(ytd-post-renderer, ytd-backstage-post-renderer),
    yt-tab-shape:is([tab-title="Posts"], [tab-title="Communauté"], [tab-title="Community"]) { display: none !important; }
    html[data-lucarne-notools] #lucarne-bar { display: none !important; }
    /* Fenêtre large : les suggestions défilent dans leur colonne, la vidéo ne bouge pas. */
    html:not([data-lucarne-joined]) ytd-watch-flexy[is-two-columns_]:not([theater], [fullscreen]) #secondary {
      position: sticky !important; top: 0; align-self: flex-start; height: 100vh; box-sizing: border-box;
      overflow-y: auto; overscroll-behavior: contain; scrollbar-width: thin; }
    /* La lueur autour de la vidéo, redessinée sans arrêt, triple le travail de la page. */
    ytd-watch-flexy [id^="cinematics"] { display: none !important; }
    /* Fenêtre étroite : elles sont sous la vidéo, qui reste collée en haut s'il reste assez de place dessous. */
    @media (max-aspect-ratio: 4/3) {
      html:not([data-lucarne-joined]) ytd-watch-flexy[is-single-column]:not([fullscreen]) #full-bleed-container {
        position: sticky !important; top: 0; z-index: 100; }
    }
    """

    override init() {
        let c = WKWebViewConfiguration()
        c.mediaTypesRequiringUserActionForPlayback = []
        c.preferences.isElementFullscreenEnabled = true
        // Sur Mac, une page (ou une pub) pourrait sinon ouvrir le navigateur sans clic.
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.enablePictureInPicture()
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        c.userContentController.addUserScript(WKUserScript(source: """
        if (location.hostname === 'www.youtube.com') {
          const s = document.createElement('style'); s.textContent = `\(Self.css)`;
          document.documentElement.appendChild(s);
          // YouTube met le focus sur « Tout » en affichant des résultats : il l'entourerait de rouge et le prendrait
          // au champ de recherche de l'app. Au clavier, les filtres restent accessibles.
          const focus = HTMLElement.prototype.focus;
          HTMLElement.prototype.focus = function (o) {
            const forced = this.closest('yt-chip-cloud-chip-renderer') && !window.event?.type.startsWith('key');
            if (document.hasFocus() && !forced) focus.call(this, o);
          };
          // Le filtre « Shorts » n'a pas d'attribut reconnaissable : on le trouve à son texte.
          setInterval(() => document.querySelectorAll('yt-chip-cloud-chip-renderer').forEach(e =>
            e.classList.toggle('lucarne-short', e.textContent.trim() === 'Shorts')), 1000);
        }
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        c.userContentController.addUserScript(WKUserScript(source: Self.tools, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        c.webExtensionController = sponsorBlock.controller
        webView = WKWebView(frame: .zero, configuration: c)
        super.init()
        c.userContentController.add(self, contentWorld: .defaultClient, name: "lucarne")
        // Une page chargée avant l'extension n'en profiterait pas : la première attend (voir load).
        ready = Task { [sponsorBlock, webView] in
            do { try await sponsorBlock.load(in: webView) } catch { NSLog("SponsorBlock : %@", error.localizedDescription) }
        }
        downloader.changed = { [weak self] in self?.showDownload() }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.underPageBackgroundColor = .windowBackgroundColor
        watchers = [
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } },
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.update() } },
        ]
    }

    /// Les réglages de la fenêtre Réglages qui concernent la page. Seuls ceux qu'on désactive la marquent.
    func applySettings() {
        let off = { UserDefaults.standard.object(forKey: $0) as? Bool == false }
        webView.evaluateJavaScript("""
        document.documentElement?.toggleAttribute('data-lucarne-joined', \(off("splitScroll")));
        document.documentElement?.toggleAttribute('data-lucarne-notools', \(off("showTools")));
        """, completionHandler: nil)
    }
    func webView(_ w: WKWebView, didCommit navigation: WKNavigation!) { failure = nil; applySettings() }
    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) { applySettings(); showDownload() }

    private func update() {
        if Self.isHidden(webView.url) {
            if webView.canGoBack { webView.goBack() } else { open(.home) }
            return
        }
        section = SiteSection(url: webView.url)
        searched = Self.searched(webView.url)
        canGoBack = webView.canGoBack
        loading = webView.isLoading
        // Hors de YouTube (connexion Google…), l'adresse réelle : c'est là qu'on tape un mot de passe.
        let host = webView.url?.host() ?? "www.youtube.com"
        // Au retour d'une vidéo sur des résultats, YouTube laisse le titre de la vidéo.
        title = section?.title ?? (Self.isYouTube(host) ? searched ?? Self.clean(webView.title ?? "") : host)
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let body = m.body as? [String: Any] else { return }
        switch body["type"] as? String {
        case "capture":
            guard let s = body["png"] as? String, let png = Data(base64Encoded: s) else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = title.replacingOccurrences(of: #"[/:\\]"#, with: "-", options: .regularExpression) + ".png"
            panel.begin { r in
                guard r == .OK, let url = panel.url else { return }
                do { try png.write(to: url) } catch { NSAlert(error: error).runModal() }
            }
        case "download":
            if let id = body["id"] as? String { downloader.open(id) }
        default: break
        }
    }

    /// Le bouton de la page montre l'avancement.
    private func showDownload() {
        webView.callAsyncJavaScript("downloadLabel(label)", arguments: ["label": downloader.label], in: nil, in: .defaultClient)
    }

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

    func open(_ s: SiteSection) {
        go(s.url, s.browseID.hasPrefix("VL") ? "PLAYLIST" : "BROWSE", ["browseEndpoint": ["browseId": s.browseID]])
    }
    func open(_ h: Hit) {
        // Les touches (espace, k…) doivent aller à la vidéo, une fois que SwiftUI a quitté le champ de recherche.
        DispatchQueue.main.async { [webView] in webView.window?.makeFirstResponder(webView) }
        if h.kind == .channel { go(h.url, "CHANNEL", ["browseEndpoint": ["browseId": h.id]]) }
        else { go(h.url, "WATCH", ["watchEndpoint": ["videoId": h.id]]) }
    }
    func search(_ q: String) {
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [.init(name: "search_query", value: q)]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        go(c.url!, "SEARCH", ["searchEndpoint": ["query": q]])
    }
    func back() { failure = nil; webView.goBack() }
    func reload() { failure = nil; if webView.url == nil { open(.start) } else { webView.reload() } }
    func stop() {
        sponsorBlock.unload()
        downloader.cancel()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }
    func openSponsorSettings() { sponsorBlock.openSettings() }
    /// Change de page comme un clic sur le site, bien plus vite qu'un chargement complet. Si le site ne réagit pas, la page est chargée.
    private func go(_ u: URL, _ type: String, _ target: [String: Any]) {
        guard failure == nil, webView.url?.host() == "www.youtube.com" else { return load(u) }
        var page: [String: Any] = ["url": u.absoluteString.replacingOccurrences(of: "https://www.youtube.com", with: ""), "webPageType": "WEB_PAGE_TYPE_" + type]
        // Le code des pages vidéo, comme dans les liens du site : sans lui, le lecteur garde la vidéo précédente.
        if type == "WATCH" { page["rootVe"] = 3832 }
        var endpoint = target
        endpoint["commandMetadata"] = ["webCommandMetadata": page]
        Task {
            let started = try? await webView.callAsyncJavaScript(Self.navigate, arguments: ["endpoint": endpoint], contentWorld: .page) as? Bool
            if started != true { load(u) }
        }
    }
    static let navigate = """
    const app = document.querySelector('ytd-app');
    let started = false;
    const on = () => { started = true; };
    addEventListener('yt-navigate-start', on);
    app?.dispatchEvent(new CustomEvent('yt-navigate', { bubbles: true, composed: true, detail: { endpoint } }));
    removeEventListener('yt-navigate-start', on);
    return started;
    """
    private func load(_ u: URL) {
        failure = nil
        Task { await ready?.value; webView.load(URLRequest(url: u)) }
    }

    nonisolated static func isYouTube(_ h: String) -> Bool { h == "youtube.com" || h.hasSuffix(".youtube.com") }
    /// La connexion passe par le Google du pays : google.fr, google.co.uk, google.com.br…
    nonisolated static func isGoogle(_ h: String) -> Bool {
        isYouTube(h) || h.range(of: #"^(.+\.)?google\.(com|[a-z]{2}|com?\.[a-z]{2})$"#, options: .regularExpression) != nil
    }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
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

    func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        if (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        failure = error.localizedDescription
    }

    override func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = a.request.url else { return nil }
        if url.path() == "/redirect", let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value,
           let target = URL(string: q) { Self.open(target, over: w.window) }
        else if let h = url.host(), Self.isGoogle(h) { w.load(a.request) }
        else { Self.open(url, over: w.window) }
        return nil
    }
}

struct SiteMainView: View {
    let browser: SiteBrowser
    @Environment(Library.self) private var library
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        NavigationStack {
            Group {
                if let f = browser.failure {
                    ContentUnavailableView { Label("Chargement impossible", systemImage: "wifi.exclamationmark") } description: { Text(f) } actions: {
                        Button("Réessayer") { browser.reload() }
                    }
                } else { SiteWeb(webView: browser.webView) }
            }
            .modifier(PageBackground())
            .navigationTitle(browser.title)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("Retour", systemImage: "chevron.left") { browser.back() }.disabled(!browser.canGoBack)
                }
                ToolbarItemGroup(placement: .principal) {
                    ForEach(SiteSection.allCases) { s in
                        let current = browser.section == s
                        Button { browser.open(s) } label: {
                            Label(s.title, systemImage: s.icon).foregroundStyle(current ? Color.brand : .primary)
                        }
                        .help(s.title)
                        .accessibilityAddTraits(current ? .isSelected : [])
                    }
                }
                ToolbarItem { Button("Actualiser", systemImage: "arrow.clockwise") { browser.reload() } }
                ToolbarItem { SettingsLink { Label("Réglages", systemImage: "gearshape") }.help("Réglages") }
            }
            .searchable(text: $query, placement: .toolbar, prompt: "Rechercher sur YouTube")
            .searchFocused($searching)
            .onChange(of: library.searchRequests) { searching = true }
            .onSubmit(of: .search) {
                let q = query.trimmingCharacters(in: .whitespaces)
                // Sans quitter le champ, les aperçus s'ouvriraient par-dessus les résultats.
                if !q.isEmpty { searching = false; browser.search(q) }
            }
            // Ouvrir un aperçu vide le champ : au retour sur les résultats, il reprend leur texte.
            .onChange(of: browser.searched) { if let s = browser.searched { query = s } }
            .suggestions($query, active: searching, find: Suggestions.find) { browser.open($0) }
        }
        .sheet(isPresented: Bindable(browser.downloader).shown) { DownloadSheet(downloader: browser.downloader) }
        .onAppear { if browser.webView.url == nil { browser.open(.start) } }
    }
}

private struct SiteWeb: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WebContainer { WebContainer(webView) }
    func updateNSView(_ v: WebContainer, context: Context) {}
}

extension WKPreferences {
    /// Sur Mac, WebKit coupe le mini-lecteur flottant par défaut et n'offre pas de réglage public.
    /// Si une version de macOS retire celui-ci, le bouton se masque, sans plantage.
    func enablePictureInPicture() {
        if responds(to: Selector(("_setAllowsPictureInPictureMediaPlayback:"))) { setValue(true, forKey: "allowsPictureInPictureMediaPlayback") }
    }
}

/// En plein écran, WebKit déplace la vue web dans sa propre fenêtre. Si SwiftUI la gérait directement, il continuerait à lui
/// imposer la taille de la page. Il ne gère donc que ce conteneur, qui ne touche à la vue web que lorsqu'elle est chez lui.
final class WebContainer: NSView {
    let webView: WKWebView
    init(_ w: WKWebView) {
        webView = w
        super.init(frame: .zero)
        w.autoresizingMask = [.width, .height]
        addSubview(w)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        if webView.superview === self { webView.frame = bounds }
    }
}
