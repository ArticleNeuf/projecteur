import SwiftUI

/// La bibliothèque, rangée comme la discothèque de Platine : les rayons en haut, puis les
/// derniers arrivés. Sur Apple TV, Films et Séries sont des onglets.
struct LibraryHome: View {
    @Environment(\.jellyfin) private var jellyfin
    @State private var recent: [Item]?
    @State private var isAdmin = false
    @State private var admin = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                #if os(tvOS)
                Text("Bibliothèque").font(.largeTitle.bold()).padding(.horizontal, Metrics.margin)
                #else
                // Le titre et l'administration sur une ligne, avec de l'air au-dessus.
                PageTitle("Bibliothèque") {
                    if isAdmin { HeaderButton("shield", label: "Admin") { admin = true } }
                }
                .padding(.horizontal, Metrics.margin)
                #endif
                VStack(spacing: 0) {
                    NavigationLink(value: LibraryRoute(type: "Movie")) { LibraryCategory("Films", "film") }
                    NavigationLink(value: LibraryRoute(type: "Series")) { LibraryCategory("Séries", "tv") }
                    // Sur iPhone, Suivis n'a pas d'onglet : il est ici, avec la bibliothèque.
                    NavigationLink(value: FollowingRoute()) { LibraryCategory("Suivis", "heart") }
                }
                .buttonStyle(.plain).pointer()
                .padding(.horizontal, Metrics.margin)

                if recent?.isEmpty != true {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Fraîchement sortis").font(.display(Metrics.shelfTitle, relativeTo: .title3)).padding(.horizontal, Metrics.margin)
                        if let recent { PosterGrid(items: recent) } else { SkeletonGrid(count: 12) }
                    }
                }
            }
            .padding(.vertical)
        }
        .underEmptyBar()
        // Comme les contrôles de la discothèque dans Platine : l'administration du serveur, pour un admin.
        .titleAfterHeader("Bibliothèque", after: 60)
        .sheet(isPresented: $admin) { AdminView() }
        .task {
            isAdmin = await jellyfin.isAdmin()
            #if DEBUG
            // `-debugAdmin YES` : l'administration ouverte au lancement, pour les captures.
            if UserDefaults.standard.bool(forKey: "debugAdmin") { admin = isAdmin }
            #endif
        }
        .navigationDestination(for: LibraryRoute.self) { route in
            LibraryView(type: route.type, title: route.type == "Movie" ? "Films" : "Séries").pageBackground().compactTitle(pushed: true)
        }
        .diskFirstTask { await load() }
        .refreshable { await load() }
        .reloadOnPlayback { await load() }
    }

    private func load() async {
        let found = try? await jellyfin.items([
            "includeItemTypes": "Movie,Series", "sortBy": "DateCreated", "sortOrder": "Descending", "limit": "24",
            "fields": "", "enableImageTypes": "Primary",
        ])
        if let found { recent = found } else if !Jellyfin.fromDisk { recent = recent ?? [] }
    }
}

struct FollowingRoute: Hashable {}

struct LibraryRoute: Hashable {
    let type: String
}

/// Tous les films ou toutes les séries, toutes bibliothèques confondues. Par titre, rangés par
/// lettre avec la réglette de Platine ; la grille ne crée que les affiches à l'écran.
struct LibraryView: View {
    let type: String
    let title: String
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.openItem) private var open
    /// Toute la bibliothèque, dans l'ordre demandé ; le genre se filtre ici, sans requête.
    @State private var catalogue: Catalogue?
    @State private var display = LibraryDisplayStore<Display>()
    private var cachedGenres: [String] { catalogue?.genres ?? [] }
    private var loaded: Bool { display.value != nil || loadError != nil }
    private var empty: Bool { catalogue?.items.isEmpty ?? true }
    @State private var loadError: String?
    @State private var generation = 0
    /// Par titre d'abord, avec la réglette, comme les albums de Platine ; un tri par bibliothèque.
    @AppStorage private var sort: Sort
    /// Choisir de nouveau le tri en cours l'inverse, comme dans l'app TV.
    @AppStorage private var ascending: Bool
    @State private var genre: String?
    /// « Pas vus » ou « Vus » ; vide : tout. Retenu par bibliothèque, comme le tri.
    @AppStorage private var watched: String
    /// Le champ de l'en-tête : filtre les titres déjà chargés, sans requête.
    @State private var query = ""
    /// Par titre, année ou note : la grille d'un seul tenant, ou en sections.
    @AppStorage private var sectioned: Bool

    /// `genre` : la liste ouverte déjà filtrée (une tuile « Explorer » de la recherche).
    init(type: String, title: String, genre: String? = nil) {
        self.type = type
        self.title = title
        _genre = State(initialValue: genre)
        _sort = AppStorage(wrappedValue: .name, "sort-\(type)")
        _ascending = AppStorage(wrappedValue: true, "ascending-\(type)")
        _watched = AppStorage(wrappedValue: "", "watched-\(type)")
        #if os(tvOS)
        _sectioned = AppStorage(wrappedValue: false, "sectioned-\(type)")
        #else
        // Avant, par titre, c'était toujours les sections par lettre et leur réglette.
        _sectioned = AppStorage(wrappedValue: true, "sectioned-\(type)")
        #endif
    }

    nonisolated enum Sort: String, CaseIterable, Sendable {
        case added = "DateCreated", name = "SortName", year = "ProductionYear", rating = "CommunityRating"
        var label: String {
            switch self { case .added: "Ajout récent"; case .name: "Titre"; case .year: "Année"; case .rating: "Note" }
        }
        var symbol: String {
            switch self { case .added: "clock"; case .name: "textformat"; case .year: "calendar"; case .rating: "star" }
        }
    }

    nonisolated private struct Order: Equatable, Sendable {
        let sort: Sort
        let ascending: Bool
    }

    nonisolated private struct Catalogue: Sendable {
        let revision = UUID()
        let order: Order
        let fromDisk: Bool
        let items: [Item]
        let index: [LetterSection<Item>]
        let genres: [String]
    }

    nonisolated private struct Filter: Equatable, Sendable {
        let revision: UUID?
        let genre: String?
        let watched: String
        let search: String
        let sectioned: Bool
    }

    nonisolated private struct Display: Sendable {
        let filter: Filter
        let isEmpty: Bool
        let letters: [LetterSection<Item>]
        let groups: [(title: String?, items: [Item])]
    }

    private var order: Order { Order(sort: sort, ascending: ascending) }
    private var filter: Filter {
        Filter(revision: catalogue?.revision, genre: genre, watched: watched,
               search: query.trimmingCharacters(in: .whitespaces), sectioned: sectioned)
    }

    @concurrent private static func makeDisplay(_ catalogue: Catalogue, _ filter: Filter) async -> Display {
        let unfiltered = filter.genre == nil && filter.watched.isEmpty && filter.search.isEmpty
        func matches(_ item: Item) -> Bool {
            (filter.genre.map { item.genres?.contains($0) == true } ?? true)
                && (filter.watched.isEmpty || item.played == (filter.watched == "played"))
                && (filter.search.isEmpty || item.title.localizedStandardContains(filter.search))
        }
        #if !os(tvOS)
        if filter.sectioned, catalogue.order.sort == .name, catalogue.order.ascending, !catalogue.index.isEmpty {
            let letters = unfiltered ? catalogue.index : Alphabet.filtered(catalogue.index, including: matches)
            return Display(filter: filter, isEmpty: letters.isEmpty, letters: letters, groups: [])
        }
        #endif
        let items = unfiltered ? catalogue.items : catalogue.items.filter(matches)
        let groups = buildGroups(items, sectioned: filter.sectioned, sort: catalogue.order.sort)
        return Display(filter: filter, isEmpty: items.isEmpty, letters: [], groups: groups)
    }

    private func choose(_ new: Sort) {
        if sort == new { ascending.toggle() } else { sort = new; ascending = new == .name }
    }

    var body: some View {
        content
            #if os(tvOS)
            .navigationTitle(genre ?? title)
            #else
            .collectionHeader(title, query: $query,
                              prompt: type == "Movie" ? "Rechercher dans les films" : type == "Series" ? "Rechercher dans les séries" : "Rechercher") {
                sortMenu
                if sort != .added {
                    CollectionModeButton(sectioned: $sectioned, base: .grid)
                }
            } below: {
                genreChips
            }
            #endif
            .task(id: filter) {
                guard let catalogue, display.value?.filter != filter else { return }
                let requested = filter
                await display.update { await Self.makeDisplay(catalogue, requested) }
            }
            .task(id: order) { await changeOrder() }
            .refreshable { await load() }
            .reloadOnPlayback { await load() }
    }

    @ViewBuilder private var content: some View {
        #if os(tvOS)
        // Comme la bibliothèque de l'app TV : les tris et les genres en liste étroite à gauche, sous
        // l'onglet, et la grille de petites affiches sur tout le reste.
        TVFilterPage {
            Section {
                ForEach(Sort.allCases, id: \.self) { option in
                    Button { genre = nil; choose(option) } label: {
                        FilterRow(title: option.label, symbol: option.symbol) {
                            if genre == nil, sort == option {
                                Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            // Comme les puces de l'iPhone et du Mac : un second clic relâche le filtre.
            Section {
                ForEach([("Pas vus", "unplayed", "eye.slash"), ("Vus", "played", "eye")], id: \.1) { name, value, symbol in
                    Button { watched = watched == value ? "" : value } label: {
                        FilterRow(title: name, symbol: symbol) {
                            if watched == value { Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            } header: {
                FilterTitle("Vus")
            }
            if !cachedGenres.isEmpty {
                Section {
                    ForEach(cachedGenres, id: \.self) { name in
                        Button { genre = name } label: {
                            FilterRow(title: name, symbol: Self.symbol(genre: name)) {
                                if genre == name { Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } header: {
                    FilterTitle("Genres")
                }
            }
        } content: {
            Group {
                if let loadError, empty {
                    CollectionStatus.failed("Impossible de charger la bibliothèque", description: loadError)
                } else if loaded, empty {
                    CollectionStatus.empty("Bibliothèque vide", systemImage: "square.stack")
                } else if loaded {
                    // Grille ou sections en haut à droite ; rien à regrouper par ajout.
                    PosterGridTV(sections: display.value?.groups ?? [], size: Self.tvPoster,
                                 toggle: sort == .added ? nil : .init(title: sectioned ? "Sections" : "Grille",
                                                                     symbol: sectioned ? "rectangle.grid.1x2" : "square.grid.3x3") { sectioned.toggle() },
                                 prefetch: { jellyfin.poster($0) }, select: { open($0) }) { item, focused in
                        ItemCard(item: item, size: Self.tvPoster, focused: focused).environment(\.jellyfin, jellyfin)
                    }
                    .padding(.top, -PosterGridStrip.height)
                } else {
                    ScrollView { SkeletonGrid(count: 24).padding(.vertical) }
                }
            }
        }
        #else
        if !loaded {
            ScrollView { SkeletonGrid(count: 24, layout: Self.gridLayout).padding(.vertical) }
                .scrollIndicators(.never)
        } else if display.value?.isEmpty != false {
            ScrollView { Color.clear.frame(height: 1) }
                .overlay {
                    if empty, let loadError {
                        CollectionStatus.failed("Impossible de charger la bibliothèque", description: loadError)
                    } else if empty {
                        CollectionStatus.empty("Bibliothèque vide", systemImage: "square.stack")
                    } else {
                        CollectionStatus.filtered { query = ""; watched = ""; genre = nil }
                    }
                }
        } else if let visibleSections = display.value?.letters, !visibleSections.isEmpty {
            LetterGrid(visibleSections, layout: Self.gridLayout, titleSize: Metrics.shelfTitle) {
                ItemCard(item: $0, size: Self.poster)
            }
        } else {
            ScrollView {
                MediaGrid(layout: Self.gridLayout) {
                    MediaSections(display.value?.groups ?? [], titleSize: Metrics.shelfTitle) { item in
                        ItemCard(item: item, size: Self.poster)
                    }
                }
                .padding(.vertical)
            }
            .scrollIndicators(.never)
        }
        #endif
    }

    /// La grille d'un seul tenant, ou des sections qui se suivent dans l'ordre du tri : la lettre,
    /// l'année, la note (arrondie à l'unité).
    nonisolated private static func buildGroups(_ items: [Item], sectioned: Bool, sort: Sort) -> [(title: String?, items: [Item])] {
        guard sectioned, sort != .added else { return [(nil, items)] }
        var found: [(title: String?, items: [Item])] = []
        for item in items {
            let title: String
            switch sort {
            case .name: title = Alphabet.letter(of: item.title)
            case .year: title = item.productionYear.map(String.init) ?? "Sans année"
            case .rating: title = item.communityRating.map { "★ \(Int($0))" } ?? "Sans note"
            case .added: title = ""
            }
            if found.last?.title == title { found[found.count - 1].items.append(item) } else { found.append((title, [item])) }
        }
        return found
    }

    #if os(tvOS)
    /// Six affiches par ligne, aussi grandes que la place le permet.
    static let tvPoster: CGFloat = 186

    /// Une icône par genre (noms de Jellyfin en français et en anglais) ; les masques sinon.
    static func symbol(genre: String) -> String {
        switch genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) {
        case "action": "flame"
        case "aventure", "adventure", "action & adventure": "map"
        case "animation": "paintpalette"
        case "comedie", "comedy": "face.smiling"
        case "crime": "magnifyingglass"
        case "documentaire", "documentary": "video"
        case "drame", "drama": "theatermasks"
        case "familial", "family", "kids": "figure.2.and.child.holdinghands"
        case "fantastique", "fantasy", "sci-fi & fantasy": "sparkles"
        case "guerre", "war", "war & politics": "shield"
        case "histoire", "history": "building.columns"
        case "horreur", "horror": "eye"
        case "musique", "music", "musical": "music.note"
        case "mystere", "mystery": "questionmark.circle"
        case "romance": "heart"
        case "science-fiction", "science fiction": "atom"
        case "thriller", "suspense": "bolt"
        case "telefilm", "tv movie": "tv"
        case "western": "sun.dust"
        case "reality", "telerealite": "person.2"
        case "news", "talk": "mic"
        default: "film"
        }
    }
    #endif

    #if !os(tvOS)
    /// « Titre ↑ » : le tri en cours en clair ; le rechoisir inverse l'ordre. Le titre commence de A à Z,
    /// le reste du plus récent (ou mieux noté) au moins.
    private var sortMenu: some View {
        SortMenu(Sort.allCases.map { SortOption($0, $0.label, symbol: $0.symbol, ascendingFirst: $0 == .name) },
                 selection: $sort, ascending: $ascending)
    }

    /// « Pas vus » et « Vus » fixes à gauche ; les genres défilent à côté, « Tous » d'abord, la puce
    /// choisie pleine, comme l'app TV.
    private var genreChips: some View {
        FilterBar {
            watchedChip("Pas vus", "unplayed")
            watchedChip("Vus", "played")
        } scrolling: {
            chip("Tous", nil)
            ForEach(cachedGenres, id: \.self) { chip($0, $0) }
        }
    }

    /// Un second appui relâche le filtre.
    private func watchedChip(_ name: String, _ value: String) -> some View {
        FilterChip(name, selected: watched == value) { watched = watched == value ? "" : value }
    }

    private func chip(_ name: String, _ value: String?) -> some View {
        FilterChip(name, selected: genre == value) { genre = value }
    }

    /// Les affiches de bibliothèque sont plus petites que celles des rayons.
    static let poster: CGFloat = Metrics.wide ? 150 : 98
    static var gridLayout: MediaGridLayout {
        PosterGrid.layout(size: poster, margin: Screen.listMargin)
    }
    #endif

    // ponytail: toute la bibliothèque d'un coup (quelques Mo pour 5 000 titres) ; paginer
    // avec startIndex/limit si de très grosses bibliothèques rament.
    private func changeOrder() async {
        let requested = order
        if let catalogue, catalogue.order.sort == requested.sort,
           catalogue.order.ascending != requested.ascending, !catalogue.items.isEmpty {
            generation &+= 1
            let ticket = generation
            let reversed = await Self.reversed(catalogue, order: requested)
            guard !Task.isCancelled, generation == ticket, requested == order, jellyfin.cache.isValid else { return }
            self.catalogue = reversed
            // Inverser le tri annule aussi la tâche qui devait actualiser la copie locale.
            if catalogue.fromDisk { await load() }
            return
        }
        await CachedLoad.run { await load() }
    }

    @concurrent private static func reversed(_ catalogue: Catalogue, order: Order) async -> Catalogue {
        let items = Array(catalogue.items.reversed())
        var letters = catalogue.index
        #if !os(tvOS)
        if order.sort == .name && order.ascending && letters.isEmpty {
            letters = Alphabet.sections(items) { $0.title }
        }
        #endif
        return Catalogue(order: order, fromDisk: catalogue.fromDisk,
                         items: items, index: letters, genres: catalogue.genres)
    }

    private func load() async {
        generation &+= 1
        let ticket = generation
        let requested = order
        let requestedSort = requested.sort
        let requestedAscending = requested.ascending
        do {
            let found = try await jellyfin.items([
                "includeItemTypes": type, "sortBy": requestedSort.rawValue + ",SortName",
                "sortOrder": requestedAscending ? "Ascending" : "Descending", "fields": "Genres", "enableImageTypes": "Primary",
            ])
            let (letters, genreList) = await Self.prepare(found, needsIndex: requestedSort == .name && requestedAscending)
            guard !Task.isCancelled, generation == ticket, requested == order, jellyfin.cache.isValid else { return }
            catalogue = Catalogue(order: requested, fromDisk: Jellyfin.fromDisk,
                                  items: found, index: letters, genres: genreList)
            loadError = nil
        } catch {
            guard !Jellyfin.fromDisk, !Task.isCancelled, generation == ticket else { return }
            loadError = error.localizedDescription
        }
    }

    @concurrent
    private static func prepare(_ items: [Item], needsIndex: Bool) async -> ([LetterSection<Item>], [String]) {
        var genreSet = Set<String>()
        for item in items {
            if let genres = item.genres { genreSet.formUnion(genres) }
        }
        let sortedGenres = genreSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #if !os(tvOS)
        let letters = needsIndex ? Alphabet.sections(items) { $0.title } : []
        return (letters, sortedGenres)
        #else
        return ([], sortedGenres)
        #endif
    }

}
