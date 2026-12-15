import SwiftUI

/// L'accueil façon app TV : une affiche en grand, puis « Reprendre », « À suivre » et
/// les derniers ajouts de chaque bibliothèque.
struct HomeView: View {
    @Environment(\.jellyfin) private var jellyfin
    // nil tant que rien n'est arrivé : un squelette tient la place.
    @State private var featured: [Item]?
    @State private var resume: [Item]?
    @State private var nextUp: [Item]?
    @State private var latest: [(library: Item, items: [Item])]?
    @State private var error: String?
    @State private var settings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing * 2) {
                if let featured {
                    if !featured.isEmpty { Hero(items: featured) }
                } else {
                    SkeletonHero()
                }
                if let resume {
                    ItemShelf(title: "Continuer à regarder", subtitle: "Vos films et séries en cours", items: resume, style: .landscape, play: true)
                } else {
                    SkeletonShelf(style: .landscape)
                }
                if let nextUp {
                    ItemShelf(title: "À suivre", subtitle: "Les prochains épisodes de vos séries", items: nextUp, style: .landscape, play: true)
                }
                if let latest {
                    ForEach(latest, id: \.library.id) { shelf in
                        ItemShelf(title: "Ajouts récents · \(shelf.library.title)", subtitle: "Arrivés dernièrement sur le serveur", items: shelf.items)
                    }
                } else {
                    SkeletonShelf()
                    SkeletonShelf()
                }
                if let error {
                    EmptyState("Serveur injoignable", systemImage: "wifi.exclamationmark", description: Text(error))
                }
            }
            .padding(.bottom, Metrics.margin)
        }
        .fullBleed(featured?.isEmpty != true)
        .diskFirstTask { await load() }
        .refreshable { await load() }
        .reloadOnPlayback { await load() }
        #if !os(tvOS)
        // Le titre n'apparaît dans la barre qu'une fois l'en-tête dépassé.
        .titleAfterHeader("Accueil")
        .floatingBack(false)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        // Comme Platine : le compte et les téléchargements derrière l'avatar ; sur Apple TV, Réglages est un onglet.
        .toolbar {
            // Sur iPad et Mac, le compte et les téléchargements sont dans la barre latérale.
            if !Metrics.wide { ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Réglages", systemImage: "gearshape") { settings = true }
                    NavigationLink(value: DownloadsRoute()) { Label("Téléchargements", systemImage: "arrow.down.circle") }
                } label: {
                    Image(systemName: "person.crop.circle")
                }
                .accessibilityLabel("Réglages et téléchargements")
            } }
        }

        #if DEBUG
        // `-debugAccount YES` : la page Compte ouverte au lancement, pour les captures.
        .task { if UserDefaults.standard.bool(forKey: "debugAccount") { settings = true } }
        #endif
        .sheet(isPresented: $settings) {
            NavigationStack {
                SettingsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { settings = false } } }
            }
        }
        #endif
    }

    /// Chaque rayon s'affiche dès qu'il arrive ; un rayon en panne ne retient pas les autres, et ne
    /// remplace jamais par du vide ce qu'on avait déjà.
    private func load() async {
        let fromDisk = Jellyfin.fromDisk
        async let resume = try? jellyfin.resume()
        async let nextUp = try? jellyfin.nextUp()
        async let featured = try? jellyfin.items(["includeItemTypes": "Movie,Series", "sortBy": "DateCreated",
                                                  "sortOrder": "Descending", "imageTypes": "Backdrop", "limit": "8",
                                                  "fields": Jellyfin.listFields + ",Genres,OfficialRating", "isPlayed": "false"])
        async let latest = Self.latest(jellyfin)
        if let found = await featured { self.featured = found }
        // Ensemble : les rayons de chacun réunis, ceux du premier profil d'abord.
        let others = Session.shared.companionClients.map(\.jellyfin)
        if let found = await resume { self.resume = await Self.together(found, others) { try await $0.resume() } }
        if let found = await nextUp { self.nextUp = await Self.together(found, others) { try await $0.nextUp() } }
        do {
            self.latest = try await latest
            error = nil
        } catch is CancellationError {
        } catch {
            // Depuis le disque, l'absence de réponse gardée n'est pas une panne.
            guard !fromDisk else { return }
            self.error = error.localizedDescription
            self.featured = self.featured ?? []
            self.resume = self.resume ?? []
            self.latest = self.latest ?? []
        }
    }

    /// Un rayon et ceux des autres profils, sans doublon, chargés en parallèle.
    private static func together(_ lead: [Item], _ others: [Jellyfin], _ fetch: @escaping @Sendable (Jellyfin) async throws -> [Item]) async -> [Item] {
        guard !others.isEmpty else { return lead }
        let batches = await orderedMap(others) { other in
            (try? await fetch(other)) ?? []
        }
        var all = lead
        var seen = Set(lead.map(\.id))
        for batch in batches {
            for item in batch where seen.insert(item.id).inserted { all.append(item) }
        }
        return all
    }

    /// Les derniers ajouts de chaque bibliothèque, toutes en même temps.
    @concurrent
    private static func latest(_ jellyfin: Jellyfin) async throws -> [(library: Item, items: [Item])] {
        let libraries = try await jellyfin.views().filter { ["movies", "tvshows"].contains($0.collectionType ?? "") }
        return await withTaskGroup(of: (Int, Item, [Item]).self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask { (index, library, (try? await jellyfin.latest(in: library.id)) ?? []) }
            }
            var found: [(Int, Item, [Item])] = []
            for await shelf in group { found.append(shelf) }
            return found.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
    }
}

/// L'en-tête de l'accueil : le composant de Découvrir, avec le logo et « Lire ».
struct Hero: View {
    let items: [Item]
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.openItem) private var open

    var body: some View {
        Carousel(items: items) { item, inset in
            // Une scène : l'affiche porte déjà le titre, qui doublerait le logo.
            HeroLayout(image: jellyfin.backdrop(item) ?? jellyfin.poster(item), info: Array((item.genres ?? []).prefix(2)),
                       certification: item.officialRating, overview: item.overview, inset: inset, open: { open(item) }) {
                TitleLogo(item: item, height: Metrics.wide ? 120 : Metrics.landscape * 0.38, alignment: Metrics.wide ? .bottomLeading : .center)
            } actions: {
                PlayButton(item: item, prominent: false)
                ItemMenuButton(item: item)
            }
        }
    }
}

/// « Lire », « Reprendre · 42 min » ou « Lire S2 · É3 » pour une série.
struct PlayButton: View {
    let item: Item
    var audio: Int?
    var subtitle: Int?
    /// Beige sur l'accueil ; en verre sombre sur une fiche, comme ses voisins.
    var prominent = true
    @Environment(\.jellyfin) private var jellyfin
    @State private var next: Item?

    private var target: Item? { item.type == "Series" || item.type == "Season" ? next : item }

    var body: some View {
        if prominent {
            button
                .buttonStyle(.glassProminent).pointer(loading: item.isFolder && next == nil)
                .tint(Color.brand)
                // Le beige du faisceau ne se lit qu'avec un texte sombre.
                .foregroundStyle(Color.brandContent)
        } else {
            button
                .font(.headline)
                .buttonStyle(.glass).pointer(loading: item.isFolder && next == nil)
                .glassLabel()
                .controlSize(.large)
        }
    }

    private var button: some View {
        Button {
            if let target { PlayerController.play(target, with: jellyfin, audio: audio, subtitle: subtitle) }
        } label: {
            if !prominent, let target, let progress = target.progress {
                // « ▶ ━━━━── 41 min » : où l'on en est, et ce qui reste.
                HStack(spacing: 10) {
                    Image(systemName: "play.fill")
                    ProgressView(value: progress).tint(.white).frame(width: 70)
                    Text((target.runtime - target.resumeSeconds).duration).monospacedDigit()
                }
                .padding(.horizontal, 14).frame(minHeight: 34)
            } else if prominent {
                Label(label, systemImage: "play.fill").frame(minWidth: 120)
            } else {
                Label(label, systemImage: "play.fill").lineLimit(1)
                    .padding(.horizontal, 14).frame(minWidth: 130, minHeight: 34)
            }
        }
        .disabled(target == nil)
        .task(id: item.id) { await findNext() }
        .reloadOnPlayback { await findNext() }
    }

    private var label: String {
        guard let target else { return "Lire" }
        let episode = target.type == "Episode" && target.id != item.id ? " \(target.episodeLabel ?? "")" : ""
        if target.resumeSeconds > 0 {
            return "Reprendre\(episode) · \((target.runtime - target.resumeSeconds).duration)"
        }
        return "Lire\(episode)"
    }

    /// Pour une série : l'épisode à suivre, sinon le tout premier.
    private func findNext() async {
        guard item.type == "Series" || item.type == "Season" else { return }
        let series = item.seriesId ?? item.id
        next = try? await jellyfin.nextUp(series: series).first
        if next == nil { next = try? await jellyfin.episodes(series, limit: 1).first }
    }
}
