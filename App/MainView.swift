import SwiftUI

struct MainView: View {
    @Environment(Library.self) private var library
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        @Bindable var library = library
        NavigationSplitView {
            List(selection: $library.place) {
                Section {
                    Label { Text("Abonnements") } icon: { SidebarIcon(name: "play.rectangle.on.rectangle") }.tag(Place.feed)
                    Label { Text("Playlists") } icon: { SidebarIcon(name: "list.and.film") }.tag(Place.playlists)
                    Label { Text("J'aime") } icon: { SidebarIcon(name: "hand.thumbsup") }.tag(Place.liked)
                }
                Section("Chaînes") {
                    ForEach(library.channels) { c in
                        Label { Text(c.title).lineLimit(1) } icon: { Avatar(channel: c, size: 20) }.tag(Place.channel(c))
                    }
                    if let e = library.sidebarError { Text(e).font(.callout).foregroundStyle(.secondary) }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            NavigationStack(path: $library.path) {
                PlaceView(place: library.place ?? .feed)
                    .navigationDestination(for: Library.Route.self) { route in
                        switch route {
                        case .video(let v): WatchView(video: v).id(v.id)
                        case .playlist(let p): PlaceView(place: .playlist(p))
                        case .channel(let c): PlaceView(place: .channel(c))
                        }
                    }
            }
            .toolbar {
                ToolbarItem {
                    Button("Actualiser", systemImage: "arrow.clockwise") { Task { await library.refresh() } }
                }
            }
            .lineLimit(nil)
        }
        // Avec deux colonnes, le champ suit la limite posée ici. Le détail, lui, garde ses lignes.
        .lineLimit(1)
        .searchField($query)
        .searchFocused($searching)
        .onChange(of: library.searchRequests) { searching = true }
        .onSubmit(of: .search) {
            let q = query.trimmingCharacters(in: .whitespaces)
            if !q.isEmpty { library.place = .search(q); library.path = [] }
        }
        .suggestions($query, active: searching, find: library.suggest) { h in Task { await library.open(h) } }
        .task { await library.loadSidebar() }
    }
}

/// Rouge, ou blanc quand la ligne sélectionnée est elle-même colorée.
struct SidebarIcon: View {
    let name: String
    @Environment(\.backgroundProminence) private var prominence
    var body: some View {
        Image(systemName: name).foregroundStyle(prominence == .increased ? Color.white : .brand)
    }
}

/// Blanc, ou noir profond comme sur YouTube en mode sombre.
struct PageBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(scheme == .dark ? Color(white: 0.06) : .white)
    }
}

struct PlaceView: View {
    let place: Place
    @Environment(Library.self) private var library

    var body: some View {
        Group {
            if place == .playlists { playlists } else { videos(library.listing(place)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PageBackground())
        .navigationTitle(place.title)
        .task(id: place) { if place != .playlists { await library.load(place) } }
    }

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 360), spacing: 18, alignment: .top)]

    @ViewBuilder private var playlists: some View {
        if library.playlists.isEmpty {
            ContentUnavailableView("Aucune playlist", systemImage: "list.and.film")
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(library.playlists) { p in
                        NavigationLink(value: Library.Route.playlist(p)) {
                            VStack(alignment: .leading, spacing: 8) {
                                Thumbnail(url: p.thumbnail, badge: p.count == 1 ? "1 vidéo" : "\(p.count) vidéos")
                                Text(p.title).font(.headline).lineLimit(2)
                            }
                        }
                        .buttonStyle(CardStyle())
                    }
                }
                .padding(20)
            }
        }
    }

    @ViewBuilder private func videos(_ l: Listing) -> some View {
        if l.videos.isEmpty && l.next == nil {
            if let e = l.error {
                ContentUnavailableView { Label("Chargement impossible", systemImage: "exclamationmark.triangle") } description: { Text(e) } actions: {
                    Button("Réessayer") { Task { await library.load(place, force: true) } }
                }
            } else if l.loadedAt == nil || l.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Aucune vidéo", systemImage: "play.slash", description: Text("Les Shorts sont masqués."))
            }
        } else {
            ScrollView {
                if let e = l.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).padding(.top) }
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(l.videos) { VideoCard(video: $0) }
                }
                .padding(20)
                if l.next != nil {
                    Button(l.loading ? "Chargement…" : "Afficher plus") { Task { await library.loadMore(place) } }
                        .controlSize(.large).disabled(l.loading).padding(.bottom, 24)
                }
            }
        }
    }
}

struct VideoCard: View {
    let video: Video

    var body: some View {
        NavigationLink(value: Library.Route.video(video)) {
            VStack(alignment: .leading, spacing: 8) {
                Thumbnail(url: video.thumbnail, badge: video.badge, live: video.live == "live")
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    Text(video.channelTitle).foregroundStyle(.secondary).lineLimit(1)
                    Text(video.published, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
        .buttonStyle(CardStyle())
        .contextMenu {
            ShareLink("Partager…", item: video.webURL)
        }
    }
}

extension Video {
    var webURL: URL {
        var c = URLComponents(string: "https://www.youtube.com/watch")!
        c.queryItems = [.init(name: "v", value: id)]
        return c.url!
    }
}

struct CardStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(hover ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 16))
            .contentShape(.rect(cornerRadius: 16))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hover = $0 }
    }
}

struct Thumbnail: View {
    let url: URL?
    let badge: String
    var live = false

    var body: some View {
        Color.gray.opacity(0.2)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Image(systemName: "play.rectangle").font(.title).foregroundStyle(.tertiary) }
            }
            .clipShape(.rect(cornerRadius: 10))
            .overlay(alignment: .bottomTrailing) {
                Text(badge).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(live ? AnyShapeStyle(Color.brand) : AnyShapeStyle(.black.opacity(0.8)), in: .rect(cornerRadius: 5))
                    .padding(6)
            }
    }
}

struct Avatar: View {
    let channel: Channel
    let size: CGFloat
    var body: some View {
        AsyncImage(url: channel.thumbnail) { $0.resizable().scaledToFill() } placeholder: {
            Circle().fill(.quaternary).overlay { Text(channel.title.prefix(1)).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(Color.primary) }
        }
        .frame(width: size, height: size).clipShape(.circle).accessibilityHidden(true)
    }
}
