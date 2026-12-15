import SwiftUI
import Synchronization

// MARK: Suivre

/// « Suivre » / « Suivi » : une personne, un studio ou une chaîne, pour voir ses nouveaux projets
/// dans Suivis.
struct FollowButton: View {
    let followed: Followed
    @State private var follows = Follows.shared

    var body: some View {
        let on = follows.contains(followed)
        // Le même bouton que « Lire » dans les en-têtes de l'accueil et des fiches (`PlayButton`).
        Button { withAnimation(.snappy(duration: 0.2)) { follows.toggle(followed) } } label: {
            Label(on ? "Suivi" : "Suivre", systemImage: on ? "heart.fill" : "heart").lineLimit(1)
                .padding(.horizontal, 14).frame(minWidth: 130, minHeight: 34)
        }
        .font(.headline)
        .buttonStyle(.glass).pointer()
        .glassLabel()
        .controlSize(.large)
        .accessibilityLabel(on ? "Ne plus suivre \(followed.name)" : "Suivre \(followed.name)")
    }
}

// MARK: Studios et chaînes

/// La fiche d'un studio (ses films) ou d'une chaîne (ses séries), par son identifiant TMDB.
struct StudioRoute: Hashable {
    let id: Int
    let name: String
    var network = false
}

struct StudioView: View {
    let route: StudioRoute
    @Environment(\.seerr) private var seerr
    @State private var company: SeerrCompany?
    @State private var upcoming: [SeerrMedia]?
    @State private var recent: [SeerrMedia]?
    @State private var popular: [SeerrMedia]?

    private var kind: String { route.network ? "tv" : "movies" }
    private var followed: Followed {
        Followed(kind: route.network ? .network : .studio, tmdb: route.id, name: company?.name ?? route.name, imagePath: company?.logoPath)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing * 2) {
                // Le logo en blanc, en grand, le nom et Suivre dessous.
                VStack(alignment: .leading, spacing: 18) {
                    LogoImage(url: company?.logo, maxPixels: 900) {
                        Text(company?.name ?? route.name).font(.display(Metrics.heroTitle, relativeTo: .largeTitle))
                    }
                    .frame(maxWidth: 360, maxHeight: 120, alignment: .leading)
                    HStack(spacing: 14) {
                        Text(route.network ? "Chaîne" : "Studio").font(.headline).foregroundStyle(.secondary)
                        FollowButton(followed: followed)
                    }
                }
                .padding(.horizontal, Metrics.margin)
                .padding(.top, 70)

                shelf("À venir", upcoming, subtitle: "Annoncés, pas encore sortis")
                shelf("Récents", recent, subtitle: "Sortis ces six derniers mois")
                shelf("Populaires", popular, more: SeerrList(title: company?.name ?? route.name, path: "\(kind)/\(route.network ? "network" : "studio")/\(route.id)"))
            }
            .padding(.bottom, Metrics.margin)
        }
        .navigationTitle(company?.name ?? route.name)
        #if !os(tvOS)
        .toolbar(removing: .title)
        #endif
        .task { await load() }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ media: [SeerrMedia]?, subtitle: String? = nil, more: SeerrList? = nil) -> some View {
        if let media {
            if !media.isEmpty {
                Shelf(title: title, subtitle: subtitle, more: more) { ForEach(media, id: \.presentationID) { ReleaseCard(media: $0) } }
            }
        } else {
            SkeletonShelf()
        }
    }

    private func load() async {
        guard let seerr else { return }
        let id = route.id, network = route.network
        async let company = try? network ? seerr.network(id) : seerr.studio(id)
        async let upcoming = try? Releases.of(.init(kind: network ? .network : .studio, tmdb: id, name: "", imagePath: nil),
                                              in: seerr, after: Releases.today)
        async let recent = try? Releases.of(.init(kind: network ? .network : .studio, tmdb: id, name: "", imagePath: nil),
                                            in: seerr, after: Releases.monthsAgo(6))
        async let popular = try? seerr.discover("\(network ? "tv/network" : "movies/studio")/\(id)").media
        self.company = await company
        self.upcoming = (await upcoming ?? []).filter { Releases.date($0) > Releases.today }.sorted { Releases.date($0) < Releases.date($1) }
        self.recent = (await recent ?? []).filter { Releases.date($0) <= Releases.today }
        self.popular = await popular ?? []
    }
}

/// Les studios (un film) ou les chaînes (une série) d'un titre, en logos : chacun ouvre sa fiche.
struct CompaniesShelf: View {
    let companies: [SeerrMedia.Named]
    let network: Bool

    var body: some View {
        let shown = companies.filter { $0.id != nil }
        if !shown.isEmpty {
            Shelf(title: network ? "Chaînes" : "Studios") {
                ForEach(shown, id: \.id) { company in
                    NavigationLink(value: StudioRoute(id: company.id!, name: company.name, network: network)) {
                        CompanyLogo(company: SeerrCompany(id: company.id!, name: company.name, logoPath: company.logoPath))
                    }
                    .cardButton()
                    .accessibilityLabel(company.name)
                }
            }
        }
    }
}

/// Le logo d'une chaîne ou d'un studio, en blanc sur l'indigo de l'app.
struct CompanyLogo: View {
    let company: SeerrCompany

    var body: some View {
        ZStack {
            Color.base300
            LogoImage(url: company.logo, maxPixels: 600) { Text(company.name).font(.headline).multilineTextAlignment(.center) }
                .padding(Metrics.landscape * 0.12)
        }
        .frame(width: Metrics.landscape * 0.8, height: Metrics.landscape * 0.42)
        .clipShape(.rect(cornerRadius: Metrics.corner))
        .overlay(RoundedRectangle(cornerRadius: Metrics.corner).strokeBorder(.white.opacity(0.08)))
    }
}

/// Une affiche du catalogue avec sa date de sortie en entier : « 12 mars 2027 ».
struct ReleaseCard: View {
    let media: SeerrMedia
    /// Une autre date que la première sortie : celle en salle dans un pays.
    var date: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SeerrCard(media: media)
            if let date = Releases.long(date ?? media.releaseDate ?? media.firstAirDate) {
                Text(date).font(.caption.weight(.semibold)).foregroundStyle(Color.brand).lineLimit(1)
                    .frame(width: Metrics.poster, alignment: .leading)
            }
        }
    }
}

// MARK: Les sorties

/// Ce que sortent les personnes, studios et chaînes suivis, par Seerr (TMDB).
enum Releases {
    /// « 2026-12-01 » : les dates de TMDB se comparent comme du texte.
    static var today: String { day(Date()) }
    static func monthsAgo(_ months: Int) -> String { day(Calendar.current.date(byAdding: .month, value: -months, to: Date()) ?? Date()) }
    static func daysAgo(_ days: Int) -> String { day(Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()) }

    private static func day(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().dateSeparator(.dash))
    }

    /// Sans date (annoncé, sans plus) : après tout le reste.
    static func date(_ media: SeerrMedia) -> String { media.releaseDate ?? media.firstAirDate ?? "9999" }

    private static let longCache = Mutex<[String: String?]>([:])

    static func long(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        if let hit = longCache.withLock({ $0[text] }) { return hit }
        let formatted: String?
        if let date = try? Date(text, strategy: .iso8601.year().month().day().dateSeparator(.dash)) {
            formatted = date.formatted(.dateTime.day().month(.wide).year())
        } else {
            formatted = nil
        }
        longCache.withLock { cache in
            if cache.count > 512 { cache.removeAll(keepingCapacity: true) }
            cache[text] = formatted
        }
        return formatted
    }

    /// Les titres d'une personne, d'un studio ou d'une chaîne sortis depuis `after`, ou à venir.
    static func of(_ followed: Followed, in seerr: Seerr, after: String) async throws -> [SeerrMedia] {
        switch followed.kind {
        case .person:
            return try await seerr.credits(person: followed.tmdb).filter { date($0) >= after }
        case .studio:
            // `language: all` : sans lui, Seerr ne garde que la langue de découverte du serveur (le français ici),
            // et A24 n'avait plus aucun film.
            return try await seerr.discover("movies", ["studio": String(followed.tmdb), "language": "all", "primaryReleaseDateGte": after,
                                                      "sortBy": "primary_release_date.desc"]).media
                .map { var media = $0; media.mediaType = "movie"; return media }
        case .network:
            return try await seerr.discover("tv", ["network": String(followed.tmdb), "language": "all", "firstAirDateGte": after,
                                                  "sortBy": "first_air_date.desc"]).media
                .map { var media = $0; media.mediaType = "tv"; return media }
        case .saga:
            return try await seerr.collection(followed.tmdb).filter { date($0) >= after }
        case .show:
            // Ses épisodes ont leur propre rayon dans Suivis.
            return []
        }
    }
}

// MARK: Suivis

/// Comme les Suivis de Platine : qui l'on suit, leurs nouveaux projets (à venir, puis récents), ce
/// qui sort au cinéma, et les favoris de la bibliothèque.
struct FollowingView: View {
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.seerr) private var seerr
    @Environment(\.openItem) private var open
    @State private var follows = Follows.shared
    @State private var favoriteTitles: [FollowSelection.Title]?
    @State private var refreshNumber = 0
    @State private var favoriteSeries: [Item] = []
    @State private var favoriteMovies: [Item] = []
    @State private var favoriteEpisodes: [Item] = []
    @State private var upcoming: [SeerrMedia]?
    @State private var recent: [SeerrMedia]?
    @AppStorage("cinemaRegion") private var region = Cinema.defaultRegion
    /// Les séries suivies (favorites) et leur dernier épisode sorti ce mois-ci, ou leur prochain.
    @State private var newEpisodes: [(series: SeerrMedia, episode: SeerrMedia.Episode)] = []
    @State private var nextEpisodes: [(series: SeerrMedia, episode: SeerrMedia.Episode)] = []
    /// Les prochains volets des sagas des films suivis.
    @State private var sequels: [SeerrMedia] = []
    @State private var favoritesRefresh = RefreshCoordinator()
    @State private var releasesRefresh = RefreshCoordinator()

    private var selection: FollowSelection {
        let all = follows.all
        return FollowSelection(profile: seerr?.cache.revision, favorites: favoriteTitles,
                               shows: all.compactMap { $0.kind == .show ? $0.tmdb : nil },
                               sagas: all.compactMap { $0.kind == .saga ? $0.tmdb : nil },
                               refresh: refreshNumber)
    }

    var body: some View {
        let requested = selection
        FollowingPage(hasItems: !follows.all.isEmpty, subtitle: follows.all.count > 1 ? "\(follows.all.count) suivis" : nil,
                      showsActions: seerr != nil, margin: Metrics.margin, spacing: Metrics.spacing,
                      titleSize: Metrics.shelfTitle) {
            NavigationLink(value: CinemaRoute()) { GlassPill("Au cinéma", systemImage: "ticket") }
                .pillButton()
            CountryMenu { GlassPill(Cinema.name(region), systemImage: "mappin.and.ellipse", menu: true) }
        } items: {
            ForEach(follows.all) { followed in
                Button { show(followed) } label: { bubble(followed) }
                    .cardButton()
                    .accessibilityLabel(followed.name)
            }
        } empty: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Suivez des acteurs, des réalisateurs et des studios").font(.headline)
                Text("Depuis leur fiche (« Suivre ») : leurs prochains projets arriveront ici.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        } content: {
            episodeShelf("Nouveaux épisodes", newEpisodes, subtitle: "Sortis ce mois-ci, dans vos séries suivies")
            episodeShelf("Prochains épisodes", nextEpisodes, subtitle: "Bientôt dans vos séries suivies")
            if !sequels.isEmpty {
                Shelf(title: "Prochains volets", subtitle: "La suite de vos films suivis") { ForEach(sequels) { ReleaseCard(media: $0) } }
            }
            if seerr != nil {
                shelf("À venir", upcoming, subtitle: "Les prochains projets de ceux que vous suivez")
                shelf("Nouveautés", recent, subtitle: "Sortis ces six derniers mois")
            }
            if favoriteTitles != nil {
                ItemShelf(title: "Séries favorites", items: favoriteSeries)
                ItemShelf(title: "Films favoris", items: favoriteMovies)
                ItemShelf(title: "Épisodes favoris", items: favoriteEpisodes, style: .landscape, play: true)
            }
        }
        .diskFirstTask { await favoritesRefresh.run { await loadFavorites() } }
        .task(id: requested) { await loadSeriesAndSagas(requested) }
        .task(id: follows.all) { await releasesRefresh.run { await loadReleases() } }
        .refreshable {
            let previous = selection
            await favoritesRefresh.run { await loadFavorites() }
            if previous == selection { refreshNumber &+= 1 }
            await releasesRefresh.run { await loadReleases() }
        }
        .reloadOnPlayback { await favoritesRefresh.run { await loadFavorites() } }
        #if DEBUG
        // `-debugCinema YES` : la page Au cinéma ouverte au lancement, pour les captures.
        .task { if UserDefaults.standard.bool(forKey: "debugCinema") { open(CinemaRoute()) } }
        #endif
    }

    private func bubble(_ followed: Followed) -> some View {
        VStack(spacing: 8) {
            Group {
                if followed.kind != .studio, followed.kind != .network {
                    Artwork(url: followed.image, size: Metrics.poster * 0.8).clipShape(.circle)
                } else {
                    ZStack {
                        Color.base300
                        LogoImage(url: followed.image, maxPixels: 400) { Text(followed.name).font(.caption.bold()) }.padding(18)
                    }
                    .clipShape(.circle)
                }
            }
            .frame(width: Metrics.poster * 0.8, height: Metrics.poster * 0.8)
            Text(followed.name).font(.subheadline.weight(.medium)).lineLimit(1)
                .frame(width: Metrics.poster * 0.9)
        }
    }

    private func show(_ followed: Followed) {
        switch followed.kind {
        case .person: open(PersonRoute(tmdb: followed.tmdb, name: followed.name))
        case .studio: open(StudioRoute(id: followed.tmdb, name: followed.name))
        case .network: open(StudioRoute(id: followed.tmdb, name: followed.name, network: true))
        case .show: if let media = Seerr.media(kind: "tv", id: followed.tmdb) { open(media) }
        // ponytail: pas de page de saga ; ses volets sont dans « Prochains volets ».
        case .saga: break
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ media: [SeerrMedia]?, subtitle: String) -> some View {
        if let media {
            if !media.isEmpty { Shelf(title: title, subtitle: subtitle) { ForEach(media, id: \.presentationID) { ReleaseCard(media: $0) } } }
        } else {
            SkeletonShelf()
        }
    }

    @ViewBuilder
    private func episodeShelf(_ title: String, _ entries: [(series: SeerrMedia, episode: SeerrMedia.Episode)], subtitle: String) -> some View {
        if !entries.isEmpty {
            Shelf(title: title, subtitle: subtitle) {
                ForEach(entries, id: \.series.id) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        SeerrCard(media: entry.series)
                        Text(Self.caption(entry.episode)).font(.caption.weight(.semibold)).foregroundStyle(Color.brand)
                            .lineLimit(1).frame(width: Metrics.poster, alignment: .leading)
                    }
                }
            }
        }
    }

    /// « S2 · É5 · 12 décembre »
    private static func caption(_ episode: SeerrMedia.Episode) -> String {
        let day = episode.airDate.flatMap { try? Date($0, strategy: .iso8601.year().month().day().dateSeparator(.dash)) }
        return [episode.seasonNumber.map { "S\($0)" }, episode.episodeNumber.map { "É\($0)" },
                day?.formatted(.dateTime.day().month(.wide))].compactMap(\.self).joined(separator: " · ")
    }

    /// Pour chaque série suivie, son dernier et son prochain épisode ; pour chaque film suivi, les volets
    /// de sa saga pas encore sortis. Par Seerr (TMDB), une fiche par titre, en parallèle.
    // ponytail: une requête par favori ; plafonné à 60, regrouper si quelqu'un en suit des centaines.
    private func loadSeriesAndSagas(_ request: FollowSelection) async {
        guard let seerr, request.favorites != nil else { return }
        let today = Releases.today, monthAgo = Releases.daysAgo(30)
        let results = await orderedMap(request.titles, limit: 6) { title in
            try? await seerr.details(kind: title.kind, id: title.tmdb)
        }
        guard !Task.isCancelled, seerr.cache.isValid, request == selection else { return }
        let found = results.compactMap { $0 }
        newEpisodes = found.compactMap { details in
            details.lastEpisodeToAir.flatMap { ($0.airDate ?? "") >= monthAgo ? (details, $0) : nil }
        }.sorted { ($0.episode.airDate ?? "") > ($1.episode.airDate ?? "") }
        nextEpisodes = found.compactMap { details in
            details.nextEpisodeToAir.flatMap { ($0.airDate ?? "") > today ? (details, $0) : nil }
        }.sorted { ($0.episode.airDate ?? "") < ($1.episode.airDate ?? "") }
        let sagas = Set(found.compactMap { $0.collection?.id } + request.sagas)
        let parts = await orderedMap(sagas.sorted(), limit: 6) { saga in
            (try? await seerr.collection(saga)) ?? []
        }
        guard !Task.isCancelled, seerr.cache.isValid, request == selection else { return }
        var seen = Set<Int>()
        sequels = parts.joined().filter { Releases.date($0) > today && seen.insert($0.id).inserted }
            .sorted { Releases.date($0) < Releases.date($1) }
    }

    private func loadFavorites() async {
        // `ProviderIds` : l'identifiant TMDB, pour demander à Seerr les prochains épisodes et volets.
        if let found = try? await jellyfin.items(["filters": "IsFavorite", "includeItemTypes": "Series,Movie,Episode", "sortBy": "SortName",
                                                  "fields": Jellyfin.listFields + ",ProviderIds"]) {
            if !Task.isCancelled {
                favoriteTitles = found.compactMap { item in
                    guard item.type == "Series" || item.type == "Movie", let id = item.tmdbID else { return nil }
                    return FollowSelection.Title(kind: item.type == "Series" ? "tv" : "movie", tmdb: id)
                }
                favoriteSeries = found.filter { $0.type == "Series" }
                favoriteMovies = found.filter { $0.type == "Movie" }
                favoriteEpisodes = found.filter { $0.type == "Episode" }
            }
        } else if !Task.isCancelled, !Jellyfin.fromDisk {
            favoriteTitles = favoriteTitles ?? []
        }
    }

    /// Chaque suivi en parallèle ; un titre partagé (un film d'un réalisateur et de son studio) n'apparaît qu'une fois.
    private func loadReleases() async {
        guard let seerr else { return }
        let followed = follows.all, after = Releases.monthsAgo(6), today = Releases.today
        let batches = await orderedMap(followed, limit: 6) { one in
            (try? await Releases.of(one, in: seerr, after: after)) ?? []
        }
        guard !Task.isCancelled, followed == follows.all else { return }
        let found = batches.joined()
        var seen = Set<String>()
        let unique = found.filter { seen.insert("\($0.kind)-\($0.id)").inserted }
        upcoming = unique.filter { Releases.date($0) > today }.sorted { Releases.date($0) < Releases.date($1) }
        recent = unique.filter { Releases.date($0) <= today }.sorted { Releases.date($0) > Releases.date($1) }
    }
}
