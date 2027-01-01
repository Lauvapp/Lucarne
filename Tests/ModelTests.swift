import SwiftUI
import WebKit
import XCTest
@testable import Lucarne

final class ModelTests: XCTestCase {
    func video(_ duration: Int, ratio: Double?, title: String = "Titre", live: String = "none") -> Video {
        Video(id: "x", title: title, channelID: "UCx", channelTitle: "c", published: .now, duration: duration, aspectRatio: ratio, live: live)
    }

    func testShorts() {
        XCTAssertTrue(video(45, ratio: 9 / 16).isShort)
        XCTAssertTrue(video(180, ratio: 1).isShort)
        XCTAssertTrue(video(50, ratio: 16 / 9, title: "Drôle #Shorts").isShort)
        XCTAssertTrue(video(90, ratio: nil).isShort)
        XCTAssertFalse(video(90, ratio: 16 / 9).isShort, "une vraie vidéo courte horizontale reste")
        XCTAssertFalse(video(181, ratio: 9 / 16).isShort)
        XCTAssertFalse(video(0, ratio: nil, live: "live").isShort)
    }

    func testDurations() {
        XCTAssertEqual(parseDuration("PT1H2M3S"), 3723)
        XCTAssertEqual(parseDuration("P1DT1S"), 86_401)
        XCTAssertEqual(parseDuration("P0D"), 0)
        XCTAssertEqual(Video.clock(3723), "1:02:03")
        XCTAssertEqual(Video.clock(65), "1:05")
    }

    func testVideoDecoding() throws {
        let json = #"{"items":[{"id":"abc","snippet":{"title":"T","description":"","channelId":"UC1","channelTitle":"C","publishedAt":"2026-01-02T03:04:05Z","thumbnails":{"medium":{"url":"https://i.ytimg.com/a.jpg"}}},"contentDetails":{"duration":"PT30S"},"player":{"embedHtml":"","embedWidth":"405","embedHeight":"720"}}]}"#
        let page = try JSONDecoder().decode(Page<VideoItem>.self, from: Data(json.utf8))
        let v = try XCTUnwrap(page.items?.first?.video)
        XCTAssertEqual(v.duration, 30)
        XCTAssertTrue(v.isShort)
    }

    func testOAuth() throws {
        // Exemple officiel de la RFC 7636
        XCTAssertEqual(OAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(OAuth.scheme(clientID: "12-ab.apps.googleusercontent.com"), "com.googleusercontent.apps.12-ab")
        XCTAssertNil(OAuth.scheme(clientID: "n'importe quoi"))
        let ok = URL(string: "a:/oauth2redirect?state=s&code=4%2Fx")!
        XCTAssertEqual(try OAuth.code(from: ok, state: "s"), "4/x")
        XCTAssertThrowsError(try OAuth.code(from: ok, state: "autre"))
        XCTAssertEqual(String(data: OAuth.form(["code": "4/x+y&z"]), encoding: .utf8), "code=4%2Fx%2By%26z")
    }

    func testUploadsPlaylist() {
        XCTAssertEqual(YouTubeAPI.uploads("UCabc", longOnly: true), "UULFabc")
        XCTAssertEqual(YouTubeAPI.uploads("UCabc", longOnly: false), "UUabc")
    }

    @MainActor private func library(_ answer: @escaping (URLRequest) -> (Int, String)) -> Library {
        FakeAPI.answer = answer
        URLProtocol.registerClass(FakeAPI.self)
        addTeardownBlock { URLProtocol.unregisterClass(FakeAPI.self) }
        let library = Library(demo: false)
        library.account.access = ("jeton", .distantFuture)
        return library
    }

    @MainActor func testWatchListIsPrivate() async throws {
        var sent: [String] = []
        let library = library { r in
            let path = r.url!.lastPathComponent
            if r.httpMethod == "POST" { sent.append(path); return (200, #"{"id":"privee"}"#) }
            return (200, path == "playlists" ? #"{"items":[{"id":"publique","snippet":{"title":"À voir"},"status":{"privacyStatus":"public"}}]}"# : "{}")
        }
        try await YouTubeAPI(account: library.account).addToWatchList("aqz-KE-bpKQ")
        XCTAssertEqual(sent, ["playlists", "playlistItems"], "La playlist publique est laissée de côté : une privée est créée")
    }

    @MainActor func testRefusedRequestKeepsVideo() async {
        let video = Demo.all[0]
        var status = 403
        let library = library { _ in (status, "{}") }
        library.path = [.video(video)]
        await library.follow("M7lc1UVf-VE", from: video)
        XCTAssertEqual(library.path, [.video(video)], "Une panne ne ferme pas la page")
        status = 200
        await library.follow("M7lc1UVf-VE", from: video)
        XCTAssertEqual(library.path, [], "Un Short, oui")
    }

    /// Le compteur seulement : `signOut` effacerait la vraie session de ce Mac.
    @MainActor func testSignOutDropsPreviousAccount() async {
        var library: Library!, sent: [String] = []
        library = self.library { r in
            let path = r.url!.lastPathComponent
            if r.httpMethod == "POST" { sent.append(path) }
            if path != "subscriptions" { DispatchQueue.main.sync { MainActor.assumeIsolated { library.account.signOuts += 1 } } }
            return (200, path == "playlists" ? #"{"items":[{"id":"p","snippet":{"title":"Compte précédent"}}]}"# : "{}")
        }
        await library.loadSidebar(force: true)
        XCTAssertEqual(library.playlists, [], "Une réponse tardive ne s'affiche pas")
        XCTAssertNil(library.sidebarError)
        try? await library.addToWatchList(Demo.all[0])
        XCTAssertEqual(sent, [], "Rien ne s'écrit dans le compte suivant")
        await library.open(Hit(kind: .video, id: "x", title: "Titre", detail: ""))
        XCTAssertEqual(library.place, .feed, "Une vidéo demandée avant ne s'ouvre pas")
        library.playlists = [Playlist(id: "p", title: "Compte précédent", count: 0)]
        library.account.signOuts += 1
        XCTAssertEqual(library.playlists, [], "Une connexion expirée vide aussi les listes")
    }

    func testSite() {
        for s in SiteSection.allCases { XCTAssertEqual(SiteSection(url: s.url), s) }
        XCTAssertEqual(SiteSection(url: URL(string: "https://m.youtube.com/?ra=m")), .home)
        XCTAssertEqual(SiteSection(url: URL(string: "https://m.youtube.com/feed/history?ra=m")), .history)
        XCTAssertNil(SiteSection(url: URL(string: "https://www.youtube.com/watch?v=abc")))
        XCTAssertNil(SiteSection(url: URL(string: "https://exemple.fr/")))
        XCTAssertEqual(SiteBrowser.clean("(3) Ma vidéo - YouTube"), "Ma vidéo")
        XCTAssertEqual(SiteBrowser.clean("YouTube"), "YouTube")
        XCTAssertEqual(SiteBrowser.searched(URL(string: "https://www.youtube.com/results?search_query=c%2B%2B+%C3%A9t%C3%A9")), "c++ été")
        XCTAssertNil(SiteBrowser.searched(URL(string: "https://www.youtube.com/watch?v=abc")))
    }

    /// L'extension fournie se charge et ne demande que YouTube et son propre service.
    @MainActor func testSponsorBlock() async throws {
        let ext = try await WKWebExtension(resourceBaseURL: XCTUnwrap(SponsorBlock.archive))
        XCTAssertEqual(ext.errors.map(\.localizedDescription), [])
        XCTAssertEqual(Set(ext.allRequestedMatchPatterns.map(\.string)),
                       ["https://*.youtube.com/*", "https://www.youtube-nocookie.com/embed/*", "https://sponsor.ajay.app/*"])
    }

    func testDownload() throws {
        let json = #"{"id":"aqz-KE-bpKQ","title":"T","live_status":"not_live","formats":[{"height":27,"vcodec":"none"},{"height":720,"vcodec":"avc1"},{"height":1080,"vcodec":"avc1","format_note":"1080p60"},{"height":1920,"vcodec":"vp9","format_note":"1080p"},{"vcodec":"none"}]}"#
        XCTAssertEqual(try Downloader.info(Data(json.utf8)).qualities.map(\.label), ["1080p", "1080p", "720p"])
        XCTAssertThrowsError(try Downloader.info(Data(json.replacingOccurrences(of: "not_live", with: "is_live").utf8)))
        XCTAssertEqual(Downloader.step("LUC|avc1.64|  45.3%"), "Vidéo 45 %")
        XCTAssertEqual(Downloader.step("LUC|none|100.0%"), "Audio 100 %")
        XCTAssertEqual(Downloader.step("LUCPP|started"), "Finalisation…")
        XCTAssertNil(Downloader.step("LUC|none|Unknown"))
    }

    func testSuggestions() throws {
        func answer(_ items: String) -> Data { Data(#"{"contents":{"sectionListRenderer":{"contents":[{"itemSectionRenderer":{"contents":[\#(items)]}}]}}}"#.utf8) }
        let channels = answer(#"{"channelRenderer":{"channelId":"UC1","title":{"simpleText":"Écran Large"},"subscriberCountText":{"simpleText":"@EcranLarge"},"videoCountText":{"simpleText":"1 M d’abonnés"},"thumbnail":{"thumbnails":[{"url":"//yt3.ggpht.com/a"}]}}},{"channelRenderer":{"channelId":"UC2","title":{"simpleText":"Autre"}}}"#)
        let videos = answer(#"{"adSlotRenderer":{}},{"videoRenderer":{"videoId":"abc","title":{"runs":[{"text":"Une "},{"text":"vidéo"}]},"ownerText":{"runs":[{"text":"Chaîne"}]},"lengthText":{"simpleText":"10:35"}}},{"videoRenderer":{"videoId":"court","title":{"simpleText":"Short"},"navigationEndpoint":{"commandMetadata":{"webCommandMetadata":{"url":"/shorts/court"}}}}}"#)
        let hits = try Suggestions.hits(channels: channels, videos: videos, for: "ecran large")
        XCTAssertEqual(hits, [Hit(kind: .channel, id: "UC1", title: "Écran Large", detail: "1 M d’abonnés", image: URL(string: "https://yt3.ggpht.com/a")),
                              Hit(kind: .video, id: "abc", title: "Une vidéo", detail: "Chaîne · 10:35")])
        XCTAssertEqual(hits[0].url.absoluteString, "https://www.youtube.com/channel/UC1")
        XCTAssertEqual(try Suggestions.hits(channels: channels, videos: videos, for: "recette").map(\.kind), [.video], "pas de chaîne sans rapport")
    }

    func testNewVideoEntries() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/">
          <title>Titre du flux</title><author><name>Auteur du flux</name></author><published>2020-01-01T00:00:00Z</published>
          <entry>
            <id>yt:video:une</id><yt:videoId>une</yt:videoId><title>Arts &amp; métiers d&#39;hier</title>
            <author><name>Première chaîne</name></author><published>2026-01-02T03:04:05+00:00</published>
            <media:group><media:title>Autre titre</media:title></media:group>
          </entry>
          <entry>
            <yt:videoId>deux</yt:videoId><title>La suite</title><author><name>Seconde chaîne</name></author>
            <published>2026-01-03T03:04:05Z</published><updated>2026-01-04T03:04:05Z</updated>
          </entry>
        </feed>
        """
        let date = ISO8601DateFormatter()
        let first = try XCTUnwrap(date.date(from: "2026-01-02T03:04:05Z"))
        let second = try XCTUnwrap(date.date(from: "2026-01-03T03:04:05Z"))
        XCTAssertEqual(NewVideos.entries(Data(xml.utf8)), [
            .init(id: "une", channel: "Première chaîne", title: "Arts & métiers d'hier", published: first),
            .init(id: "deux", channel: "Seconde chaîne", title: "La suite", published: second)
        ])
    }

    func testFreshVideos() {
        let now = Date(timeIntervalSince1970: 100_000)
        let last = now.addingTimeInterval(-48 * 3_600)
        func entry(_ id: String, hoursAgo: Double) -> NewVideos.Entry {
            .init(id: id, channel: "Chaîne", title: id, published: now.addingTimeInterval(-hoursAgo * 3_600))
        }
        let newest = entry("nouvelle", hoursAgo: 1), older = entry("précédente", hoursAgo: 2)
        let seen = entry("vue", hoursAgo: 48), tooOld = entry("ancienne", hoursAgo: 24)
        let entries = [newest, seen, older, tooOld]
        XCTAssertTrue(NewVideos.fresh(entries, after: nil, now: now).isEmpty)
        XCTAssertTrue(NewVideos.fresh([older], after: older.published, now: now).isEmpty)
        XCTAssertEqual(NewVideos.fresh(entries, after: last, now: now), [older, newest])
    }

    @MainActor func testNewVideoChannelsScript() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.loadHTMLString("", baseURL: URL(string: "https://www.youtube.com/robots.txt"))
        while webView.isLoading { try await Task.sleep(for: .milliseconds(20)) }

        func run(_ data: [String: Any]) async throws -> Any? {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
            _ = try await webView.callAsyncJavaScript("""
            globalThis.fetch = async (path, options) => {
              if (path !== '/feed/channels' || options.credentials !== 'include') throw new Error('Demande inattendue');
              return { ok: true, text: async () => html };
            };
            """, arguments: ["html": "<script>var ytInitialData = \(json);</script>"], contentWorld: .defaultClient)
            return try await webView.callAsyncJavaScript(NewVideos.script, contentWorld: .defaultClient)
        }

        let icons = ["NOTIFICATIONS_ACTIVE", "NOTIFICATIONS_NONE", "NOTIFICATIONS_OFF"]
        func channel(_ id: String, selected: String) -> [String: Any] {
            let items = icons.map { icon in
                ["menuServiceItemRenderer": ["icon": ["iconType": icon], "isSelected": icon == selected]]
            }
            return ["channelRenderer": ["subscribeButton": ["subscribeButtonRenderer": [
                "channelId": id, "notificationPreferenceButton": ["notificationPreferenceButtonRenderer": ["menu": items]]
            ]]]]
        }
        let channels = try await run(["contents": [
            channel("UCToutes", selected: icons[0]),
            channel("UCPersonnalisees", selected: icons[1]),
            channel("UCAucune", selected: icons[2])
        ]]) as? [String]
        XCTAssertEqual(channels, ["UCToutes"])
        do {
            _ = try await run(["contents": []])
            XCTFail("Une page sans boutons ne doit pas vider la liste")
        } catch {
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            XCTAssertTrue(message?.contains("Page sans boutons") == true)
        }
    }

    @MainActor func testSetAndForgetNewVideoChannels() throws {
        let suite = "LucarneTests.NewVideos.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["UC1", "UC2"], forKey: "newVideosChannels")
        defaults.set(Date.now, forKey: "newVideosReadAt")
        defaults.set(["UC1": Date.now, "UC2": Date.now], forKey: "newVideosLatest")
        let videos = NewVideos(defaults: defaults)
        XCTAssertNil(videos.enabled)
        videos.enabled = false
        videos.set("UC3", on: true)
        videos.set("UC1", on: false)
        XCTAssertEqual(videos.channels, ["UC2", "UC3"])
        XCTAssertEqual(NewVideos(defaults: defaults).channels, videos.channels)
        XCTAssertNil(defaults.dictionary(forKey: "newVideosLatest")?["UC1"])
        XCTAssertNotNil(defaults.dictionary(forKey: "newVideosLatest")?["UC2"])
        XCTAssertNotNil(defaults.dictionary(forKey: "newVideosLatest")?["UC3"], "ses vidéos publiées avant la première vérification seraient perdues")

        videos.forget()
        XCTAssertTrue(videos.channels.isEmpty)
        XCTAssertTrue(NewVideos(defaults: defaults).channels.isEmpty)
        XCTAssertEqual(NewVideos(defaults: defaults).enabled, false)
        XCTAssertNil(defaults.object(forKey: "newVideosReadAt"))
        XCTAssertEqual(defaults.dictionary(forKey: "newVideosLatest")?.count, 0)
    }

    /// Au retour d'une vidéo, YouTube laisse son titre sur la page de résultats.
    @MainActor func testResultsTitleIsTheSearch() async throws {
        for (page, expected) in [("results?search_query=ma+recherche", "ma recherche"), ("watch?v=abc", "Une vidéo")] {
            let b = SiteBrowser()
            b.webView.loadHTMLString("<title>Une vidéo - YouTube</title>", baseURL: URL(string: "https://www.youtube.com/" + page))
            for _ in 0..<100 where b.title != expected { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(b.title, expected)
        }
    }

    /// Un retour à la ligne dans le champ (dictée, collage) cachait tout le texte.
    @MainActor func testSearchTextStaysVisible() async throws {
        var query = "", inside: Int? = 1
        let (w, field) = try await openSearch(NavigationStack {
            Text("").transformEnvironment(\.lineLimit) { inside = $0 }.searchField(Binding { query } set: { query = $0 })
        })
        defer { w.close() }
        try await typeLines(in: field)
        XCTAssertEqual(field.stringValue, " chat qui court")
        XCTAssertEqual(query, " chat qui court")
        XCTAssertNil(inside, "les textes de la fenêtre seraient coupés à une ligne")
    }

    /// L'écran à deux colonnes (connexion Google Cloud) : le champ tient sur une ligne, pas les textes de la page.
    @MainActor func testSearchTextStaysVisibleBesideSidebar() async throws {
        let library = Library(demo: true)
        let (w, field) = try await openSearch(MainView().environment(library))
        defer { w.close() }
        try await typeLines(in: field)
        XCTAssertEqual(field.stringValue, " chat qui court")

        func pages(_ v: NSView) -> [NSView] { (v as? NSScrollView)?.documentView.map { [$0] } ?? v.subviews.flatMap(pages) }
        let page = try XCTUnwrap(w.contentView.map(pages)?.first { !($0 is NSTableView) })
        let before = page.frame.height
        library.listing(.feed).error = String(repeating: "un texte assez long ", count: 40)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(page.frame.height - before, 60, "texte de la page coupé")
    }

    @MainActor private func openSearch(_ view: some View) async throws -> (NSWindow, NSSearchField) {
        let host = NSHostingController(rootView: view)
        host.sceneBridgingOptions = .all
        let w = NSWindow(contentViewController: host)
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 1000, height: 400))
        w.orderFront(nil)
        func search(_ v: NSView) -> NSSearchField? { v as? NSSearchField ?? v.subviews.lazy.compactMap(search).first }
        var found: NSSearchField?
        for _ in 0..<100 where found == nil {
            try await Task.sleep(for: .milliseconds(20))
            found = w.contentView?.superview.flatMap(search)
        }
        return (w, try XCTUnwrap(found))
    }

    @MainActor private func typeLines(in field: NSSearchField) async throws {
        field.window?.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        for part in ["\nchat", "\nqui court"] {
            editor.insertText(part, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(100))
        }
        field.window?.makeFirstResponder(nil)
    }

    /// Sans réaction du site, la page doit être chargée normalement.
    @MainActor func testNavigateReportsReaction() async throws {
        for (html, expected) in [("<p>", false), ("<ytd-app></ytd-app>", false),
                                 ("<ytd-app></ytd-app><script>document.querySelector('ytd-app').addEventListener('yt-navigate', e => { if (e.detail.endpoint.x) dispatchEvent(new Event('yt-navigate-start')) })</script>", true)] {
            let w = WKWebView()
            w.loadHTMLString(html, baseURL: URL(string: "https://exemple.fr"))
            while w.isLoading { try await Task.sleep(for: .milliseconds(20)) }
            let r = try await w.callAsyncJavaScript(SiteBrowser.navigate, arguments: ["endpoint": ["x": 1]], contentWorld: .page) as? Bool
            XCTAssertEqual(r, expected, html)
        }
    }

    /// Sans rootVe, YouTube change la page mais le lecteur garde la vidéo précédente.
    @MainActor func testOpeningVideoSwitchesPlayer() async throws {
        let b = SiteBrowser(), w = b.webView
        w.loadHTMLString("""
        <ytd-app></ytd-app><script>addEventListener('yt-navigate', e => { window.sent = e.detail.endpoint; dispatchEvent(new Event('yt-navigate-start')); })</script>
        """, baseURL: URL(string: "https://www.youtube.com/watch?v=ancienne"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        b.open(Hit(kind: .video, id: "nouvelle", title: "", detail: ""))
        var sent: [String: Any]?
        for _ in 0..<100 where sent == nil {
            try await Task.sleep(for: .milliseconds(20))
            sent = try await w.callAsyncJavaScript("return window.sent", contentWorld: .page) as? [String: Any]
        }
        XCTAssertEqual((sent?["watchEndpoint"] as? [String: Any])?["videoId"] as? String, "nouvelle")
        let web = (sent?["commandMetadata"] as? [String: Any])?["webCommandMetadata"] as? [String: Any]
        XCTAssertEqual(web?["rootVe"] as? Int, 3832)
    }

    func testUpdate() throws {
        func release(_ tag: String, url: String, digest: String = #""sha256:ab""#) throws -> Release {
            try JSONDecoder().decode(Release.self, from: Data(#"{"tag_name":"\#(tag)","assets":[{"name":"autre.zip","browser_download_url":"https://github.com/x","digest":null},{"name":"Lucarne.pkg","browser_download_url":"\#(url)","digest":\#(digest)}]}"#.utf8))
        }
        let good = "https://github.com/Lauvapp/Lucarne/releases/download/v1.10/Lucarne.pkg"
        let r = try release("v1.10", url: good)
        XCTAssertTrue(r.isNewer(than: "1.9"))
        XCTAssertFalse(r.isNewer(than: "1.10"))
        XCTAssertFalse(r.isNewer(than: "2.0"))
        XCTAssertEqual(r.installer(for: "Lucarne")?.sha256, "ab")
        XCTAssertNil(try release("v2", url: "https://exemple.fr/Lucarne.pkg").installer(for: "Lucarne"), "un fichier venu d'ailleurs est refusé")
        XCTAssertNil(try release("v2", url: good, digest: "null").installer(for: "Lucarne"), "sans empreinte, rien n'est installé")
        XCTAssertTrue(Updater.matches(Data("abc".utf8), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertFalse(Updater.matches(Data("abd".utf8), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertEqual(Updater.app, "Lucarne")
    }

    func testUpdateOncePerDay() {
        let now = Date.now
        XCTAssertTrue(Downloader.updateIsDue(last: nil, now: now))
        XCTAssertFalse(Downloader.updateIsDue(last: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(Downloader.updateIsDue(last: now.addingTimeInterval(-86_400), now: now))
    }

    /// L'identifiant vient d'une page web : rien d'autre qu'un identifiant de vidéo ne doit atteindre yt-dlp.
    @MainActor func testDownloadID() {
        let d = Downloader()
        for bad in ["", "--exec=ls", "abc", "aqz-KE-bpKQ&x=1", "../../../etc"] { d.open(bad); XCTAssertEqual(d.state, .idle, bad); XCTAssertFalse(d.shown) }
    }

    /// Changer de page ne doit pas réafficher un résultat déjà vu.
    @MainActor func testDownloadResultShownOnce() {
        let b = SiteBrowser()
        b.downloader.finish(.done(URL(fileURLWithPath: "/tmp/x.mp3")))
        XCTAssertTrue(b.downloader.shown)
        b.downloader.shown = false
        b.webView(b.webView, didFinish: nil)
        XCTAssertFalse(b.downloader.shown)
    }

    func testStartPage() {
        let d = UserDefaults.standard, old = d.string(forKey: "start")
        defer { d.set(old, forKey: "start") }
        d.removeObject(forKey: "start"); XCTAssertEqual(SiteSection.start, .home)
        d.set("history", forKey: "start"); XCTAssertEqual(SiteSection.start, .history)
        d.set("inconnu", forKey: "start"); XCTAssertEqual(SiteSection.start, .home)
    }

    @MainActor func testPictureInPicture() {
        let p = SiteBrowser().webView.configuration.preferences
        XCTAssertEqual(p.value(forKey: "allowsPictureInPictureMediaPlayback") as? Bool, true)
    }

    /// Une page qui n'a pas le focus ne doit pas le prendre au champ de recherche.
    @MainActor func testPageDoesNotStealFocus() async throws {
        let w = SiteBrowser().webView
        w.loadHTMLString("<button>Tout</button>", baseURL: URL(string: "https://www.youtube.com/results"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let active = try await w.evaluateJavaScript("document.querySelector('button').focus(); document.activeElement.tagName") as? String
        XCTAssertEqual(active, "BODY")
    }

    func testHiddenPages() {
        for (path, hidden) in [("/shorts/abc", true), ("/post/Ugkx", true), ("/@MrBeast/posts", true), ("/channel/UC1/community", true),
                               ("/", false), ("/@posts", false), ("/c/posts", false), ("/@MrBeast/videos", false), ("/watch?v=abc", false)] {
            XCTAssertEqual(SiteBrowser.isHidden(URL(string: "https://www.youtube.com" + path)), hidden, path)
        }
    }

    /// Les posts disparaissent avec leur bloc, pas les vidéos voisines.
    @MainActor func testPostsAreHidden() async throws {
        let w = SiteBrowser().webView
        w.loadHTMLString("""
        <ytd-shelf-renderer><ytd-post-renderer>p</ytd-post-renderer></ytd-shelf-renderer>
        <ytd-rich-section-renderer><ytd-rich-item-renderer><ytd-post-renderer>p</ytd-post-renderer></ytd-rich-item-renderer></ytd-rich-section-renderer>
        <ytd-backstage-post-thread-renderer>p</ytd-backstage-post-thread-renderer>
        <yt-tab-shape tab-title="Posts">p</yt-tab-shape>
        <ytd-shelf-renderer class="keep"><ytd-video-renderer>v</ytd-video-renderer></ytd-shelf-renderer>
        <ytd-rich-item-renderer class="keep">v</ytd-rich-item-renderer>
        <yt-tab-shape class="keep" tab-title="Vidéos">v</yt-tab-shape>
        """, baseURL: URL(string: "https://www.youtube.com/"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let wrong = try await w.evaluateJavaScript("""
        [...document.body.children].filter(e => (getComputedStyle(e).display === 'none') === e.matches('.keep')).map(e => e.outerHTML).join()
        """) as? String
        XCTAssertEqual(wrong, "")
    }

    /// Le vrai script, dans une fausse page YouTube.
    @MainActor func testTools() async throws {
        final class Sink: NSObject, WKScriptMessageHandler { func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {} }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.userContentController.addUserScript(WKUserScript(source: SiteBrowser.tools, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        c.userContentController.add(Sink(), contentWorld: .defaultClient, name: "lucarne")
        let w = WKWebView(frame: .init(x: 0, y: 0, width: 800, height: 600), configuration: c)
        w.loadHTMLString("<ytd-watch-flexy><div id=movie_player><video></video></div><div id=below></div></ytd-watch-flexy>",
                         baseURL: URL(string: "https://www.youtube.com/watch?v=abc"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let r = try await w.callAsyncJavaScript("""
        const v = document.querySelector('video'), out = {};
        place(); setRate(1.5);
        out.buttons = document.querySelectorAll('#below #lucarne-bar button').length; out.rate = v.playbackRate;
        out.pip = !!v.webkitSupportsPresentationMode?.('picture-in-picture');
        return out;
        """, contentWorld: .defaultClient) as? [String: Any]
        print("OUTILS", r ?? [:])
        let n = try XCTUnwrap(r as? [String: Double])
        XCTAssertGreaterThanOrEqual(n["buttons"] ?? 0, 6); XCTAssertEqual(n["rate"], 1.5)
    }

    /// La vraie barre, dans un faux lecteur de 800 px : un clic au milieu de la ligne raccourcie doit arriver au milieu pour YouTube.
    @MainActor func testPlayerBar() async throws {
        let w = SiteBrowser().webView
        w.frame = .init(x: 0, y: 0, width: 800, height: 600)
        w.loadHTMLString("""
        <div id=movie_player style="position:absolute;inset:0"><div class=ytp-chrome-bottom style="position:absolute;left:0;width:800px">
        <div class=ytp-progress-bar-container style="position:absolute;width:100%;height:6px"><div class=ytp-progress-bar style="height:6px"></div></div>
        <div class=ytp-chrome-controls style="display:flex"><div class=ytp-right-controls>
        <button class=ytp-autonav-toggle>a</button><button class=ytp-fullscreen-button>p</button></div></div></div></div>
        """, baseURL: URL(string: "https://www.youtube.com/watch?v=abc"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let r = try await w.callAsyncJavaScript("""
        await new Promise(f => setTimeout(f, 400));
        const bar = document.querySelector('.ytp-progress-bar'), box = bar.getBoundingClientRect(), out = {};
        for (const type of ['mousedown', 'mouseout']) {
          bar.addEventListener(type, e => { out[type] = e.clientX - box.x; });
          bar.dispatchEvent(new MouseEvent(type, { bubbles: true, clientX: box.x + box.width / 2 }));
        }
        document.body.addEventListener('mousedown', e => { out.outside = e.clientX; });
        document.dispatchEvent(new MouseEvent('mouseup'));
        document.body.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, clientX: 33 }));
        const shown = s => getComputedStyle(document.querySelector(s)).display === 'none' ? 0 : 1;
        out.width = box.width; out.extra = shown('.ytp-autonav-toggle'); out.full = shown('.ytp-fullscreen-button');
        out.tint = Number(document.documentElement.style.getPropertyValue('--lucarne-tint'));
        return out;
        """, contentWorld: .page) as? [String: Double]
        let n = try XCTUnwrap(r)
        XCTAssertEqual(n["width"] ?? 0, 800 - 120 - 202, accuracy: 1); XCTAssertEqual(n["mousedown"] ?? 0, 400, accuracy: 1)
        // YouTube lit aussi la position quand la souris sort d'un élément de la ligne : sans ça, un clic rapide tombe à côté.
        XCTAssertEqual(n["mouseout"] ?? 0, 400, accuracy: 1)
        XCTAssertEqual(n["outside"], 33); XCTAssertEqual(n["extra"], 0); XCTAssertEqual(n["full"], 1)
        XCTAssertEqual(n["tint"] ?? -1, UserDefaults.standard.double(forKey: "NSGlassTintAmount"), accuracy: 0.001)
    }

    /// La roue dentée ouvre un menu du Mac, lu dans un faux menu de YouTube : un choix du sous-menu doit cliquer sur la bonne ligne.
    @MainActor func testPlayerMenu() async throws {
        let w = SiteBrowser().webView
        w.frame = .init(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: w.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = w
        // macOS n'ouvre pas de menu dans une fenêtre absente de l'écran : celle-ci y est, transparente.
        window.isReleasedWhenClosed = false; window.alphaValue = 0; window.orderFrontRegardless()
        defer { window.close() }
        w.loadHTMLString("""
        <div id=movie_player style="position:absolute;inset:0"><div class=ytp-settings-menu style="display:none"></div>
        <div class=ytp-chrome-bottom style="position:absolute;left:0;width:800px"><button class=ytp-settings-button>r</button></div></div>
        <script>
        const menu = document.querySelector('.ytp-settings-menu'), gear = document.querySelector('.ytp-settings-button');
        window.picked = [];
        const row = (role, name, more = '') => `<div class=ytp-menuitem role=${role} ${more}><div class=ytp-menuitem-label>${name}</div></div>`;
        const main = () => { menu.innerHTML = '<div class=ytp-panel>' + row('menuitemcheckbox', 'Volume stable', 'aria-checked=true') + row('menuitem', 'Qualité', 'aria-haspopup=true') + '</div>';
          menu.querySelector('[aria-haspopup]').onclick = sub; };
        const sub = () => { menu.innerHTML = '<div class=ytp-panel><button class=ytp-panel-back-button></button>' + row('menuitemradio', '720p') + row('menuitemradio', '480p', 'aria-checked=true') + '</div>';
          menu.querySelector('button').onclick = main;
          menu.querySelectorAll('.ytp-menuitem').forEach(e => e.onclick = () => { picked.push(e.innerText); show(false); }); };
        const show = on => { menu.style.display = on ? 'block' : 'none'; gear.ariaExpanded = on; if (on) main(); };
        gear.onclick = () => show(!menu.offsetHeight);
        </script>
        """, baseURL: URL(string: "https://www.youtube.com/watch?v=abc"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        var seen: [String] = []
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            MainActor.assumeIsolated {
                guard let menu = n.object as? NSMenu, seen.isEmpty, let sub = menu.items.last?.submenu else { return }
                seen = (menu.items + sub.items).map { ($0.state == .on ? "✓" : "") + $0.title }
                // Trop tôt pendant l'ouverture : macOS ne refermerait pas le menu.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { sub.performActionForItem(at: 0); menu.cancelTrackingWithoutAnimation() }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let r = try await w.callAsyncJavaScript("""
        gear.click();
        await new Promise(f => setTimeout(f, 1500));
        return { picked, open: menu.offsetHeight, hidden: document.querySelector('#movie_player').hasAttribute('data-lucarne-menu') };
        """, contentWorld: .page) as? [String: Any]
        XCTAssertEqual(seen, ["✓Volume stable", "", "Qualité", "720p", "✓480p"])
        XCTAssertEqual(r?["picked"] as? [String], ["720p"]); XCTAssertEqual(r?["open"] as? Int, 0); XCTAssertEqual(r?["hidden"] as? Bool, false)
    }

    func testDownloadErrors() {
        let account = "sans compte"
        XCTAssertTrue(Downloader.explain("ERROR: [youtube] abc: Private video. Sign in if you've been granted access").contains(account))
        XCTAssertTrue(Downloader.explain("ERROR: [youtube] abc: This video is not available").contains(account))
        XCTAssertFalse(Downloader.explain("ERROR: [youtube] abc: Requested format is not available. Use --list-formats").contains(account))
        XCTAssertFalse(Downloader.explain("ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies").contains(account))
        XCTAssertNil(Downloader.step("LUC|none|nan%"))
    }

    /// Hors de YouTube et de Google, une page s'ouvre dans le navigateur, qui montre son adresse.
    func testGoogleHosts() {
        for h in ["youtube.com", "www.youtube.com", "consent.youtube.com", "accounts.google.com", "accounts.google.fr", "accounts.google.co.uk", "accounts.google.com.br"] {
            XCTAssertTrue(SiteBrowser.isGoogle(h), h)
        }
        for h in ["evilyoutube.com", "youtube.com.exemple.fr", "google.exemple.fr", "accounts-google.com", "google.xyz", "exemple.fr"] {
            XCTAssertFalse(SiteBrowser.isGoogle(h), h)
        }
        XCTAssertNil(Player.videoID(URL(string: "https://evilyoutube.com/watch?v=abc")))
    }

    /// Une page ne peut pas emmener l'app sur un autre site : l'adresse est montrée, et rien ne s'ouvre sans accord.
    @MainActor func testPageCannotLeaveYouTube() async throws {
        let b = SiteBrowser(), web = b.webView, launch = PageDialogs.launch
        var opened: [String] = []
        PageDialogs.launch = { opened.append($0.absoluteString) }
        defer { PageDialogs.launch = launch }
        XCTAssertFalse(web.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = web; window.orderFront(nil)
        defer { window.close() }
        web.loadHTMLString("<p>ok", baseURL: URL(string: "https://www.youtube.com/watch?v=abc"))
        while web.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        for (answer, expected) in [(NSApplication.ModalResponse.alertSecondButtonReturn, []), (.alertFirstButtonReturn, ["https://exemple.invalid/faux"])] {
            _ = try await web.evaluateJavaScript("location.href = 'https://exemple.invalid/faux'; 1")
            for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let shown = texts(try XCTUnwrap(sheet.contentView)).joined(separator: "\n")
            XCTAssertTrue(shown.contains("Ouvrir exemple.invalid dans "), shown)
            XCTAssertTrue(shown.contains("https://exemple.invalid/faux"), shown)
            XCTAssertEqual(opened, [], "rien ne s'ouvre avant la réponse")
            window.endSheet(sheet, returnCode: answer)
            for _ in 0..<50 where window.attachedSheet != nil || opened != expected { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(opened, expected)
        }
        XCTAssertEqual(web.url?.host(), "www.youtube.com")
        // Un Short demandé par une page est refusé sans toucher à la page en cours.
        _ = try await web.evaluateJavaScript("location.href = 'https://www.youtube.com/shorts/abc'; 1")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(web.url?.absoluteString, "https://www.youtube.com/watch?v=abc")
        XCTAssertNil(b.failure)
    }

    /// La vitesse gardée s'applique à chaque nouvelle vidéo, sans écraser un choix fait ensuite dans le menu de YouTube.
    @MainActor func testSavedRateRespectsYouTubeMenu() async throws {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.userContentController.addUserScript(WKUserScript(source: SiteBrowser.tools, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let w = WKWebView(frame: .zero, configuration: c)
        w.loadHTMLString("<div id=movie_player><video></video></div>", baseURL: URL(string: "https://www.youtube.com/watch?v=abc"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        let r = try await w.callAsyncJavaScript("""
        const v = document.querySelector('video'), p = document.querySelector('#movie_player'), out = [];
        const play = () => { v.dispatchEvent(new Event('playing')); out.push(v.playbackRate); };
        localStorage.setItem('lucarne-rate', 1.5);
        play();                                    // première lecture
        v.playbackRate = 1; play();                // 1× choisi chez YouTube, puis pause et reprise
        p.classList.add('ad-showing'); play();     // pub
        p.classList.remove('ad-showing'); play();  // retour à la vidéo
        v.playbackRate = 1; history.pushState({}, '', '/watch?v=def'); play();
        return out;
        """, contentWorld: .defaultClient) as? [Double]
        XCTAssertEqual(r, [1.5, 1, 1, 1.5, 1.5])
    }

    /// Le serpent caché : vidéo en pause, ← maintenue, puis ↑.
    @MainActor func testSnake() async throws {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.userContentController.addUserScript(WKUserScript(source: SiteBrowser.tools, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let w = WKWebView(frame: .init(x: 0, y: 0, width: 800, height: 600), configuration: c)
        w.loadHTMLString("<div id=movie_player style='width:640px;height:360px'><video></video></div><input>", baseURL: URL(string: "https://www.youtube.com/watch?v=abc"))
        while w.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        let r = try await w.callAsyncJavaScript("""
        const wrong = [], check = (what, ok) => { if (!ok) wrong.push(what); };
        const player = document.querySelector('#movie_player'), field = document.querySelector('input');
        let seen = [], paused = true, time = 42;
        const v = document.querySelector('video');
        Object.defineProperty(v, 'paused', { get: () => paused });
        Object.defineProperty(v, 'currentTime', { get: () => time, set: t => { time = t; } });
        // YouTube : ← recule de 5 secondes.
        document.addEventListener('keydown', e => { seen.push(e.key); if (e.key === 'ArrowLeft') time -= 5; });
        const key = (k, on = document.body, type = 'keydown') => on.dispatchEvent(new KeyboardEvent(type, { key: k, bubbles: true, cancelable: true }));
        const shown = () => !!document.querySelector('#lucarne-snake');
        const launch = on => { key('ArrowLeft', on); key('ArrowUp', on); key('ArrowLeft', on, 'keyup'); };
        const at = (body, dir, food = [0, 0]) => { clearInterval(snake.timer); Object.assign(snake, { body, dir, food, turns: [] }); };

        key('ArrowUp'); check('↑ seule', !shown());
        key('ArrowLeft'); key('ArrowLeft', document.body, 'keyup'); key('ArrowUp'); check('← relâchée', !shown());
        paused = false; launch(); check('pendant la lecture', !shown()); paused = true;
        player.classList.add('ad-showing'); launch(); check('pendant une pub', !shown()); player.classList.remove('ad-showing');
        launch(field); check('en écrivant', !shown());

        time = 42; seen = []; launch();
        check('lancement', shown()); check('position gardée', time === 42); check('volume', !seen.includes('ArrowUp'));
        seen = []; key('ArrowRight'); check('flèches gardées', seen.length === 0);

        at([[31, 5], [30, 5]], arrows.ArrowRight); stepSnake(); check('bord traversé', String(snake.body) === '0,5,31,5');
        key('ArrowLeft'); stepSnake(); check('demi-tour refusé', String(snake.body[0]) === '1,5');
        at([[5, 5], [4, 5]], arrows.ArrowRight, [6, 5]); stepSnake();
        check('pomme', snake.score === 1 && snake.body.length === 3 && !snake.body.some(p => String(p) === String(snake.food)));
        at([[5, 5], [5, 6], [6, 6], [6, 5], [6, 4]], arrows.ArrowRight); stepSnake(); check('morsure', snake.over);
        key('Enter'); check('rejouer', !snake.over && snake.score === 0);
        key('Escape'); check('Échap', !shown());
        launch(); v.dispatchEvent(new Event('play')); check('lecture', !shown());
        launch(); document.dispatchEvent(new Event('yt-navigate-finish')); check('changement de page', !shown());
        return wrong.join(', ');
        """, contentWorld: .defaultClient) as? String
        XCTAssertEqual(r, "")
    }

    /// Sans ces fenêtres, « Réinitialiser », l'envoi d'un segment et l'export ne font rien dans SponsorBlock.
    @MainActor func testPageDialogs() async throws {
        XCTAssertTrue(SiteBrowser().webView.uiDelegate is PageDialogs)
        let d = PageDialogs(), sponsorBlock = SponsorBlock(), w = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 300))
        XCTAssertTrue(d.responds(to: Selector(("webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:"))))
        w.uiDelegate = d; w.navigationDelegate = sponsorBlock
        let window = NSWindow(contentRect: w.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = w; window.orderFront(nil)
        defer { window.close() }
        w.loadHTMLString("<p>", baseURL: nil)
        while w.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        for (answer, expected) in [(NSApplication.ModalResponse.alertFirstButtonReturn, true), (.alertSecondButtonReturn, false)] {
            async let r = w.callAsyncJavaScript("return confirm('Sûr ?')", contentWorld: .page) as? Bool
            for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
            window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: answer)
            let got = try await r
            XCTAssertEqual(got, expected)
        }
        _ = try await w.evaluateJavaScript("const a = document.createElement('a'); a.href = 'data:text/json,{}'; a.download = 'reglages.json'; document.body.append(a); a.click(); 1")
        var panel: NSSavePanel?
        for _ in 0..<200 where panel == nil {
            try await Task.sleep(for: .milliseconds(20))
            panel = NSApp.windows.lazy.compactMap { $0 as? NSSavePanel }.first { $0.isVisible }
        }
        XCTAssertEqual(try XCTUnwrap(panel).nameFieldStringValue, "reglages.json")
        panel?.cancel(nil)
    }
}

/// Répond à la place de l'API de YouTube.
private final class FakeAPI: URLProtocol {
    nonisolated(unsafe) static var answer: (URLRequest) -> (Int, String) = { _ in (200, "{}") }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "www.googleapis.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.answer(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
