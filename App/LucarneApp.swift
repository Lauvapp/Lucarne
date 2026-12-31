import AuthenticationServices
import SwiftUI
import UserNotifications

@main
struct LucarneApp: App {
    @State private var library = Library()
    @State private var updater = Updater()

    init() { UNUserNotificationCenter.current().delegate = NewVideos.shared }

    var body: some Scene {
        Window("Lucarne", id: "main") {
            VStack(spacing: 0) {
                Group {
                if library.usesAPI { MainView() }
                else if let browser = library.browser { SiteMainView(browser: browser) }
                else if library.checkedSite { WelcomeView() }
                else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
                UpdateBanner(updater: updater, blocked: library.browser?.downloader.isRunning == true)
            }
            .environment(library)
            .task { await library.restoreSite() }
            .task { await Downloader.keepToolUpdated() }
            .task { await updater.run() }
            .tint(.brand)
            .frame(minWidth: 760, minHeight: 500)
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandMenu("Aller") {
                if let browser = library.browser, !library.usesAPI {
                    ForEach(Array(SiteSection.allCases.enumerated()), id: \.element) { i, section in
                        Button(section.title) { browser.open(section) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                    }
                } else {
                    Button("Abonnements") { library.place = .feed; library.path = [] }.keyboardShortcut("1")
                    Button("Playlists") { library.place = .playlists; library.path = [] }.keyboardShortcut("2")
                    Button("J'aime") { library.place = .liked; library.path = [] }.keyboardShortcut("3")
                }
                Button("Rechercher") { library.searchRequests += 1 }.keyboardShortcut("f").disabled(!library.isReady)
                Divider()
                Button("Retour") {
                    if library.usesAPI { _ = library.path.popLast() } else { library.browser?.back() }
                }
                .keyboardShortcut("[")
                .disabled(library.usesAPI ? library.path.isEmpty : library.browser?.canGoBack != true)
                Button("Actualiser") { Task { await library.refresh() } }.keyboardShortcut("r").disabled(!library.isReady)
            }
            CommandGroup(after: .appSettings) {
                Button("Réglages de SponsorBlock…") { library.browser?.openSponsorSettings() }.disabled(library.usesAPI || library.browser == nil || SponsorBlock.archive == nil)
                Button("Se déconnecter de YouTube") { Task { await library.signOut() } }.disabled(!library.account.isSignedIn && library.browser == nil)
            }
        }
        Settings { SettingsView().environment(library).tint(.brand) }
    }
}

struct SettingsView: View {
    @Environment(Library.self) private var library
    @AppStorage("start") private var start = SiteSection.home
    @AppStorage("splitScroll") private var splitScroll = true
    @AppStorage("showTools") private var showTools = true

    var body: some View {
        Form {
            Section("Général") {
                Picker("Page au démarrage", selection: $start) {
                    ForEach(SiteSection.allCases) { Text($0.title).tag($0) }
                }
                NewVideosToggle(detail: "Pour les chaînes dont la cloche est sur « Toutes ». Lucarne doit être ouverte.")
                LabeledContent("Version", value: Updater.current)
            }
            Section("Page d'une vidéo") {
                Toggle(isOn: $splitScroll) {
                    Text("Garder la vidéo en place")
                    Text("Les suggestions défilent à part.")
                }
                Toggle(isOn: $showTools) {
                    Text("Afficher la barre d'outils")
                    Text("Vitesse, boucle, mini-lecteur, capture et téléchargement, sous la vidéo.")
                }
                LabeledContent("Passage des sponsors") {
                    if SponsorBlock.archive == nil { Text("SponsorBlock n'est pas installé") }
                    else { Button("Réglages de SponsorBlock…") { library.browser?.openSponsorSettings() } }
                }
            }
            Section("Compte") {
                LabeledContent("YouTube") {
                    Button("Se déconnecter") { Task { await library.signOut() } }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(library.browser == nil || library.usesAPI)
        .onChange(of: splitScroll) { library.browser?.applySettings() }
        .onChange(of: showTools) { library.browser?.applySettings() }
    }
}

struct WelcomeView: View {
    @Environment(Library.self) private var library
    @State private var clientID = Account.clientID
    @State private var error: String?
    @State private var busy = false
    @State private var showLogin = false

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            Text("Bienvenue dans Lucarne").font(.largeTitle.bold())
            Text("Tes abonnements YouTube, sans les Shorts.").foregroundStyle(.secondary)
            Button { showLogin = true } label: { Text("Se connecter à YouTube").frame(minWidth: 200) }
                .buttonStyle(.borderedProminent).controlSize(.large)
            DisclosureGroup("Autre méthode : Google Cloud") {
                VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Identifiant client Google").font(.headline)
                    TextField("Identifiant client Google", text: $clientID, prompt: Text("….apps.googleusercontent.com"))
                        .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(signIn)
                    Text("À créer une seule fois dans Google Cloud : le fichier README.md explique comment.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(width: 420)
                Button(action: signIn) { Text(busy ? "Connexion en cours…" : "Se connecter avec Google").frame(minWidth: 200) }
                    .controlSize(.large).disabled(busy || clientID.isEmpty)
                }
                .padding(.top, 10)
            }
            .frame(width: 440)
            if let error { Text(error).foregroundStyle(.red).frame(maxWidth: 420).multilineTextAlignment(.center) }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showLogin) { SiteLoginSheet { Task { await library.restoreSite() } } }
    }

    private func signIn() {
        guard !busy else { return }
        clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        Account.clientID = clientID
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await library.account.signIn() }
            catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {}
            catch { self.error = Library.text(error) }
        }
    }
}
