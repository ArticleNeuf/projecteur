import SwiftUI

/// Un rayon de Seerr ouvert en grand : une grille qui se charge page après page.
nonisolated struct SeerrList: Hashable, Sendable {
    let title: String
    let path: String
    var query: [String: String] = [:]
}

/// Découvrir : un carrousel des tendances, puis des rayons par thème, genre, chaîne et studio,
/// chacun ouvrable en grand. Tout se demande d'un geste depuis la fiche.
struct DiscoverView: View {
    @Environment(\.seerr) private var seerr
    @State private var trending: [SeerrMedia] = []
    @State private var rows: [String: [SeerrMedia]] = [:]
    @State private var movieGenres: [SeerrGenre] = []
    @State private var tvGenres: [SeerrGenre] = []
    @State private var genreNames: [Int: String] = [:]
    @State private var networks: [SeerrCompany] = []
    @State private var studios: [SeerrCompany] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var loadID = UUID()

    private struct Row {
        let list: SeerrList
        let subtitle: String
    }

    private static let movies = [
        Row(list: SeerrList(title: "Films populaires", path: "movies"), subtitle: "Ce que tout le monde regarde"),
        Row(list: SeerrList(title: "Films à venir", path: "movies/upcoming"), subtitle: "Les prochaines sorties en salle"),
        Row(list: SeerrList(title: "Films acclamés par la critique", path: "movies",
                            query: ["sortBy": "vote_average.desc", "voteCountGte": "3000"]),
            subtitle: "Les mieux notés de tous les temps"),
    ]
    private static let series = [
        Row(list: SeerrList(title: "Séries populaires", path: "tv"), subtitle: "Les séries dont tout le monde parle"),
        Row(list: SeerrList(title: "Séries à venir", path: "tv/upcoming"), subtitle: "Bientôt à l'antenne"),
        Row(list: SeerrList(title: "Séries acclamées par la critique", path: "tv",
                            query: ["sortBy": "vote_average.desc", "voteCountGte": "400"]),
            subtitle: "Les mieux notées de tous les temps"),
    ]
    private static let trendingList = SeerrList(title: "Tendances", path: "trending")
    /// Netflix, Disney+, Prime Video, Apple TV+, HBO, Paramount+, Hulu (identifiants TMDB).
    private static let networkIDs = [213, 2739, 1024, 2552, 49, 4330, 453]
    /// Walt Disney Pictures, Pixar, Marvel Studios, Warner Bros., Universal, Paramount, A24.
    private static let studioIDs = [2, 3, 420, 174, 33, 4, 41077]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing * 2.5) {
                if !trending.isEmpty {
                    SeerrHero(items: Array(trending.prefix(10)), genres: genreNames)
                } else if !loaded, error == nil {
                    SkeletonHero()
                    SkeletonShelf()
                    SkeletonShelf()
                }
                row(Row(list: Self.trendingList, subtitle: "Films et séries du moment"), media: Array(trending.dropFirst(10)))
                if !networks.isEmpty {
                    Shelf(title: "Parcourir par chaîne", subtitle: "Les séries de chaque plateforme") {
                        ForEach(networks) { CompanyCard(company: $0, network: true) }
                    }
                }
                ForEach(Self.movies, id: \.list.title) { row($0) }
                genreShelf("Films par genre", movieGenres, kind: "movies")
                if !studios.isEmpty {
                    Shelf(title: "Parcourir par studio", subtitle: "Les films des grands studios") {
                        ForEach(studios) { CompanyCard(company: $0, network: false) }
                    }
                }
                ForEach(Self.series, id: \.list.title) { row($0) }
                genreShelf("Séries par genre", tvGenres, kind: "tv")
                if let error {
                    EmptyState("Seerr injoignable", systemImage: "wifi.exclamationmark", description: Text(error))
                }
            }
            .padding(.bottom, Metrics.margin)
        }
        .fullBleed(!trending.isEmpty)
        #if !os(tvOS)
        // Le titre n'apparaît dans la barre qu'une fois l'en-tête dépassé ; sur Apple TV, il s'écrirait
        // en grand sur l'en-tête, comme nulle part sur l'accueil.
        .titleAfterHeader("Découvrir")
        .floatingBack(false)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        // Mes demandes, en haut à droite.
        .toolbar {
            // Sur iPad et Mac, « Mes demandes » est dans la barre latérale.
            if !Metrics.wide {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: RequestsRoute()) { Image(systemName: "tray.and.arrow.down") }
                        .accessibilityLabel("Mes demandes")
                }
            }
        }
        #endif
        .diskFirstTask { await load() }
        .refreshable { await load() }
    }

    private func rebuildGenreNames() {
        var map: [Int: String] = [:]
        map.reserveCapacity(movieGenres.count + tvGenres.count)
        for genre in movieGenres { map[genre.id] = genre.name }
        for genre in tvGenres where map[genre.id] == nil { map[genre.id] = genre.name }
        genreNames = map
    }

    @ViewBuilder
    private func row(_ row: Row, media: [SeerrMedia]? = nil) -> some View {
        let shown = media ?? rows[row.list.title] ?? []
        if !shown.isEmpty {
            Shelf(title: row.list.title, subtitle: row.subtitle, more: row.list) {
                ForEach(shown, id: \.presentationID) { SeerrCard(media: $0) }
            }
        }
    }

    @ViewBuilder
    private func genreShelf(_ title: String, _ genres: [SeerrGenre], kind: String) -> some View {
        if !genres.isEmpty {
            Shelf(title: title) {
                ForEach(Array(genres.enumerated()), id: \.element.id) { index, genre in
                    GenreCard(genre: genre, index: index, list: SeerrList(title: genre.name, path: "\(kind)/genre/\(genre.id)"))
                }
            }
        }
    }

    /// Tout en parallèle : chaque rayon s'affiche dès qu'il arrive, un rayon en panne ne bloque pas les autres.
    private enum Section: Sendable {
        case trending
        case row(SeerrList)
        case genres(String)
        case network(Int)
        case studio(Int)
    }

    private enum Response: Sendable {
        case titles([SeerrMedia])
        case genres([SeerrGenre])
        case company(SeerrCompany)
        case failure(String)
    }

    private func load() async {
        guard let seerr, !Task.isCancelled else { return }
        let ticket = UUID()
        loadID = ticket
        let fromDisk = Jellyfin.fromDisk
        // Une seule file pour le carrousel, les rayons et les logos secondaires.
        let lines = (Self.movies + Self.series).map { Section.row($0.list) }
        let jobs: [Section] = [.trending] + lines + [.genres("movie"), .genres("tv")]
            + Self.networkIDs.map(Section.network) + Self.studioIDs.map(Section.studio)

        var channels: [Int: SeerrCompany] = [:]
        var companies: [Int: SeerrCompany] = [:]
        await mapAsCompleted(jobs, limit: 6) { job -> Response in
            do {
                switch job {
                case .trending: return .titles(try await seerr.discover("trending").media)
                case .row(let list): return .titles(try await seerr.discover(list.path, list.query).media)
                case .genres(let kind): return .genres(try await seerr.genres(kind))
                case .network(let id): return .company(try await seerr.network(id))
                case .studio(let id): return .company(try await seerr.studio(id))
                }
            } catch { return .failure(error.localizedDescription) }
        } apply: { index, response in
            guard !Task.isCancelled, ticket == loadID, seerr.cache.isValid else { return }
            switch (jobs[index], response) {
            case (.trending, .titles(let items)):
                trending = items
                error = nil
            case (.trending, .failure(let message)):
                if !fromDisk, trending.isEmpty { error = message }
            case (.row(let list), .titles(let items)): rows[list.title] = items
            case (.genres(let kind), .genres(let items)):
                if kind == "movie" { movieGenres = items } else { tvGenres = items }
                rebuildGenreNames()
            case (.network(let id), .company(let company)): channels[id] = company
            case (.studio(let id), .company(let company)): companies[id] = company
            default: break
            }
        }
        guard !Task.isCancelled, ticket == loadID, seerr.cache.isValid else { return }
        if !channels.isEmpty { networks = Self.networkIDs.compactMap { channels[$0] } }
        if !companies.isEmpty { studios = Self.studioIDs.compactMap { companies[$0] } }
        loaded = !fromDisk || !trending.isEmpty
    }
}

private struct SeerrEntry: Identifiable, Hashable {
    let media: SeerrMedia
    var id: String { media.presentationID }
}

/// L'en-tête de Découvrir : le même composant que l'accueil, avec le titre et « En savoir plus ».
struct SeerrHero: View {
    let items: [SeerrMedia]
    let genres: [Int: String]

    var body: some View {
        Carousel(items: items.map(SeerrEntry.init)) { entry, inset in
            SeerrHeroPage(media: entry.media, genres: genres, inset: inset)
        }
    }
}

struct SeerrHeroPage: View {
    let media: SeerrMedia
    let genres: [Int: String]
    var inset: CGFloat = 0
    @Environment(\.openItem) private var open
    @Environment(\.seerr) private var seerr
    @State private var requested = false

    var body: some View {
        HeroLayout(image: media.backdrop ?? media.posterLarge,
                   info: [media.kind == "movie" ? "Film" : "Série"] + (media.genreIds ?? []).prefix(2).compactMap { genres[$0] },
                   score: media.voteAverage.flatMap { $0 > 0 ? Int(($0 * 10).rounded()) : nil },
                   overview: media.overview, inset: inset, open: { open(media) }) {
            // À la taille du titre de l'accueil quand le film n'a pas de logo.
            Text(media.displayTitle).font(.display(Metrics.heroTitle, relativeTo: .largeTitle))
                .multilineTextAlignment(Metrics.wide ? .leading : .center).lineLimit(2)
                .shadow(color: .black.opacity(0.6), radius: 8)
        } actions: {
            DetailButton(title: "En savoir plus", symbol: "info.circle.fill") { open(media) }
            SeerrMenuButton(media: media, trailer: nil, request: canRequest ? { request() } : nil)
        }
    }

    /// Un film qu'on n'a pas et pas encore demandé ; une série se demande saison par saison, depuis sa fiche.
    private var canRequest: Bool { !requested && media.status < 2 && media.kind == "movie" }

    private func request() {
        Task { if (try? await seerr?.request(media)) != nil { requested = true } }
    }
}

/// Un genre : son image teintée et son nom, comme une pochette de rayon.
struct GenreCard: View {
    let genre: SeerrGenre
    let index: Int
    let list: SeerrList

    /// Des teintes sourdes qui tournent d'une carte à l'autre.
    private static let tints: [Color] = [Color(hex: 0x7A5C3E), Color(hex: 0x4E5F7A), Color(hex: 0x6B4A6E),
                                         Color(hex: 0x3F6B5C), Color(hex: 0x7A4A4A), Color(hex: 0x5A5A8A)]

    var body: some View {
        NavigationLink(value: list) {
            Artwork(url: genre.backdrop)
                .saturation(0.15)
                .overlay {
                    LinearGradient(colors: [Self.tints[index % Self.tints.count].opacity(0.45), Self.tints[index % Self.tints.count].opacity(0.9)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(genre.name).font(.headline).multilineTextAlignment(.leading).padding(12)
                }
                .frame(width: Metrics.poster, height: Metrics.poster * 1.5)
                .clipShape(.rect(cornerRadius: Metrics.corner))
        }
        .cardButton()
    }
}

/// Une chaîne ou un studio : son logo en blanc sur l'indigo de l'app ; ouvre sa fiche.
struct CompanyCard: View {
    let company: SeerrCompany
    let network: Bool

    var body: some View {
        NavigationLink(value: StudioRoute(id: company.id, name: company.name, network: network)) { CompanyLogo(company: company) }
        .cardButton()
        .accessibilityLabel(company.name)
    }
}

/// Un rayon de Seerr en entier, page après page : la suivante se charge en arrivant au bout.
struct SeerrGridView: View {
    let list: SeerrList
    @Environment(\.seerr) private var seerr
    @Environment(\.openItem) private var open
    private typealias Entry = SeerrEntry
    @State private var entries: [Entry] = []
    @State private var pageError: String?
    @State private var paused = false
    private var media: [SeerrMedia] { entries.map(\.media) }
    @State private var page = 0
    @State private var pages = 1
    @State private var loading = false

    var body: some View {
        Group {
            if seerr == nil {
                ContentUnavailableView("Seerr indisponible", systemImage: "network.slash")
            } else if entries.isEmpty, pageError != nil || paused {
                Color.clear
            } else if entries.isEmpty, page > 0, page >= pages {
                ContentUnavailableView("Aucun résultat", systemImage: "film")
            } else {
                #if os(tvOS)
                tv
                #else
                grid
                #endif
            }
        }
        .overlay(alignment: .bottom) {
            if paused {
                Button("Charger la suite") { Task { await more(retry: true) } }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.echoButton)
                    .foregroundStyle(Color.brandContent)
                    .padding()
            }
        }
        .collectionFailure(pageError, hasContent: !entries.isEmpty) { await more(retry: true) }
        .task { if entries.isEmpty { await more() } }
    }

    #if os(tvOS)
    @State private var kind: String?
    @State private var genre: Int?
    @State private var genreNames: [Int: String] = [:]

    private static let poster: CGFloat = 186

    private var shown: [Entry] {
        entries.filter { entry in
            (kind == nil || entry.media.kind == kind) && (genre.map { entry.media.genreIds?.contains($0) == true } ?? true)
        }
    }

    /// Comme Films et Séries : les filtres à gauche (films ou séries quand la liste mêle les deux, puis
    /// les genres présents), la grille à droite, qui charge la page suivante en arrivant au bout.
    private var tv: some View {
        TVFilterPage {
            let kinds = Set(media.map(\.kind))
            Button { kind = nil; genre = nil } label: {
                FilterRow(title: "Tout", symbol: "square.grid.2x2") { check(kind == nil && genre == nil) }
            }
            if kinds.count > 1 {
                Button { kind = "movie"; genre = nil } label: { FilterRow(title: "Films", symbol: "film") { check(kind == "movie") } }
                Button { kind = "tv"; genre = nil } label: { FilterRow(title: "Séries", symbol: "tv") { check(kind == "tv") } }
            }
            let genres = Array(Set(media.flatMap { $0.genreIds ?? [] })).compactMap { id in genreNames[id].map { (id, $0) } }
                .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            if !genres.isEmpty {
                Section {
                    ForEach(genres, id: \.0) { id, name in
                        Button { genre = id } label: {
                            FilterRow(title: name, symbol: LibraryView.symbol(genre: name)) { check(genre == id) }
                        }
                    }
                } header: {
                    FilterTitle("Genres")
                }
            }
        } content: {
            Group {
                if entries.isEmpty {
                    ScrollView { SkeletonGrid(count: 24).padding(.vertical) }
                } else if shown.isEmpty {
                    CollectionStatus.filtered { genre = nil; kind = nil }
                } else {
                    PosterGridTV(sections: [(nil, shown)], size: Self.poster, prefetch: { $0.media.poster },
                                 reachedEnd: { Task { await more() } }, select: { open($0.media) }) { item, focused in
                        SeerrCard(media: item.media, size: Self.poster, focused: focused)
                    }
                    .padding(.top, -PosterGridStrip.height)
                }
            }
        }
        .task {
            guard let seerr else { return }
            async let movies = try? seerr.genres("movie")
            async let series = try? seerr.genres("tv")
            for found in (await movies ?? []) + (await series ?? []) { genreNames[found.id] = found.name }
        }
    }

    @ViewBuilder private func check(_ on: Bool) -> some View {
        if on { Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary) }
    }
    #endif

    private var grid: some View {
        ScrollView {
            MediaGrid(layout: PosterGrid.layout()) {
                ForEach(entries) { item in
                    SeerrCard(media: item.media).onAppear { if item.id == entries.last?.id { Task { await more() } } }
                }
            }
            .padding(.vertical)
            if loading { ProgressView().frame(maxWidth: .infinity).padding() }
        }
        .navigationTitle(list.title)
    }

    private func more(retry: Bool = false) async {
        guard let seerr, !loading, page < pages, retry || (pageError == nil && !paused) else { return }
        paused = false
        loading = true
        defer { loading = false }
        do {
            var known = Set(entries.map(\.id))
            let started = page
            repeat {
                try Task.checkCancellation()
                let next = try await seerr.discover(list.path, list.query, page: page + 1)
                try Task.checkCancellation()
                let additions = next.media.map(Entry.init).filter { known.insert($0.id).inserted }
                entries += additions
                page += 1
                pages = next.pages
                pageError = nil
                // Une page vide ou entièrement filtrée ne déclenchera pas de nouveau onAppear.
                #if os(tvOS)
                if let last = shown.last, additions.contains(where: { $0.id == last.id }) { break }
                #else
                if !additions.isEmpty { break }
                #endif
                if page < pages, page - started >= 8 {
                    paused = true
                    break
                }
            } while page < pages
        } catch {
            if !Task.isCancelled { pageError = error.localizedDescription }
        }
    }
}

struct SeerrCard: View {
    let media: SeerrMedia
    var size = Metrics.poster
    /// Dans une grille UIKit (Apple TV), la case a le focus et reçoit le clic : comme `ItemCard`.
    var focused: Bool? = nil
    @Environment(\.openItem) private var open

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let focused {
                artwork
                    .focusLift(focused: focused)
                    .padding(.bottom, Metrics.cardLift)
            } else {
                Button { open(media) } label: { artwork }
                    .cardButton()
                    .padding(.bottom, Metrics.cardLift)
            }
            Text(media.displayTitle).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(media.year ?? "").font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: size, alignment: .leading)
        .padding(.top, Metrics.cardLift)
    }

    private var artwork: some View {
                Artwork(url: media.poster, size: size * 1.5)
                    .frame(width: size, height: size * 1.5)
                    .overlay(alignment: .topTrailing) {
                        if media.status >= 2 {
                            Image(systemName: media.status == 5 ? "checkmark.circle.fill" : "clock.fill")
                                .symbolRenderingMode(.palette).foregroundStyle(.white, media.status == 5 ? .green : .orange)
                                .padding(8)
                        }
                    }
                    // La note TMDB en grand, en bas de l'affiche.
                    .overlay(alignment: .bottomLeading) {
                        if let vote = media.voteAverage, vote > 0 {
                            Text(vote.formatted(.number.precision(.fractionLength(1))))
                                .font(.display(24, relativeTo: .title2))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.8), radius: 6)
                                .padding(8)
                        }
                    }
                    .clipShape(.rect(cornerRadius: Metrics.corner))
    }
}

/// La fiche Seerr : résumé, état, bouton Demander ; « Regarder » si c'est déjà dans Jellyfin.
struct SeerrDetailView: View {
    let media: SeerrMedia
    @State private var confirmsRequest = false
    @Environment(\.seerr) private var seerr
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.openItem) private var open
    @State private var details: SeerrMedia?
    @State private var similar: [SeerrMedia] = []
    @State private var recommended: [SeerrMedia] = []
    @State private var requested = false
    /// Le titre dans Jellyfin, quand Seerr dit qu'il y est.
    @State private var libraryItem: Item?
    @State private var chosen: Set<Int> = []
    @State private var error: String?
    @State private var follows = Follows.shared
    /// La saison montrée et ses épisodes, par TMDB : même ceux qu'on n'a pas.
    @State private var season: Int?
    private typealias Selection = SeasonSelection<Int, Int>
    @State private var episodePage: (selection: Selection, episodes: [SeerrEpisode])?
    private var selection: Selection {
        Selection(profile: seerr?.cache.revision, show: shown.id, season: season)
    }
    private var episodes: [SeerrEpisode] {
        episodePage?.selection == selection ? (episodePage?.episodes ?? []) : []
    }
    /// Les saisons demandées depuis l'ouverture de la fiche.
    @State private var requestedSeasons: Set<Int> = []

    /// Une série se suit pour ses épisodes ; un film, pour la saga dont il fait partie.
    private var followed: Followed? {
        if shown.kind == "tv" { return Followed(kind: .show, tmdb: shown.id, name: shown.displayTitle, imagePath: shown.posterPath) }
        return shown.collection.flatMap { saga in saga.id.map { Followed(kind: .saga, tmdb: $0, name: saga.name, imagePath: shown.posterPath) } }
    }
    private var seasons: [SeerrMedia.Season] { (shown.seasons ?? []).filter { $0.seasonNumber > 0 } }

    private var shown: SeerrMedia { details ?? media }
    private var available: Bool { shown.status >= 4 && shown.mediaInfo?.jellyfinMediaId != nil }
    private var trailers: [(name: String, watch: URL, thumbnail: URL)] {
        (shown.relatedVideos ?? []).filter { ["Trailer", "Teaser"].contains($0.type ?? "") }.compactMap { video in
            video.youtube.map { (video.name ?? "Bande-annonce", $0.watch, $0.thumbnail) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing * 2.5) {
                DetailHero(poster: shown.posterLarge, backdrop: shown.backdrop, title: shown.displayTitle,
                           genres: (shown.genres ?? []).map(\.name), certification: shown.certification,
                           overview: shown.overview, facts: facts, score: score,
                           credit: director.map { "\(shown.kind == "tv" ? "Une série de" : "Un film de") \($0.name)" },
                           openCredit: director.map { person in { open(PersonRoute(tmdb: person.id, name: person.name)) } },
                           creditPhoto: director?.photo,
                           heightRatio: Self.seriesHero && shown.kind == "tv" ? 0.6 : 0.82) {
                    // Dans la bibliothèque : la même fiche qu'un titre de Jellyfin, seul le bouton change.
                    if available, let libraryItem {
                        PlayButton(item: libraryItem)
                        #if !os(tvOS)
                        if libraryItem.type == "Series" || shown.collection != nil {
                            FollowItemButton(item: libraryItem, saga: shown.collection?.name)
                        }
                        #endif
                        ItemMenuButton(item: libraryItem, saga: shown.collection?.name)
                    } else {
                        // En haut, tout (une série : toutes ses saisons, et les suivantes) ; une saison seule se
                        // demande à côté de son titre. Sur Apple TV, le focus arrive sur ce bouton à l'ouverture :
                        // un appui de trop ne doit rien demander, on confirme d'abord.
                        DetailButton(title: requestLabel, symbol: requested || shown.status >= 2 ? "clock" : "plus") {
                            if Self.confirms { confirmsRequest = true } else { request(shown.requestableSeasons.map(\.seasonNumber)) }
                        }
                        .confirmationDialog("Demander « \(shown.displayTitle) » ?", isPresented: $confirmsRequest, titleVisibility: .visible) {
                            Button("Demander") { request(shown.requestableSeasons.map(\.seasonNumber)) }
                        }
                        .clickDisabled(requested || (2...3).contains(shown.status))
                        #if !os(tvOS)
                        // Pas encore là : on la suit quand même, pour voir arriver ses épisodes ou volets.
                        if let followed {
                            RoundFollowButton(followed: follows.contains(followed), saga: followed.kind == .saga ? followed.name : nil) {
                                withAnimation(.snappy(duration: 0.2)) { follows.toggle(followed) }
                            }
                        }
                        #endif
                        SeerrMenuButton(media: shown, trailer: trailers.first?.watch)
                    }
                }
                #if !os(tvOS)
                if shown.kind == "tv", !seasons.isEmpty { episodeSection }
                #endif
                if let error { Text(error).foregroundStyle(.red).font(.callout).padding(.horizontal, Metrics.margin) }

                if !trailers.isEmpty {
                    Shelf(title: "Bandes-annonces") {
                        ForEach(trailers, id: \.watch) { TrailerCard(name: $0.name, thumbnail: $0.thumbnail, url: $0.watch) }
                    }
                }
                if !similar.isEmpty { Shelf(title: "Similaires") { ForEach(similar) { SeerrCard(media: $0) } } }
                if !recommended.isEmpty { Shelf(title: "Plus à découvrir") { ForEach(recommended) { SeerrCard(media: $0) } } }
                if let cast = shown.credits?.cast, !cast.isEmpty {
                    Shelf(title: "Distribution") {
                        ForEach(cast.prefix(25), id: \.id) { member in
                            CastCard(name: member.name, role: member.character, photo: member.photo) {
                                open(PersonRoute(tmdb: member.id, name: member.name))
                            }
                        }
                    }
                }
                let crew = (shown.credits?.crew ?? []).filter { ["Director", "Screenplay", "Writer"].contains($0.job ?? "") }
                if !crew.isEmpty {
                    Shelf(title: "Derrière la caméra") {
                        ForEach(DetailView.merged(crew, id: \.id, role: { $0.job == "Director" ? "Réalisation" : "Scénario" }).prefix(12),
                                id: \.member.id) { entry in
                            CastCard(name: entry.member.name, role: entry.roles, photo: entry.member.photo) {
                                open(PersonRoute(tmdb: entry.member.id, name: entry.member.name))
                            }
                        }
                    }
                }
                ProvidersList(providers: shown.streamingProviders)
                CompaniesShelf(companies: (shown.kind == "tv" ? shown.networks : shown.productionCompanies) ?? [], network: shown.kind == "tv")
                AboutShelf(title: shown.displayTitle, genres: (shown.genres ?? []).map(\.name), overview: shown.overview, score: score, votes: shown.voteCount)
                TagChips(tags: (shown.keywords ?? []).map(\.name))
                InfoList(rows: info)
            }
            .padding(.bottom, Metrics.margin)
        }
        .fullBleed()
        #if !os(tvOS)
        // Le retour en blanc sur l'image, comme JellyTV ; la couleur de marque y changerait avec elle.
        .tint(.white)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        #endif
        .task {
            guard let seerr else { return }
            async let detailsTask = try? seerr.details(media)
            async let similarTask = try? seerr.related(media, "similar")
            async let recommendedTask = try? seerr.related(media, "recommendations")
            details = await detailsTask
            chosen = Set(shown.requestableSeasons.map(\.seasonNumber))
            season = season ?? seasons.first?.seasonNumber
            let jellyfinID = available ? shown.mediaInfo?.jellyfinMediaId : nil
            async let libraryTask: Item? = jellyfinID != nil ? (try? await jellyfin.item(jellyfinID!)) : nil
            let (lib, sim, rec) = await (libraryTask, similarTask, recommendedTask)
            if let lib { libraryItem = lib }
            (self.similar, self.recommended) = (sim ?? [], rec ?? [])
        }
    }

    #if os(tvOS)
    private static let confirms = true
    #else
    private static let confirms = false
    #endif

    #if os(tvOS)
    private static let seriesHero = false
    #else
    private static let seriesHero = true

    /// « Saison 1 ⌃⌄ » et ses épisodes, comme une série de la bibliothèque.
    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Menu {
                Picker("Saison", selection: $season) {
                    ForEach(seasons, id: \.seasonNumber) { Text($0.name ?? "Saison \($0.seasonNumber)").tag(Optional($0.seasonNumber)) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(seasons.first { $0.seasonNumber == season }?.name ?? "Saison \(season ?? 1)")
                        .font(.display(Metrics.shelfTitle, relativeTo: .title3))
                    if seasons.count > 1 { Image(systemName: "chevron.up.chevron.down").font(.subheadline.weight(.semibold)) }
                }
                .foregroundStyle(.white)
            }
            .compactMenu()
            .allowsHitTesting(seasons.count > 1)
            .overlay(alignment: .trailing) { seasonRequest.alignmentGuide(.trailing) { $0[.leading] - 16 } }
            .padding(.horizontal, Metrics.margin)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.spacing) {
                    ForEach(episodes) { episode in
                        EpisodeTile(image: episode.still ?? shown.backdrop, number: episode.episodeNumber, title: episode.name ?? "",
                                    overview: episode.overview, detail: episode.airDate.flatMap { Releases.long($0) }) { EmptyView() }
                    }
                }
                .padding(.horizontal, Metrics.margin)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
        .diskFirstTask(id: selection) {
            let request = selection
            guard let seerr, let season = request.season,
                  let found = try? await seerr.season(request.show, season),
                  !Task.isCancelled, seerr.cache.isValid, selection == request else { return }
            episodePage = (request, found)
        }
    }

    /// « Demander la saison » à côté de son titre ; « Demandée » ou « Disponible » une fois là.
    // Seerr demande saison par saison, pas épisode par épisode : pas de « + » sur les épisodes.
    @ViewBuilder private var seasonRequest: some View {
        if let season, !available || shown.status < 5 {
            let open = shown.requestableSeasons.contains { $0.seasonNumber == season } && !requestedSeasons.contains(season)
            let there = (shown.mediaInfo?.seasons ?? []).contains { $0.seasonNumber == season && $0.status >= 4 }
            Button { request([season]) } label: {
                GlassPill(open ? "Demander" : there ? "Disponible" : "Demandée", systemImage: open ? "plus" : there ? "checkmark" : "clock")
                    .opacity(open ? 1 : 0.6)
            }
            .pillButton()
            .clickDisabled(!open)
            .fixedSize()
        }
    }
    #endif

    private var director: SeerrMedia.Member? { shown.credits?.crew?.first { $0.job == "Director" } }

    /// Où en est la demande, dit en clair.
    private var requestLabel: String {
        if requested { return "Demande envoyée" }
        switch shown.status {
        case 2: return "En attente de validation"
        case 3: return "En cours d'ajout"
        case 4: return "Demander la suite"
        default: return shown.kind == "tv" && shown.requestableSeasons.count > 1 ? "Tout demander" : "Demander"
        }
    }

    /// « 2026 • 2 h 1 » pour un film, « 2024 • 3 saisons » pour une série.
    private var facts: [String] {
        let minutes = shown.runtime ?? shown.episodeRunTime?.first
        return [
            shown.year,
            shown.kind == "tv" ? shown.numberOfSeasons.map { $0 > 1 ? "\($0) saisons" : "1 saison" } : nil,
            minutes.flatMap { $0 > 0 ? (Double($0) * 60).duration : nil },
        ].compactMap(\.self)
    }

    private var score: Int? { shown.voteAverage.flatMap { $0 > 0 ? Int(($0 * 10).rounded()) : nil } }

    private var info: [(label: String, value: String)] {
        let companies = (shown.kind == "tv" ? shown.networks : shown.productionCompanies) ?? []
        let original = shown.originalTitle ?? shown.originalName
        return [
            companies.isEmpty ? nil : (shown.kind == "tv" ? "Chaîne" : "Studio", companies.prefix(3).map(\.name).joined(separator: ", ")),
            (shown.releaseDate ?? shown.firstAirDate)?.longDate.map { (shown.kind == "tv" ? "Première diffusion" : "Date de sortie", $0) },
            shown.certification.map { ("Évaluation de l'âge", $0) },
            original.flatMap { $0 != shown.displayTitle ? ("Titre original", $0) : nil },
        ].compactMap(\.self)
    }


    private func request(_ seasons: [Int]? = nil) {
        if let seasons { chosen = Set(seasons) }
        let asked = chosen
        // Toutes : « all », pour que Seerr suive aussi les saisons à venir.
        let all = chosen.count == shown.requestableSeasons.count
        Task {
            do {
                try await seerr?.request(shown, seasons: all ? [] : asked.sorted())
                requestedSeasons.formUnion(asked)
                // Une saison seule ne vaut pas toute la série : « Demander » en haut reste là pour le reste.
                if all || shown.kind != "tv" { requested = true }
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
