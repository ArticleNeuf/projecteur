import SwiftUI

/// L'accueil façon app TV : une affiche en grand, puis « Reprendre », « À suivre » et
/// les derniers ajouts de chaque bibliothèque.
struct HomeView: View {
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.navigationAvatar) private var avatar
    @Environment(Session.self) private var session
    // nil tant que rien n'est arrivé : un squelette tient la place.
    @State private var featured: [Item]?
    @State private var resume: [Item]?
    @State private var nextUp: [Item]?
    @State private var latest: [(library: Item, items: [Item])]?
    @State private var error: (any Error)?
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
                    ServerUnavailable(error, retry: load, logout: session.logoutToLogin)
                }
            }
            .padding(.bottom, Metrics.margin)
        }
        .fullBleed(featured?.isEmpty != true)
        .diskFirstTask(id: session.companions) { await load() }
        .refreshable { await load() }
        .reloadOnPlayback { await load() }
        #if !os(tvOS)
        .rootPageHeader("Accueil", brand: .projecteur, hero: true, showsAction: !Metrics.wide) {
            let names = ([session.userName] + session.companions.map(\.userName)).joined(separator: " + ")
            avatar.menu("Réglages et téléchargements", account: names, together: !session.companions.isEmpty) {
                Button("Réglages", systemImage: "gearshape") { settings = true }
                NavigationLink(value: DownloadsRoute()) { Label("Téléchargements", systemImage: "arrow.down.circle") }
            }
        }
        .floatingBack(false)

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
        let group = session.companions
        let others = session.companionClients.map(\.jellyfin)
        if let found = await resume {
            let items = await Self.together(found, others) { try await $0.resume() }
            guard !Task.isCancelled, group == session.companions else { return }
            self.resume = items
        }
        if let found = await nextUp {
            let items = await Self.together(found, others) { try await $0.nextUp() }
            guard !Task.isCancelled, group == session.companions else { return }
            self.nextUp = items
        }
        do {
            self.latest = try await latest
            error = nil
        } catch is CancellationError {
        } catch {
            // Depuis le disque, l'absence de réponse gardée n'est pas une panne.
            guard !fromDisk else { return }
            self.error = error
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
                PlayButton(item: item)
                #if os(tvOS)
                RoundButton(symbol: "info.circle", label: "Voir la fiche") { open(item) }
                #endif
                ItemMenuButton(item: item)
            }
        }
    }
}

/// L'épisode et le temps restant suivent la même règle de reprise que le lecteur.
struct PlayButton: View {
    let item: Item
    var audio: Int?
    var subtitle: Int?
    @Environment(\.jellyfin) private var jellyfin
    @State private var next: Item?

    private var target: Item? { item.type == "Series" || item.type == "Season" ? next : item }
    private var episode: String? { target?.episodeLabel }
    private var isResume: Bool {
        guard let target else { return false }
        return PlaybackPosition.resume(target.resumeSeconds, duration: target.runtime) > 0
    }

    private var remaining: String? {
        guard isResume, let target, target.runtime > 0 else { return nil }
        return (target.runtime - target.resumeSeconds).duration
    }

    var body: some View {
        button
            .echoPrimaryButton()
            .font(.headline)
            .controlSize(.large)
            .pointer(loading: item.isFolder && next == nil)
            .task(id: item.id) { await findNext() }
            .reloadOnPlayback { await findNext() }
    }

    private var button: some View {
        Button {
            if let target { PlayerController.play(target, with: jellyfin, audio: audio, subtitle: subtitle) }
        } label: {
            HStack(spacing: 10) {
                if isResume, let progress = target?.progress {
                    ZStack {
                        Circle().stroke(lineWidth: 3).opacity(0.22)
                        Circle().trim(from: 0, to: progress)
                            .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "play.fill").imageScale(.small)
                    }
                    .frame(width: ringSize, height: ringSize)
                } else {
                    Image(systemName: "play.fill")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(isResume ? "Reprendre" : "Lire")
                    if episode != nil || remaining != nil {
                        Text([episode, remaining.map { "Reste \($0)" }].compactMap { $0 }.joined(separator: " • "))
                            .font(.caption.weight(.semibold)).monospacedDigit()
                    }
                }
            }
            .foregroundStyle(Color.brandContent)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(minWidth: isResume || episode != nil ? nil : 120, minHeight: 34)
        }
        .accessibilityLabel([isResume ? "Reprendre" : "Lire", episode, target?.title].compactMap { $0 }.joined(separator: " "))
        .accessibilityValue(remaining.map { "Temps restant, \($0)" } ?? "")
        .disabled(target == nil)
    }

    #if os(tvOS)
    private let ringSize: CGFloat = 52
    #else
    @ScaledMetric(relativeTo: .headline) private var ringSize: CGFloat = 30
    #endif

    /// Pour une série : l'épisode à suivre, sinon le tout premier.
    private func findNext() async {
        guard item.type == "Series" || item.type == "Season" else { return }
        let series = item.seriesId ?? item.id
        next = try? await jellyfin.nextUp(series: series).first
        if next == nil { next = try? await jellyfin.episodes(series, limit: 1).first }
    }
}
