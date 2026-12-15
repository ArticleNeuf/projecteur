#if !os(tvOS)
import SwiftUI

/// Les téléchargements, ouverts depuis la bibliothèque (ou d'office, hors ligne).
struct DownloadsRoute: Hashable {}

/// Ce qui se lit sans réseau. Comme Films, Séries et Demandes : le même en-tête, des puces Tout /
/// Films / Séries puis les genres, en grille d'affiches ou en liste.
struct DownloadsView: View {
    @State private var downloads = Downloads.shared
    @Environment(\.jellyfin) private var jellyfin
    @State private var query = ""
    /// "Movie", "Series" (les épisodes) ; vide : tout.
    @State private var kind = ""
    @State private var genre: String?
    /// Par titre, ou dans l'ordre des téléchargements (les plus récents d'abord).
    @AppStorage("downloadsByTitle") private var byTitle = false
    @AppStorage("downloadsAscending") private var ascending = false
    @AppStorage("downloadsAsList") private var asList = true

    private typealias Entry = Downloads.Entry
    @State private var unassigned: Entry?
    @State private var conflict = false

    private func name(_ entry: Entry) -> String { entry.item.seriesName ?? entry.item.title }

    private func shown(_ catalogue: [Entry]) -> [Entry] {
        let search = query.trimmingCharacters(in: .whitespaces)
        let found = catalogue.reversed().filter { entry in
            (kind.isEmpty || (kind == "Movie") == (entry.item.type == "Movie"))
                && (genre.map { entry.item.genres?.contains($0) == true } ?? true)
                && (search.isEmpty || name(entry).localizedStandardContains(search) || entry.item.title.localizedStandardContains(search))
        }
        guard byTitle else { return ascending ? found.reversed() : found }
        return found.sorted {
            let order = name($0).localizedStandardCompare(name($1))
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private let rowLayout = CollectionRowLayout.landscape

    var body: some View {
        let server = DownloadID.serverKey(jellyfin.server)
        let catalogue = downloads.entries.filter { $0.server == nil || $0.server == server }
        let entries = shown(catalogue)
        let genres = Set(catalogue.flatMap { $0.item.genres ?? [] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        CollectionPage("Téléchargements", items: entries, status: pageStatus(entries, empty: catalogue.isEmpty),
                       query: $query, prompt: "Rechercher dans les téléchargements",
                       recent: "Récents", byTitle: $byTitle, ascending: $ascending, asList: $asList,
                       layout: LibraryView.gridLayout, format: .poster, rowLayout: rowLayout) {
            if !catalogue.isEmpty {
                if genres.isEmpty {
                    FilterBar { types }
                } else {
                    FilterBar { types } scrolling: {
                        FilterChip("Tous les genres", selected: genre == nil) { genre = nil }
                        ForEach(genres, id: \.self) { name in FilterChip(name, selected: genre == name) { genre = name } }
                    }
                }
            }
        } row: { entry in
            button(entry) { row(entry) }
        } card: { entry in
            button(entry) { card(entry) }
        }
        .onAppear { downloads.reconcileFiles() }
        .alert("Associer ce téléchargement au serveur actuel ?", isPresented: Binding(
            get: { unassigned != nil }, set: { if !$0 { unassigned = nil } }
        ), presenting: unassigned) { entry in
            Button("Associer") {
                guard downloads.attach(entry, to: jellyfin.server) else { conflict = true; return }
                if let attached = downloads.entry(entry.item.id, on: jellyfin.server), attached.done {
                    open(attached)
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: { entry in
            Text("Cet ancien téléchargement ne précise pas son serveur. Confirmez que « \(name(entry)) » provient de \(server).")
        }
        .alert("Association impossible", isPresented: $conflict) {
            Button("OK") {}
        } message: {
            Text("Vérifiez que le téléchargement existe encore et que ce titre n’est pas déjà téléchargé sur ce serveur.")
        }
    }

    @ViewBuilder private var types: some View {
        FilterChip("Tout", selected: kind.isEmpty) { kind = "" }
        FilterChip("Films", selected: kind == "Movie") { kind = "Movie" }
        FilterChip("Séries", selected: kind == "Series") { kind = "Series" }
    }

    private func pageStatus(_ entries: [Entry], empty: Bool) -> CollectionStatus {
        if empty {
            return .empty("Aucun téléchargement", systemImage: "arrow.down.circle",
                          description: "Téléchargez un film ou un épisode depuis sa fiche pour le regarder sans réseau.")
        }
        if entries.isEmpty { return .filtered { query = ""; kind = ""; genre = nil } }
        return .content
    }

    private func open(_ entry: Entry) {
        if entry.done {
            PlayerController.play(entry.item, with: jellyfin)
        } else if entry.error != nil {
            Task { await downloads.start(entry.item, with: jellyfin) }
        }
    }

    /// Lire ce qui est fini ; supprimer, ou réessayer ce qui a échoué, au clic droit (appui long).
    private func button(_ entry: Entry, @ViewBuilder label: () -> some View) -> some View {
        Button {
            if entry.server == nil { unassigned = entry }
            else if entry.done { open(entry) }
        } label: { label() }
            .buttonStyle(.plain).pointer()
            .rowActions(inList: false) {
                if entry.server == nil {
                    Button("Associer au serveur", systemImage: "link") { unassigned = entry }
                } else if entry.error != nil {
                    Button("Réessayer", systemImage: "arrow.clockwise") { open(entry) }
                }
                Button("Supprimer", systemImage: "trash", role: .destructive) { downloads.delete(entry.id) }
            }
    }

    /// « S1 · É2 · Titre » sous le nom de la série ; l'erreur ou la progression ensuite.
    @ViewBuilder private func details(_ entry: Entry) -> some View {
        if entry.server == nil {
            Label("Serveur à confirmer", systemImage: "link").font(.caption).foregroundStyle(.secondary)
        }
        if entry.item.type == "Episode" {
            Text([entry.item.episodeLabel, entry.item.title].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
        if let error = entry.error {
            Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
        } else if !entry.done {
            ProgressView(value: entry.progress)
        }
    }

    private func row(_ entry: Entry) -> some View {
        MediaRow(title: name(entry), spacing: rowLayout.spacing) {
            rowLayout.thumbnail(Artwork(url: entry.server == nil ? nil : jellyfin.landscape(entry.item), size: max(rowLayout.width, rowLayout.height)))
        } detail: {
            details(entry)
        }
    }

    private func card(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(url: entry.server == nil ? nil : jellyfin.poster(entry.item), size: LibraryView.poster * 1.5)
                .frame(width: LibraryView.poster, height: LibraryView.poster * 1.5)
                .clipShape(.rect(cornerRadius: Metrics.corner))
            Text(name(entry)).font(.subheadline.weight(.medium)).oneLine()
            details(entry)
        }
        .frame(width: LibraryView.poster, alignment: .leading)
        .contentShape(.rect)
    }
}

/// Télécharger, la progression, puis « téléchargé » (appui pour supprimer).
struct DownloadButton: View {
    let item: Item
    @State private var downloads = Downloads.shared
    @Environment(\.jellyfin) private var jellyfin

    var body: some View {
        let entry = downloads.entry(item.id, on: jellyfin.server)
        Menu {
            if entry == nil || entry?.error != nil {
                Button("Télécharger", systemImage: "arrow.down.circle") { Task { await downloads.start(item, with: jellyfin) } }
            } else if let entry {
                Button(entry.done ? "Supprimer le téléchargement" : "Annuler le téléchargement",
                       systemImage: "trash", role: .destructive) { downloads.delete(entry.id) }
            }
        } label: {
            if let entry, !entry.done, entry.error == nil {
                ProgressView(value: entry.progress).progressViewStyle(.circular)
            } else {
                Image(systemName: entry?.done == true ? "arrow.down.circle.fill" : "arrow.down.circle")
            }
        }
        .buttonStyle(.glass).pointer()
        .glassLabel()
    }
}
#endif
