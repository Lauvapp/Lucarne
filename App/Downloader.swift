import Observation
import SwiftUI

/// Télécharge une vidéo avec yt-dlp, installé par Homebrew (`brew install yt-dlp ffmpeg`). Une à la fois.
@MainActor @Observable
final class Downloader {
    struct Quality: Hashable, Identifiable {
        let height: Int, label: String
        var id: Int { height }
    }
    struct Info: Equatable { let id, title: String; let qualities: [Quality] }
    enum Choice: Hashable { case video(height: Int, label: String), audio(kbps: Int?) }
    enum State: Equatable { case idle, reading, ready(Info), running(String, String), done(URL), failed(String) }
    struct Failure: LocalizedError { let errorDescription: String? }

    private(set) var state = State.idle { didSet { changed() } }
    var isRunning: Bool { if case .running = state { true } else { false } }
    var shown = false
    /// Appelé à chaque étape, pour mettre à jour le bouton de la page.
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var job: Task<Void, Never>?

    nonisolated static let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    nonisolated private static let tool = URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp")

    nonisolated static func updateIsDue(last: Date?, now: Date = .now) -> Bool {
        last.map { now.timeIntervalSince($0) >= 86_400 } ?? true
    }

    /// Met yt-dlp à jour avec Homebrew, une fois par jour. En cas d'échec (hors ligne…), nouvel essai une heure plus tard.
    static func keepToolUpdated() async {
        // Les tests ouvrent l'app : ils ne doivent rien installer.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let key = "toolUpdated", brew = "/opt/homebrew/bin/brew"
        while !Task.isCancelled {
            if updateIsDue(last: UserDefaults.standard.object(forKey: key) as? Date),
               [brew, tool.path].allSatisfy(FileManager.default.isExecutableFile) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: brew)
                p.arguments = ["upgrade", "yt-dlp"]
                // L'ancienne version reste en place, pour ne pas couper un téléchargement en cours.
                p.environment = ["HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOMEBREW_NO_INSTALL_CLEANUP": "1"]
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                if (try? p.run()) != nil {
                    await Task.detached { p.waitUntilExit() }.value
                    if p.terminationStatus == 0 { UserDefaults.standard.set(Date.now, forKey: key) }
                }
            }
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    /// Texte du bouton sous la vidéo.
    var label: String { if case .running(_, let step) = state { step } else { "Télécharger" } }

    /// Ouvre la fenêtre ; si un téléchargement est en cours, elle le montre.
    func open(_ id: String) {
        guard id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return }
        shown = true
        if case .running = state { return }
        cancel()
        state = .reading
        job = Task {
            do {
                var json = ""
                // Des avertissements peuvent précéder la réponse.
                try await run(["-J"], id) { if $0.hasPrefix("{") { json = $0 } }
                state = .ready(try Self.info(Data(json.utf8)))
            } catch { fail(error) }
        }
    }

    func start(_ info: Info, _ choice: Choice) {
        state = .running(info.title, "Préparation…")
        job = Task {
            // Les morceaux restent à part : Téléchargements ne reçoit que le fichier fini.
            let temp = FileManager.default.temporaryDirectory.appending(path: "lucarne-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                var file: String?
                try await run(Self.arguments(choice, temp: temp), info.id) { line in
                    if line.hasPrefix("LUCOK|") { file = String(line.dropFirst(6)) }
                    else if let step = Self.step(line), self.label != step { self.state = .running(info.title, step) }
                }
                guard let file, FileManager.default.fileExists(atPath: file) else { throw Failure(errorDescription: "Le fichier n'a pas été créé.") }
                finish(.done(URL(fileURLWithPath: file)))
            } catch { fail(error) }
        }
    }

    func cancel() {
        job?.cancel()
        process?.terminate()
        process = nil
        state = .idle
    }

    private func fail(_ error: Error) {
        if !Task.isCancelled { finish(.failed(error.localizedDescription)) }
    }

    /// Le résultat s'affiche une seule fois, au moment où il arrive.
    func finish(_ result: State) {
        state = result
        shown = true
    }

    /// Lance yt-dlp et donne ses lignes une à une.
    private func run(_ arguments: [String], _ id: String, line: (String) -> Void) async throws {
        guard FileManager.default.isExecutableFile(atPath: Self.tool.path) else {
            throw Failure(errorDescription: "Il manque yt-dlp. Dans le Terminal : brew install yt-dlp ffmpeg")
        }
        let p = Process(), out = Pipe()
        p.executableURL = Self.tool
        p.arguments = ["--ignore-config", "--no-playlist", "--no-warnings"] + arguments + ["--", "https://www.youtube.com/watch?v=" + id]
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "LANG": "fr_FR.UTF-8"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = out
        try p.run()
        process = p
        // L'app peut quitter pendant un téléchargement : il ne doit pas continuer sans elle.
        let quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in p.terminate() }
        defer { NotificationCenter.default.removeObserver(quit) }
        var problem: String?
        for try await l in out.fileHandleForReading.bytes.lines {
            if l.hasPrefix("ERROR:") { problem = l } else { line(l) }
        }
        // La sortie est fermée : le programme se termine.
        await Task.detached { p.waitUntilExit() }.value
        try Task.checkCancellation()
        if process === p { process = nil }
        if p.terminationStatus != 0 { throw Failure(errorDescription: Self.explain(problem ?? "")) }
    }

    nonisolated static func explain(_ e: String) -> String {
        if e.contains("not a bot") { return "YouTube refuse les téléchargements pour le moment. Réessaie plus tard." }
        if e.contains("Private video") || e.contains("members-only") || e.contains("Sign in") || (e.contains("not available") && !e.contains("format is not available")) {
            return "Cette vidéo n'est pas accessible sans compte (privée, réservée ou limitée)."
        }
        let detail = e.replacingOccurrences(of: #"^ERROR:\s*(\[[^\]]*\]\s*)?"#, with: "", options: .regularExpression)
        return "Le téléchargement a échoué. Si ça se répète, mets yt-dlp à jour : brew upgrade yt-dlp\n\n" + detail.prefix(300)
    }

    nonisolated static func info(_ json: Data) throws -> Info {
        struct Format: Decodable { let height: Int?; let vcodec: String?; let format_note: String? }
        struct Video: Decodable { let id, title: String; let live_status: String?; let formats: [Format]? }
        let v = try JSONDecoder().decode(Video.self, from: json)
        if ["is_live", "is_upcoming"].contains(v.live_status) { throw Failure(errorDescription: "Un direct ne peut être téléchargé qu'une fois terminé.") }
        var labels: [Int: String] = [:]
        for f in v.formats ?? [] {
            guard let h = f.height, let c = f.vcodec, c != "none" else { continue }
            // « 1080p60 » -> « 1080p » ; une vidéo verticale garde ainsi le nom que lui donne YouTube.
            let note = f.format_note?.firstMatch(of: /^\d+p/).map { String($0.output) }
            labels[h] = note ?? labels[h] ?? "\(h)p"
        }
        return Info(id: v.id, title: v.title, qualities: labels.sorted { $0.key > $1.key }.map { Quality(height: $0.key, label: $0.value) })
    }

    nonisolated static func arguments(_ choice: Choice, temp: URL) -> [String] {
        let name: String, specific: [String]
        switch choice {
        case .video(let h, let label):
            name = label
            // H.264 et AAC d'abord, lus partout ; au-delà de 1080p, YouTube n'a que l'AV1 et le VP9.
            let v = "bv[height=\(h)]", a = "+ba[acodec^=mp4a]"
            specific = ["-f", "\(v)[vcodec^=avc1]\(a)/\(v)[vcodec^=av01]\(a)/\(v)+ba/b[height=\(h)]", "--merge-output-format", "mp4", "--remux-video", "mp4"]
        case .audio(let kbps):
            name = "MP3"
            specific = ["-f", "ba/b", "-x", "--audio-format", "mp3", "--audio-quality", kbps.map { "\($0)K" } ?? "0"]
        }
        let suffix = if case .audio(let k?) = choice { "\(name) \(k)" } else { name }
        return specific + ["-P", "home:" + folder.path, "-P", "temp:" + temp.path, "-o", "%(title).150B (\(suffix)) [%(id)s].%(ext)s",
                           "--newline", "--progress", "--progress-template", "download:LUC|%(info.vcodec)s|%(progress._percent_str)s",
                           "--progress-template", "postprocess:LUCPP", "--print", "after_move:LUCOK|%(filepath)s"]
    }

    /// « LUC|avc1…|  45.3% » -> « Vidéo 45 % »
    nonisolated static func step(_ line: String) -> String? {
        if line.hasPrefix("LUCPP") { return "Finalisation…" }
        let f = line.split(separator: "|")
        guard f.count == 3, f[0] == "LUC", let p = Double(f[2].trimmingCharacters(in: .whitespaces).dropLast()), p.isFinite else { return nil }
        return "\(f[1] == "none" ? "Audio" : "Vidéo") \(Int(p)) %"
    }
}

struct DownloadSheet: View {
    let downloader: Downloader
    @State private var audio = false
    @State private var height: Int?
    @State private var kbps: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch downloader.state {
            case .idle: EmptyView()
            case .reading:
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Recherche des qualités disponibles…") }
                buttons { close("Annuler", cancels: true) }
            case .ready(let info):
                Text(info.title).font(.headline).lineLimit(2)
                Picker("Format", selection: $audio) {
                    Text("Vidéo (MP4)").tag(false)
                    Text("Audio seul (MP3)").tag(true)
                }
                .pickerStyle(.segmented)
                if audio {
                    Picker("Qualité", selection: $kbps) {
                        Text("Meilleure").tag(Int?.none)
                        ForEach([192, 128], id: \.self) { Text("\($0) kbit/s").tag(Int?.some($0)) }
                    }
                } else {
                    Picker("Qualité", selection: $height) {
                        ForEach(info.qualities) { q in
                            Text(q == info.qualities.first ? "Meilleure (\(q.label))" : q.label).tag(q == info.qualities.first ? nil : Int?.some(q.height))
                        }
                    }
                    .disabled(info.qualities.isEmpty)
                }
                buttons {
                    close("Annuler", cancels: true)
                    Button("Télécharger") {
                        if audio { downloader.start(info, .audio(kbps: kbps)) }
                        else if let q = info.qualities.first(where: { $0.height == height }) ?? info.qualities.first {
                            downloader.start(info, .video(height: q.height, label: q.label))
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!audio && info.qualities.isEmpty)
                }
            case .running(let title, let step):
                Text(title).font(.headline).lineLimit(2)
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text(step).monospacedDigit() }
                Text("Tu peux masquer cette fenêtre : le bouton sous la vidéo montre l'avancement.").font(.callout).foregroundStyle(.secondary)
                buttons {
                    close("Arrêter", cancels: true)
                    close("Masquer").keyboardShortcut(.defaultAction)
                }
            case .done(let file):
                Label("Téléchargement terminé", systemImage: "checkmark.circle.fill").font(.headline)
                Text(file.lastPathComponent).foregroundStyle(.secondary).lineLimit(3)
                buttons {
                    close("Fermer", cancels: true)
                    Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]); downloader.shown = false; downloader.cancel() }
                        .keyboardShortcut(.defaultAction)
                }
            case .failed(let message):
                Label("Téléchargement impossible", systemImage: "exclamationmark.triangle.fill").font(.headline)
                Text(message).textSelection(.enabled)
                buttons { close("Fermer", cancels: true).keyboardShortcut(.defaultAction) }
            }
        }
        .padding(20)
        .frame(width: 420, alignment: .leading)
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        HStack { Spacer(); content() }
    }
    private func close(_ title: String, cancels: Bool = false) -> some View {
        Button(title) { downloader.shown = false; if cancels { downloader.cancel() } }
    }
}
