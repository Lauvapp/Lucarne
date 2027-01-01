import Observation
import SwiftUI
import WebKit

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
    @ObservationIgnored var reissued: URL?
    @ObservationIgnored private let sponsorBlock = SponsorBlock()
    @ObservationIgnored private var ready: Task<Void, Never>?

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
          const s = document.createElement('style'); s.textContent = `\(Self.css + WKWebView.glassCSS)`;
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
        webView.enableGlass()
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

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        policy(for: a, in: w)
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        if (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        failure = error.localizedDescription
    }

    override func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        openPopup(a, in: w); return nil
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
            .searchField($query)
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
        .newVideos(in: browser.webView) { browser.open($0) }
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

extension WKWebView {
    /// Le Liquid Glass d'Apple derrière les commandes du lecteur de YouTube, même en plein écran. WebKit n'offre pas de réglage
    /// public : si une version de macOS retire celui-ci, les commandes gardent leur fond gris, sans plantage.
    func enableGlass() {
        if responds(to: Selector(("_setUseSystemAppearance:"))) { setValue(true, forKey: "useSystemAppearance") }
    }
    /// Dépend de la structure du site : à revoir ici si YouTube la change.
    static let glassCSS = """
    @supports (-apple-visual-effect: -apple-system-glass-material) {
      #movie_player :is(.ytp-play-button, .ytp-prev-button, .ytp-next-button, .ytp-volume-area, .ytp-time-wrapper,
          .ytp-chapter-title, .ytp-right-controls, .ytp-settings-menu,
          yt-player-quick-action-buttons, .ytp-fullscreen-grid-expand-button) {
        color-scheme: dark; background: none !important; -apple-visual-effect: -apple-system-glass-material; }
      /* Sinon le verre s'étend à ce qui dépasse. */
      #movie_player :is(.ytp-volume-area, .ytp-right-controls, .ytp-fullscreen-grid-expand-button) { overflow: clip; }
    }
    """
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
