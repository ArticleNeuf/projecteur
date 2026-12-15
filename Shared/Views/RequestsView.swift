import SwiftUI

struct RequestsRoute: Hashable {}

/// Mes demandes à Seerr : l'affiche, le titre et où en est chacune. Un toucher ouvre la fiche.
struct RequestsView: View {
    @Environment(\.seerr) private var seerr
    @Environment(\.openItem) private var open
    private struct Entry: Identifiable {
        let request: SeerrRequest
        let media: SeerrMedia?
        var id: Int { request.id }
    }

    private let rowLayout = CollectionRowLayout.poster
    @State private var refresh = RefreshCoordinator()
    @State private var requests: [Entry]?
    @State private var shownEntries: [Entry] = []
    @State private var cachedStates: [(label: String, color: Color)] = []
    @State private var error: String?
    /// Un état de demande choisi (à gauche sur Apple TV, en puce ailleurs) ; nil, toutes.
    @State private var status: String?
    /// Le champ de l'en-tête : filtre par titre, sans requête.
    @State private var query = ""
    /// Par titre, ou dans l'ordre des demandes (les plus récentes d'abord).
    @AppStorage("requestsByTitle") private var byTitle = false
    @AppStorage("requestsAscending") private var ascending = false
    /// En liste, comme avant (avec qui a demandé), ou en grille d'affiches.
    @AppStorage("requestsAsList") private var asList = false

    private var filterKey: String { "\(status ?? "")|\(query)|\(byTitle)|\(ascending)" }

    private func recompute() {
        let search = query.trimmingCharacters(in: .whitespaces)
        let found = (requests ?? []).filter { entry in
            (status.map { entry.request.label == $0 } ?? true)
                && (search.isEmpty || entry.media?.displayTitle.localizedStandardContains(search) == true)
        }
        guard byTitle else {
            shownEntries = ascending ? found.reversed() : found
            return
        }
        shownEntries = found.sorted {
            let order = ($0.media?.displayTitle ?? "").localizedStandardCompare($1.media?.displayTitle ?? "")
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private func rebuildStates() {
        cachedStates = (requests ?? []).reduce(into: [(label: String, color: Color)]()) { found, entry in
            if !found.contains(where: { $0.label == entry.request.label }) { found.append((entry.request.label, entry.request.color)) }
        }
    }

    var body: some View {
        #if os(tvOS)
        // Comme Films et Séries : les filtres à gauche (toutes, puis chaque état), la liste à droite.
        TVFilterPage(layout: .list) {
            Button { status = nil } label: {
                FilterRow(title: "Toutes", symbol: "tray.full") {
                    if status == nil { Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary) }
                }
            }
            ForEach(cachedStates, id: \.label) { state in
                Button { status = state.label } label: {
                    FilterRow(title: state.label, symbol: Self.symbol(state.label), tint: state.color) {
                        if status == state.label { Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        } content: {
            list.padding(.horizontal, Metrics.margin)
        }
        #else
        let entries = shownEntries
        CollectionPage("Demandes", items: entries, status: pageStatus(entries),
                       query: $query, prompt: "Rechercher dans les demandes",
                       recent: "Récentes", byTitle: $byTitle, ascending: $ascending, asList: $asList,
                       layout: LibraryView.gridLayout, format: .poster, rowLayout: rowLayout) {
            if !cachedStates.isEmpty {
                FilterBar {
                    FilterChip("Toutes", selected: status == nil) { status = nil }
                    ForEach(cachedStates, id: \.label) { state in
                        FilterChip(state.label, selected: status == state.label, dot: state.color) { status = state.label }
                    }
                }
            }
        } row: { entry in
            row(entry)
        } card: { entry in
            card(entry.request, entry.media)
        }
        .onChange(of: filterKey) { _, _ in recompute() }
        .diskFirstTask { await load() }
        .refreshable { await load() }
        #endif
    }

    private func pageStatus(_ entries: [Entry]) -> CollectionStatus {
        guard seerr != nil else {
            return .disconnected("Seerr n'est pas connecté", description: "Connectez Jellyseerr ou Overseerr dans Comptes et réglages.")
        }
        if let error, requests?.isEmpty != false { return .failed("Seerr injoignable", description: error) }
        guard let requests else { return .loading }
        guard !requests.isEmpty else {
            return .empty("Aucune demande", systemImage: "tray", description: "Demandez un film ou une série depuis Découvrir.")
        }
        if entries.isEmpty { return .filtered { query = ""; status = nil } }
        return .content
    }

    #if !os(tvOS)
    /// L'affiche, le titre et où en est la demande, en couleur.
    private func card(_ request: SeerrRequest, _ media: SeerrMedia?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { if let media { open(media) } } label: {
                Artwork(url: media?.poster, size: LibraryView.poster * 1.5)
                    .frame(width: LibraryView.poster, height: LibraryView.poster * 1.5)
                    .clipShape(.rect(cornerRadius: Metrics.corner))
            }
            .cardButton()
            Text(media?.displayTitle ?? "…").font(.subheadline.weight(.medium)).oneLine()
            Label(request.label, systemImage: "circle.fill")
                .font(.caption.weight(.semibold))
                .labelStyle(StatusLabel(color: request.color))
                .lineLimit(1)
        }
        .frame(width: LibraryView.poster, alignment: .leading)
    }
    #endif

    #if os(tvOS)
    private static func symbol(_ label: String) -> String {
        switch label {
        case "Disponible": "checkmark.circle"
        case "En partie disponible": "circle.lefthalf.filled"
        case "En cours d'ajout": "arrow.down.circle"
        case "Approuvée": "checkmark"
        case "Refusée": "xmark.circle"
        default: "clock"
        }
    }

    private var list: some View {
        let entries = shownEntries
        let state = pageStatus(entries)
        return List {
            if state.isLoading {
                ForEach(0 ..< 8, id: \.self) { _ in rowLayout.skeleton.rowBackground() }
            } else {
                ForEach(entries) { entry in row(entry).rowBackground() }
            }
        }
        .overlay { state }
        .navigationTitle("Demandes")
        .onChange(of: filterKey) { _, _ in recompute() }
        .diskFirstTask { await load() }
        .refreshable { await load() }
    }
    #endif

    private func row(_ entry: Entry) -> some View {
        let request = entry.request
        let media = entry.media
        let subtitle = [request.media.mediaType == "tv" ? "Série" : "Film", media?.year, request.requestedBy?.displayName]
            .compactMap(\.self).joined(separator: " · ")
        return Button { if let media { open(media) } } label: {
            MediaRow(title: media?.displayTitle ?? "…", subtitle: subtitle, spacing: rowLayout.spacing, titleLines: 2) {
                rowLayout.thumbnail(Artwork(url: media?.poster, size: max(rowLayout.width, rowLayout.height)))
            } detail: {
                Label(request.label, systemImage: "circle.fill")
                    .font(.caption.weight(.semibold))
                    .labelStyle(StatusLabel(color: request.color))
            }
        }
        .buttonStyle(.plain).pointer()
    }

    /// Les demandes, puis leurs fiches en parallèle ; une fiche manquante n'efface pas la liste.
    private func load() async {
        await refresh.run { await readRequests() }
    }

    private func readRequests() async {
        guard let seerr else { return }
        let fromDisk = Jellyfin.fromDisk
        do {
            var ids = Set<Int>()
            let found = try await seerr.requests().filter { ids.insert($0.id).inserted }
            var keys = Set<String>()
            let distinct = found.filter { keys.insert($0.mediaKey).inserted }
            let details = await orderedMap(distinct) { request in
                (request.mediaKey, try? await seerr.media(request))
            }
            var media: [String: SeerrMedia] = [:]
            for (key, value) in details { media[key] = value }
            guard !Task.isCancelled else { return }
            // Une fiche momentanément indisponible garde son titre et sa vignette.
            let previous = Dictionary((requests ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            requests = found.map { request in
                let old = previous[request.id]
                let sameMedia = old?.request.media.tmdbId == request.media.tmdbId
                    && old?.request.media.mediaType == request.media.mediaType
                return Entry(request: request, media: media[request.mediaKey] ?? (sameMedia ? old?.media : nil))
            }
            rebuildStates()
            recompute()
            error = nil
        } catch is CancellationError {
        } catch {
            guard !fromDisk, !Task.isCancelled else { return }
            self.error = error.localizedDescription
            requests = requests ?? []
            rebuildStates()
            recompute()
        }
    }
}

private extension SeerrRequest {
    nonisolated var mediaKey: String { "\(media.mediaType):\(media.tmdbId)" }
}

/// Une pastille de couleur devant l'état.
private struct StatusLabel: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(color)
            configuration.title.foregroundStyle(color)
        }
    }
}
