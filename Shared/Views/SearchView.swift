import SwiftUI

/// La recherche, comme dans Platine : les recherches récentes, puis ce qu'on a dans la
/// bibliothèque, et ce qu'on peut demander à Seerr. Des squelettes dès la première lettre.
struct SearchView: View {
    static let initialQuery = {
        #if DEBUG
        UserDefaults.standard.string(forKey: "debugQuery") ?? ""
        #else
        ""
        #endif
    }()
    var searchText: Binding<String>?
    @State private var localText = Self.initialQuery

    var body: some View {
        SearchContent(text: searchText ?? $localText)
    }
}

private struct SearchContent: View {
    @Binding var text: String
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.seerr) private var seerr
    @Environment(\.openItem) private var open
    @State private var results: [Item] = []
    @State private var requestable: [SeerrMedia] = []
    /// Les acteurs, réalisateurs et studios du catalogue : on ouvre leur fiche, on peut les suivre.
    @State private var people: [SeerrPersonHit] = []
    @State private var companies: [SeerrCompany] = []
    @State private var loadingLibrary = false
    @State private var loadingSeerr = false
    @State private var loadingCompanies = false
    @State private var libraryError: String?
    @State private var seerrError: String?
    private var noMatches: Bool {
        results.isEmpty && requestable.isEmpty && people.isEmpty && companies.isEmpty
    }
    @State private var history: SearchHistory = {
        let session = Session.shared
        let key = session.searchHistoryKey
        let revision = session.revision
        return SearchHistory(UserDefaults.standard.stringArray(forKey: key) ?? []) { items in
            guard session.revision == revision else { return }
            UserDefaults.standard.set(items, forKey: key)
        }
    }()
    /// Les genres de la bibliothèque, chacun avec un titre pour l'illustrer, les plus fournis d'abord.
    @State private var explore: [(genre: String, item: Item)] = []

    private var query: String { text.trimmingCharacters(in: .whitespaces) }
    private var titles: [Item] { results.filter { $0.type != "Episode" } }
    private var episodes: [Item] { results.filter { $0.type == "Episode" } }

    var body: some View {
        SearchPage(text: $text, prompt: "Un film, une série, un épisode…",
                   widePrompt: "Films, séries, personnes, studios…", history: history,
                   titleSize: Metrics.shelfTitle, loading: loadingLibrary || loadingSeerr || loadingCompanies,
                   isEmpty: noMatches, error: libraryError ?? seerrError) {
            if !explore.isEmpty {
                #if os(tvOS)
                Shelf(title: "Explorer") {
                    ForEach(explore, id: \.genre) { entry in
                        Button { open(GenreRoute(name: entry.genre)) } label: {
                            genreTile(entry.genre, entry.item).frame(width: 220)
                        }
                        .cardButton()
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                #else
                ExploreGrid(minimum: Metrics.wide ? 120 : 100, titleSize: Metrics.shelfTitle) {
                    ForEach(explore, id: \.genre) { entry in
                        Button { open(GenreRoute(name: entry.genre)) } label: { genreTile(entry.genre, entry.item) }
                            .pointer()
                    }
                }
                #endif
            }
        } results: {
            if libraryError != nil, !noMatches {
                Label("Impossible de vérifier les titres de votre bibliothèque.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            if seerrError != nil, !noMatches {
                Label("Certains résultats Seerr sont indisponibles.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            if loadingLibrary, results.isEmpty { skeleton("Dans votre bibliothèque") }
            if !titles.isEmpty {
                heading("Dans votre bibliothèque")
                ForEach(titles) { item in
                    Button { open(item) } label: {
                        ResultRow(image: jellyfin.poster(item), title: item.title,
                                  subtitle: [item.type == "Series" ? "Série" : "Film", item.productionYear.map(String.init)]
                                    .compactMap(\.self).joined(separator: " · ")) {
                            if item.played { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        }
                    }
                    .buttonStyle(.plain).pointer()
                    .listRowBackground(Color.clear)
                }
            }
            if !people.isEmpty {
                heading("Personnes")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: Metrics.spacing) {
                        ForEach(people) { person in
                            Button { open(PersonRoute(tmdb: person.id, name: person.name ?? "")) } label: { personBubble(person) }
                                .cardButton()
                        }
                    }
                    .padding(.vertical, 4)
                }
                .railScroll()
                .listRowBackground(Color.clear)
                .noRowSeparator()
            }
            if !companies.isEmpty {
                heading("Studios")
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Metrics.spacing) {
                        ForEach(companies) { company in
                            Button { open(StudioRoute(id: company.id, name: company.name)) } label: { CompanyLogo(company: company) }
                                .cardButton()
                                .accessibilityLabel(company.name)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .railScroll()
                .listRowBackground(Color.clear)
                .noRowSeparator()
            }
            if !episodes.isEmpty {
                heading("Épisodes")
                ForEach(episodes) { item in
                    Button { PlayerController.play(item, with: jellyfin) } label: {
                        ResultRow(image: jellyfin.landscape(item), title: item.title, wide: true,
                                  subtitle: [item.seriesName, item.episodeLabel].compactMap(\.self).joined(separator: " · ")) {
                            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain).pointer()
                    .listRowBackground(Color.clear)
                }
            }
            if loadingSeerr, requestable.isEmpty, seerr != nil { skeleton("À demander") }
            if !requestable.isEmpty {
                heading("À demander")
                ForEach(requestable, id: \.presentationID) { media in
                    // Ouvrir la fiche et demander sont deux actions indépendantes.
                    HStack(spacing: 12) {
                        Button { open(media) } label: {
                            ResultRow(image: media.poster, title: media.displayTitle,
                                      subtitle: [media.kind == "movie" ? "Film" : "Série", media.year]
                                        .compactMap(\.self).joined(separator: " · ")) {
                                EmptyView()
                            }
                        }
                        .buttonStyle(.plain).pointer()
                        RequestBadge(media: media)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .task(id: query) { await search(query) }
        .task { await loadExplore() }
        .navigationDestination(for: GenreRoute.self) { route in
            LibraryView(type: "Movie,Series", title: route.name, genre: route.name).pageBackground()
        }
    }

    /// Une tuile en hauteur : l'image d'un titre du genre, assombrie en bas, le nom par-dessus.
    private func genreTile(_ genre: String, _ item: Item) -> some View {
        Artwork(url: jellyfin.backdrop(item, width: 700))
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(genre).font(.headline).foregroundStyle(.white).lineLimit(2).padding(12)
            }
            .clipShape(.rect(cornerRadius: Metrics.corner))
            .contentShape(.rect(cornerRadius: Metrics.corner))
    }

    // ponytail: les 500 titres les mieux notés suffisent à trouver les genres et leurs images ;
    // passer par /Genres si un genre rare manque.
    private func loadExplore() async {
        guard explore.isEmpty, let found = try? await jellyfin.items([
            "includeItemTypes": "Movie,Series", "sortBy": "CommunityRating", "sortOrder": "Descending",
            "limit": "500", "fields": "Genres", "enableImageTypes": "Backdrop",
        ]) else { return }
        var count: [String: Int] = [:]
        for genre in found.flatMap({ $0.genres ?? [] }) { count[genre, default: 0] += 1 }
        var used = Set<String>()
        explore = count.sorted { $0.value > $1.value }.compactMap { genre, _ in
            // Une image différente par tuile : le mieux noté du genre qui n'illustre pas déjà une autre.
            guard let item = found.first(where: { $0.genres?.contains(genre) == true && $0.backdropImageTags?.isEmpty == false && !used.contains($0.id) })
            else { return nil }
            used.insert(item.id)
            return (genre, item)
        }
    }

    private func heading(_ title: String) -> some View {
        ListHeading(title: title, size: Metrics.shelfTitle).padding(.top, 4)
    }

    private func search(_ query: String) async {
        loadingLibrary = !query.isEmpty
        loadingSeerr = !query.isEmpty && seerr != nil
        loadingCompanies = loadingSeerr
        libraryError = nil
        seerrError = nil
        results = []
        requestable = []
        people = []
        companies = []
        await history.search(query, after: .milliseconds(300)) {
            async let local: Void = searchLibrary(query)
            async let remote: Void = searchSeerr(query)
            async let studios: Void = searchCompanies(query)
            _ = await (local, remote, studios)
            return !noMatches
        }
    }

    private func searchLibrary(_ query: String) async {
        do {
            let found = try await jellyfin.items(["searchTerm": query, "includeItemTypes": "Movie,Series,Episode", "limit": "60"])
            guard !Task.isCancelled else { return }
            results = found
        } catch {
            guard !Task.isCancelled else { return }
            libraryError = error.localizedDescription
        }
        loadingLibrary = false
    }

    private func searchSeerr(_ query: String) async {
        guard let seerr else { return }
        do {
            let hits = try await seerr.searchResults(query)
            guard !Task.isCancelled else { return }
            if hits.incomplete {
                seerrError = seerrError ?? "Certains résultats Seerr sont indisponibles."
            }
            requestable = hits.media.filter { $0.status < 5 }
            people = Array(hits.people.filter { $0.profilePath != nil }.prefix(20))
        } catch {
            guard !Task.isCancelled else { return }
            seerrError = error.localizedDescription
        }
        loadingSeerr = false
    }

    private func searchCompanies(_ query: String) async {
        guard let seerr else { return }
        let found = try? await seerr.searchCompanies(query)
        guard !Task.isCancelled else { return }
        companies = Array((found?.items ?? []).prefix(10))
        if found?.incomplete != false {
            seerrError = seerrError ?? "Certains studios sont indisponibles."
        }
        loadingCompanies = false
    }

    /// Une personne : sa photo ronde, son nom, son métier.
    private func personBubble(_ person: SeerrPersonHit) -> some View {
        VStack(spacing: 6) {
            Artwork(url: person.photo, size: Metrics.poster * 0.75).frame(width: Metrics.poster * 0.75, height: Metrics.poster * 0.75).clipShape(.circle)
            Text(person.name ?? "").font(.subheadline.weight(.medium)).lineLimit(1)
            if let role = person.role { Text(role).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(width: Metrics.poster * 0.85)
    }

    @ViewBuilder
    private func skeleton(_ title: String) -> some View {
        heading(title)
        ForEach(0 ..< 3, id: \.self) { _ in
            CollectionRowLayout.searchPoster.skeleton
                .macRowSpacing()
                .listRowBackground(Color.clear)
        }
    }
}

private extension CollectionRowLayout {
    static let searchPoster = Self(width: 44, height: 66, spacing: 12)
    static let searchEpisode = Self(width: 88, height: 50, spacing: 12)
}

struct GenreRoute: Hashable {
    let name: String
}

/// Une ligne de résultat : l'image, le titre, une ligne d'infos, et ce qu'on veut à droite.
struct ResultRow<Accessory: View>: View {
    let image: URL?
    let title: String
    var wide = false
    let subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        let layout: CollectionRowLayout = wide ? .searchEpisode : .searchPoster
        MediaRow(title: title, subtitle: subtitle, spacing: layout.spacing) {
            layout.thumbnail(Artwork(url: image, size: max(layout.width, layout.height)))
        } accessory: {
            accessory
        }
        .macRowSpacing()
    }
}

/// Demander depuis la liste, comme le bouton de Platine : + ; l'horloge une fois demandé.
struct RequestBadge: View {
    let media: SeerrMedia
    @Environment(\.seerr) private var seerr
    @Environment(\.openItem) private var open
    @State private var requested = false
    @State private var sending = false
    @State private var failure: String?

    var body: some View {
        let pending = requested || media.status >= 2
        Button {
            // Une série se demande saison par saison, depuis sa fiche.
            if media.kind == "tv" { return open(media) }
            request()
        } label: {
            Group {
                if sending { ProgressView() }
                else { Image(systemName: pending ? "clock" : "plus").font(.headline) }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass).pointer()
        .buttonBorderShape(.circle)
        .glassLabel()
        .clickDisabled(pending || sending)
        .accessibilityLabel(sending ? "Envoi en cours" : pending ? "Déjà demandé" : "Demander \(media.displayTitle)")
        .alert("Demande impossible", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Réessayer") { request() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func request() {
        guard let seerr, !sending, !requested else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                try await seerr.request(media)
                requested = true
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
