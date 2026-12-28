import AppKit
import WebKit

/// Les messages, confirmations, choix de fichier et liens d'une page. Sans eux, WebKit répond « non » à tout :
/// SponsorBlock ne pourrait ni envoyer un segment, ni réinitialiser ou importer ses réglages.
@MainActor
class PageDialogs: NSObject, WKUIDelegate {
    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async {
        _ = await ask(m, in: w, buttons: ["OK"])
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async -> Bool {
        await ask(m, in: w, buttons: ["OK", "Annuler"]) == .alertFirstButtonReturn
    }

    func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = p.allowsMultipleSelection
        panel.canChooseDirectories = p.allowsDirectories
        let answer = if let window = w.window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? panel.urls : nil
    }

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = a.request.url { Self.open(url, over: w.window) }
        return nil
    }

    /// Remplacé dans les tests, qui ne doivent rien ouvrir.
    static var launch: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private static var asking = false

    /// Quitte l'app pour un autre site, après avoir montré lequel. Une seule question à la fois : une page ne peut pas les empiler.
    static func open(_ url: URL, over window: NSWindow? = nil) {
        if url.scheme == "mailto" { launch(url); return }
        guard !asking, ["http", "https"].contains(url.scheme), let host = url.host() else { return }
        let browser = NSWorkspace.shared.urlForApplication(toOpen: url)?.deletingPathExtension().lastPathComponent ?? "ton navigateur"
        let address = url.absoluteString
        asking = true
        Task {
            defer { asking = false }
            let answer = await ask("Ouvrir \(host) dans \(browser) ?", "Ce lien quitte Lucarne. Adresse complète :\n" + address.prefix(300) + (address.count > 300 ? "…" : ""),
                                   buttons: ["Ouvrir", "Annuler"], over: window ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain })
            if answer == .alertFirstButtonReturn { launch(url) }
        }
    }

    private func ask(_ message: String, in w: WKWebView, buttons: [String]) async -> NSApplication.ModalResponse {
        // Le nom du site, pour ne pas confondre son message avec un message de l'app.
        await Self.ask(w.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Message de la page", message, buttons: buttons, over: w.window)
    }

    private static func ask(_ title: String, _ text: String, buttons: [String], over window: NSWindow?) async -> NSApplication.ModalResponse {
        guard let window else { return .cancel }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        return await a.beginSheetModal(for: window)
    }
}
