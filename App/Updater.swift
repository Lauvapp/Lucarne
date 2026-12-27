import CryptoKit
import SwiftUI

/// Une version publiée sur GitHub.
struct Release: Decodable, Equatable {
    struct Asset: Decodable, Equatable { let name: String, browser_download_url: URL, digest: String? }
    let tag_name: String, assets: [Asset]
    var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }

    func isNewer(than current: String) -> Bool { version.compare(current, options: .numeric) == .orderedDescending }

    /// L'installateur de l'app, seulement s'il vient de son dépôt et que GitHub en donne l'empreinte.
    func installer(for app: String) -> (url: URL, sha256: String)? {
        guard let a = assets.first(where: { $0.name == app + ".pkg" }), let digest = a.digest, digest.hasPrefix("sha256:"),
              a.browser_download_url.absoluteString.hasPrefix("https://github.com/Lauvapp/\(app)/releases/download/") else { return nil }
        return (a.browser_download_url, String(digest.dropFirst(7)))
    }
}

/// Cherche une nouvelle version au lancement puis chaque jour. L'installation passe par l'installateur du Mac, qui demande le mot de passe.
/// Ce fichier est le même dans Lucarne et dans Comptoir.
@MainActor @Observable
final class Updater {
    private(set) var available: Release?
    private(set) var busy = false
    private(set) var failure: String?
    static let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String ?? ""
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    func run() async {
        guard !CommandLine.arguments.contains("--demo"), ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        while !Task.isCancelled {
            await check()
            try? await Task.sleep(for: .seconds(86_400))
        }
    }

    /// Sans réseau, rien ne s'affiche : la recherche recommencera.
    private func check() async {
        let url = URL(string: "https://api.github.com/repos/Lauvapp/\(Self.app)/releases/latest")!
        guard !busy, let (data, _) = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(Release.self, from: data), r.isNewer(than: Self.current), r.installer(for: Self.app) != nil else { return }
        available = r
    }

    func later() { available = nil; failure = nil }

    func install() async {
        guard !busy, let r = available, let file = r.installer(for: Self.app) else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            let (data, _) = try await URLSession.shared.data(from: file.url)
            guard Self.matches(data, file.sha256) else { failure = "Le fichier reçu est abîmé. Réessaie."; return }
            let pkg = FileManager.default.temporaryDirectory.appending(path: "\(Self.app)-\(r.version).pkg")
            try data.write(to: pkg, options: .atomic)
            _ = try await NSWorkspace.shared.open(pkg, configuration: .init())
            // L'installateur remplace l'app : elle ne doit plus tourner.
            NSApp.terminate(nil)
        } catch { failure = error.localizedDescription }
    }

    nonisolated static func matches(_ data: Data, _ sha256: String) -> Bool {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256.lowercased()
    }
}

/// Bandeau en bas de la fenêtre quand une nouvelle version existe.
struct UpdateBanner: View {
    let updater: Updater
    /// Une tâche que la fermeture de l'app interromprait.
    var blocked = false

    var body: some View {
        if let r = updater.available {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint).accessibilityHidden(true)
                    Text(updater.failure ?? (blocked ? "\(Updater.app) \(r.version) est disponible. Installation possible après le téléchargement en cours."
                                                     : "\(Updater.app) \(r.version) est disponible. L'app va se fermer pour s'installer."))
                    Spacer()
                    Button("Plus tard") { updater.later() }.disabled(updater.busy)
                    Button(updater.busy ? "Téléchargement…" : "Installer") { Task { await updater.install() } }
                        .buttonStyle(.borderedProminent).disabled(updater.busy || blocked)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(.bar)
        }
    }
}
