import SwiftUI

extension Item {
    /// La sélection et les limites d'âge appartiennent au serveur. Écarter aussi les
    /// vidéos virtuelles et les éléments que Jellyfin signale comme non lisibles.
    var isChildVideo: Bool {
        (type == "Movie" || type == "Episode") && !id.isEmpty
            && locationType != "Virtual" && isPlaceHolder != true && playAccess != "None"
    }
}

/// Pile indépendante, sans les destinations, menus contextuels ou liens de la navigation adulte.
struct ChildLibrary: View {
    let switchProfile: () -> Void
    let manage: () -> Void
    @Environment(Session.self) private var session
    @Environment(\.jellyfin) private var jellyfin
    @State private var gate = ProfileGate()
    @State private var search = ""
    @State private var libraries: [Item] = []
    @State private var library: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.spacing) {
                    header
                    #if os(tvOS)
                    TextField("Rechercher un film, une série ou un épisode", text: $search)
                        .autocorrectionDisabled()
                    #else
                    SearchField(text: $search, prompt: "Film, série ou épisode")
                    #endif
                    if libraries.count > 1 {
                        ChildFilters(items: libraries, selection: $library)
                    }
                    ChildTitles(library: library, term: search.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .padding(Metrics.margin)
            }
            .background { EchoBackdrop().ignoresSafeArea() }
            .navigationDestination(for: Item.self) { series in
                ChildEpisodes(series: series)
            }
            .task {
                guard let views = try? await jellyfin.views(), !Task.isCancelled, jellyfin.cache.isValid else { return }
                libraries = views.filter { ["movies", "tvshows", "mixed", ""].contains($0.collectionType ?? "") }
                if libraries.count < 2 || !libraries.contains(where: { $0.id == library }) { library = nil }
            }
        }
        .profilePrompts(gate)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { title; Spacer(); actions }
            VStack(alignment: .leading, spacing: 12) { title; actions }
            VStack(alignment: .leading, spacing: 12) { title; actions.labelStyle(.titleOnly) }
            VStack(alignment: .leading, spacing: 12) { title; actions.labelStyle(.iconOnly) }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.userName).font(.headline).foregroundStyle(Color.echoGradient).oneLine()
            Text("Mes vidéos").font(.display(Metrics.heroTitle, relativeTo: .largeTitle))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if session.accounts.count > 1 {
                Button("Changer de profil", systemImage: "person.2", action: switchProfile)
            } else {
                Button("Ajouter un compte", systemImage: "person.badge.plus") {
                    gate.authorize(session.access, parent: true, perform: session.showLogin)
                }
            }
            Button("Espace parents", systemImage: "lock", action: manage)
        }
        .buttonStyle(.glass)
        .glassLabel()
        .controlSize(.large)
    }
}

private struct ChildFilters: View {
    let items: [Item]
    @Binding var selection: String?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                FilterChip("Tout", selected: selection == nil) { selection = nil }
                ForEach(items) { item in
                    FilterChip(item.title, selected: selection == item.id) { selection = item.id }
                }
            }
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()
    }
}

private struct ChildEpisodes: View {
    let series: Item
    @Environment(\.jellyfin) private var jellyfin
    @State private var seasons: [Item] = []
    @State private var season: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing) {
                if seasons.count > 1 { ChildFilters(items: seasons, selection: $season) }
                ChildTitles(series: series.id, season: season)
            }
            .padding(Metrics.margin)
        }
        .navigationTitle(series.title)
        .background { EchoBackdrop().ignoresSafeArea() }
        .task {
            guard let found = try? await jellyfin.seasons(series.id), !Task.isCancelled, jellyfin.cache.isValid else { return }
            seasons = found
        }
    }
}

/// Toujours une lecture réseau sous l'identité du profil. Les réponses périmées
/// ne doivent pas repeupler la grille après un changement de recherche ou de compte.
private struct ChildTitles: View {
    var library: String? = nil
    var term = ""
    var series: String? = nil
    var season: String? = nil
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.scenePhase) private var phase
    @State private var titles: [Item] = []
    @State private var loading = true
    @State private var failed = false
    @State private var nextOffset: Int?
    @State private var request = UUID()
    @State private var displayed: UUID?
    @State private var offset = 0

    private struct Query: Equatable {
        let library: String?
        let term: String
        let series: String?
        let season: String?
    }

    private var query: Query { Query(library: library, term: term, series: series, season: season) }

    var body: some View {
        VStack(spacing: Metrics.spacing) {
            if !titles.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.wide ? Metrics.landscape * 0.65 : 148), spacing: Metrics.spacing)],
                          alignment: .leading, spacing: Metrics.spacing + Metrics.cardLift) {
                    ForEach(titles) { item in
                        if item.type == "Series" {
                            NavigationLink(value: item) { card(item) }
                                .cardButton()
                        } else {
                            Button { PlayerController.playForChild(item, with: jellyfin) } label: { card(item) }
                                .cardButton()
                                .accessibilityHint(item.progress == nil ? "Lire" : "Reprendre")
                        }
                    }
                }
            }
            if loading {
                ProgressView("Chargement…")
            } else if failed {
                Text("Impossible de charger les vidéos.").font(.headline)
                Button("Réessayer") { request = UUID() }.echoPrimaryButton()
            } else if let nextOffset {
                Button("Voir plus", systemImage: "plus.circle") {
                    offset = nextOffset
                    request = UUID()
                }
                .buttonStyle(.glass).glassLabel()
            } else if titles.isEmpty {
                Text(term.isEmpty ? "Aucune vidéo disponible pour ce profil." : "Aucun résultat pour « \(term) ».")
                    .font(.headline).multilineTextAlignment(.center)
                Button("Actualiser", systemImage: "arrow.clockwise") { refresh() }
                    .buttonStyle(.glass).glassLabel()
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: query) { _, _ in refresh() }
        .onChange(of: phase) { _, phase in if phase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: .playbackEnded)) { _ in refresh() }
        .task(id: request) { await load(request) }
    }

    private func refresh() {
        offset = 0
        titles = []
        request = UUID()
    }

    private func load(_ id: UUID) async {
        guard id != displayed, request == id else { return }
        loading = true
        failed = false
        defer { if request == id, !Task.isCancelled { loading = false } }
        do {
            let page: [Item]
            let limit = 48
            if let series {
                page = try await jellyfin.list("Shows/\(series)/Episodes", [
                    "userId": jellyfin.userId, "seasonId": season, "isMissing": "false", "fields": "PlayAccess"
                ])
            } else {
                if !term.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                page = try await jellyfin.items([
                    "parentId": library, "searchTerm": term.isEmpty ? nil : term,
                    "includeItemTypes": term.isEmpty ? "Movie,Series" : "Movie,Series,Episode",
                    "sortBy": "SortName", "sortOrder": "Ascending", "startIndex": String(offset),
                    "limit": String(limit), "isMissing": "false", "fields": "PlayAccess"
                ])
            }
            guard !Task.isCancelled, jellyfin.cache.isValid, request == id else { return }
            var seen = Set(titles.map(\.id))
            let fresh = page.filter { seen.insert($0.id).inserted }
            titles += fresh.filter { item in
                if let series { return item.isChildVideo && item.type == "Episode" && item.seriesId == series }
                return item.isChildVideo || (item.type == "Series" && !item.id.isEmpty)
            }
            nextOffset = series == nil && page.count == limit && !fresh.isEmpty ? offset + page.count : nil
            displayed = id
        } catch {
            guard !Task.isCancelled, jellyfin.cache.isValid, request == id else { return }
            failed = true
        }
    }

    private func card(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(url: jellyfin.landscape(item))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    Image(systemName: item.type == "Series" ? "rectangle.stack.fill" : "play.fill")
                        .font(.headline).foregroundStyle(Color.brandContent)
                        .padding(10).background(Color.echoButton, in: .circle).padding(10)
                }
                .overlay(alignment: .bottom) {
                    if let progress = item.progress { ProgressBar(value: progress) }
                }
                .clipShape(.rect(cornerRadius: Metrics.corner))
                .accessibilityHidden(true)
            Text(item.title).font(.headline).lineLimit(2)
            Text([item.seriesName, item.episodeLabel, item.type == "Series" ? "Série" : nil,
                  item.runtime > 0 ? item.runtime.duration : nil]
                .compactMap(\.self).joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
        .multilineTextAlignment(.leading)
    }
}
