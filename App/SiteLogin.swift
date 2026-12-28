import SwiftUI
import WebKit

/// Session ouverte sur youtube.com dans l'app. Ses cookies restent dans le stockage web de Lucarne, que le lecteur partage.
@MainActor enum SiteSession {
    /// YouTube ne pose ce cookie qu'une fois connecté. Seule sa présence est vérifiée, jamais sa valeur.
    static func isSignedIn() async -> Bool {
        await WKWebsiteDataStore.default().httpCookieStore.allCookies().contains {
            $0.name == "LOGIN_INFO" && ($0.domain == "youtube.com" || $0.domain.hasSuffix(".youtube.com"))
        }
    }

    /// Efface seulement les données web de Lucarne, pas celles de Safari.
    static func signOut() async {
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

struct SiteLoginSheet: View {
    let onSuccess: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var host = "accounts.google.com"
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                // L'adresse réelle, pour savoir à qui on donne son mot de passe.
                Label(host, systemImage: "lock.fill").font(.headline)
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            if let failure { Text(failure).foregroundStyle(.red).padding(8) }
            SiteLoginWeb(host: $host, failure: $failure) { onSuccess(); dismiss() }
        }
        .frame(width: 560, height: 680)
    }
}

private struct SiteLoginWeb: NSViewRepresentable {
    @Binding var host: String
    @Binding var failure: String?
    let onSuccess: () -> Void

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: SiteLoginWeb
        private var done = false
        private var reissued: URL?
        init(_ p: SiteLoginWeb) { parent = p }

        /// macOS confie les liens youtube.com à l'app web « YouTube » de Safari si elle existe, ce qui coupe la connexion.
        /// Un chargement demandé par l'app elle-même y échappe : on relance donc ces pages nous-mêmes.
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard a.targetFrame?.isMainFrame == true, a.request.httpMethod == "GET", let url = a.request.url,
                  let host = url.host(), SiteBrowser.isYouTube(host), url != reissued else { return .allow }
            reissued = url
            let request = a.request
            Task { w.load(request) }
            return .cancel
        }
        func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let e = error as NSError
            // Annulations volontaires, comme ci-dessus.
            if (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
            parent.failure = error.localizedDescription
        }
        func webView(_ w: WKWebView, didCommit navigation: WKNavigation!) {
            parent.host = w.url?.host() ?? ""
            parent.failure = nil
        }
        func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
            guard w.url?.host() == "www.youtube.com" else { return }
            Task {
                guard await SiteSession.isSignedIn(), !done else { return }
                done = true
                parent.onSuccess()
            }
        }
        func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            w.load(a.request)
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        let w = WKWebView(frame: .zero, configuration: c)
        w.navigationDelegate = context.coordinator
        w.uiDelegate = context.coordinator
        var u = URLComponents(string: "https://accounts.google.com/ServiceLogin")!
        u.queryItems = [.init(name: "service", value: "youtube"), .init(name: "hl", value: "fr"),
                        .init(name: "continue", value: "https://www.youtube.com/signin?action_handle_signin=true&app=desktop&next=%2F")]
        w.load(URLRequest(url: u.url!))
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) { context.coordinator.parent = self }
}
