import AppKit
import WebKit

/// La vraie extension SponsorBlock pour Safari, telle que publiée par son auteur (GPL-3.0) :
/// https://github.com/ajayyy/SponsorBlock/releases. Pour la mettre à jour, remplacer SponsorBlockExtension.zip.
@MainActor
final class SponsorBlock: NSObject, WKWebExtensionControllerDelegate, WKNavigationDelegate, WKDownloadDelegate {
    /// Dans l'app si elle est compilée avec Xcode ; à part, et seulement si la case est cochée, avec l'installateur.
    static let archive: URL? = Bundle.main.url(forResource: "SponsorBlockExtension", withExtension: "zip") ?? {
        let file = URL(fileURLWithPath: "/Library/Application Support/Lucarne/SponsorBlockExtension.zip")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }()

    // Identifiants fixes : macOS y range les réglages de l'extension.
    let controller = WKWebExtensionController(configuration: .init(identifier: UUID(uuidString: "6C756361-726E-4365-8000-53706F6E736F")!))
    private var context: WKWebExtensionContext?
    private var window: PageWindow?
    private var settings: NSWindow?
    private let dialogs = PageDialogs()

    func load(in webView: WKWebView) async throws {
        guard let archive = Self.archive else { return }
        controller.delegate = self
        let ext = try await WKWebExtension(resourceBaseURL: archive)
        let context = WKWebExtensionContext(for: ext)
        context.uniqueIdentifier = "sponsorblock"
        for p in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: p) }
        for m in ext.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: m) }
        let page = PageWindow(tab: PageTab(webView: webView))
        page.tab.window = page
        window = page
        controller.didOpenWindow(page)
        controller.didFocusWindow(page)
        try controller.load(context)
        self.context = context
    }

    func unload() {
        settings?.close()
        if let context { try? controller.unload(context) }
        context = nil
    }

    func openSettings() {
        if let url = context?.optionsPageURL { show(url) }
    }

    private func show(_ url: URL) {
        guard let configuration = context?.webViewConfiguration else { return }
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.uiDelegate = dialogs
        web.navigationDelegate = self
        let w = settings ?? NSWindow(contentRect: .init(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                     backing: .buffered, defer: true)
        if settings == nil { w.isReleasedWhenClosed = false; w.title = "Réglages de SponsorBlock"; w.center() }
        settings = w
        w.contentView = web
        web.load(URLRequest(url: url))
        w.makeKeyAndOrderFront(nil)
    }

    // Page des réglages : l'export est un téléchargement, et les sites s'ouvrent dans le navigateur.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        if a.shouldPerformDownload { return .download }
        if a.navigationType == .linkActivated, let url = a.request.url, ["http", "https"].contains(url.scheme) { PageDialogs.open(url, over: w.window); return .cancel }
        return .allow
    }
    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func download(_ d: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        // Le remplacement est déjà confirmé par le panneau ; WebKit refuse d'écrire sur un fichier existant.
        // À la corbeille, car l'export peut encore échouer.
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        return url
    }
    func download(_ d: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if (error as NSError).code != NSURLErrorCancelled { NSAlert(error: error).runModal() }
    }

    func webExtensionController(_ c: WKWebExtensionController, openWindowsFor x: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        window.map { [$0] } ?? []
    }

    func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor x: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }

    /// L'extension demande un onglet : ses réglages s'ouvrent dans une fenêtre, les sites dans le navigateur.
    /// Sa page d'accueil, qu'elle ouvre d'elle-même à l'installation, est ignorée.
    func webExtensionController(_ c: WKWebExtensionController, openNewTabUsing t: WKWebExtension.TabConfiguration,
                                for x: WKWebExtensionContext) async throws -> (any WKWebExtensionTab)? {
        guard let url = t.url else { return nil }
        if ["http", "https"].contains(url.scheme) { PageDialogs.open(url) }
        else if url.path().contains("/options/") { show(url) }
        return nil
    }

    func webExtensionController(_ c: WKWebExtensionController, openOptionsPageFor x: WKWebExtensionContext) async throws { openSettings() }
}

@MainActor private final class PageTab: NSObject, WKWebExtensionTab {
    let webView: WKWebView
    weak var window: PageWindow?
    init(webView: WKWebView) { self.webView = webView }
    func webView(for c: WKWebExtensionContext) -> WKWebView? { webView }
    func window(for c: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }
    func isSelected(for c: WKWebExtensionContext) -> Bool { true }
}

@MainActor private final class PageWindow: NSObject, WKWebExtensionWindow {
    let tab: PageTab
    init(tab: PageTab) { self.tab = tab }
    func tabs(for c: WKWebExtensionContext) -> [any WKWebExtensionTab] { [tab] }
    func activeTab(for c: WKWebExtensionContext) -> (any WKWebExtensionTab)? { tab }
}
