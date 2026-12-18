import Foundation

/// Les titres accessibles au profil, dans l'ordre de la série ou de la collection.
nonisolated struct PlaybackSequence: Sendable {
    let title: String
    let items: [Item]
    let currentIndex: Int
    private static let fields = "Overview,PlayAccess"

    var next: Item? {
        items.indices.contains(currentIndex + 1) ? items[currentIndex + 1] : nil
    }

    init?(title: String, items: [Item], current: Item) {
        var seen = Set<String>()
        let available = items.filter {
            $0.type == current.type && $0.locationType != "Virtual" && $0.isPlaceHolder != true
                && $0.playAccess != "None" && seen.insert($0.id).inserted
        }
        guard available.count > 1, let index = available.firstIndex(where: { $0.id == current.id }) else { return nil }
        self.title = title
        self.items = available
        currentIndex = index
    }

    static func load(for item: Item, jellyfin: Jellyfin, seerr: Seerr?) async -> PlaybackSequence? {
        guard !Task.isCancelled, jellyfin.cache.isValid else { return nil }
        if item.type == "Episode", let series = item.seriesId {
            // Toutes les saisons, sans charger les pistes de chaque épisode.
            guard let episodes = try? await jellyfin.list("Shows/\(series)/Episodes", [
                "userId": jellyfin.userId, "isMissing": "false", "fields": fields
            ]) else { return nil }
            return Self(title: item.seriesName ?? episodes.first?.seriesName ?? "Épisodes", items: episodes, current: item)
        }
        guard item.type == "Movie" else { return nil }
        // Jellyfin 12 connaît les collections d'un titre. Préférer une saga identifiée
        // par TMDB à une sélection thématique et garder l'ordre choisi sur le serveur.
        let collections = try? await jellyfin.list("Items/\(item.id)/Collections", [
            "userId": jellyfin.userId, "fields": "ProviderIds"
        ])
        var boxes = (collections ?? []).filter { $0.type == "BoxSet" }
        var film = item
        if collections == nil, !Task.isCancelled {
            // Sur les anciens serveurs, chercher uniquement la collection dont
            // l'identifiant TMDB est inscrit dans la fiche du film.
            if film.providerIds == nil, let detail = try? await jellyfin.item(item.id) { film = detail }
            if let id = film.providerIds?.first(where: { $0.key.lowercased() == "tmdbcollection" })?.value,
               let tmdb = Int(id), !Task.isCancelled {
                let catalog = try? await jellyfin.items([
                    "includeItemTypes": "BoxSet", "fields": "ProviderIds",
                    "enableImages": "false", "enableUserData": "false"
                ])
                boxes = (catalog ?? []).filter { $0.type == "BoxSet" && $0.tmdbID == tmdb }
            }
        }
        for box in boxes.sorted(by: { $0.tmdbID != nil && $1.tmdbID == nil }) {
            guard !Task.isCancelled, jellyfin.cache.isValid else { return nil }
            if let films = try? await jellyfin.items([
                "parentId": box.id, "recursive": "false", "includeItemTypes": "Movie", "fields": fields
            ]), let sequence = Self(title: box.title, items: films, current: item) {
                return sequence
            }
        }
        guard let seerr, !Task.isCancelled, jellyfin.cache.isValid else { return nil }
        return try? await saga(for: film, jellyfin: jellyfin, seerr: seerr)
    }

    /// Si le serveur n'expose pas la collection, Seerr en donne l'ordre de sortie.
    /// Seul Jellyfin décide quels films sont visibles par ce profil.
    private static func saga(for item: Item, jellyfin: Jellyfin, seerr: Seerr) async throws -> PlaybackSequence? {
        let film = item.tmdbID == nil ? try await jellyfin.item(item.id) : item
        guard let tmdb = film.tmdbID,
              let collection = try await seerr.details(kind: "movie", id: tmdb).collection,
              let id = collection.id else { return nil }
        let parts = try await seerr.collection(id)
        guard parts.contains(where: { $0.id == tmdb }) else { return nil }
        let ids = parts.compactMap { $0.id == tmdb ? film.id : $0.mediaInfo?.jellyfinMediaId }
        guard ids.count > 1 else { return nil }
        let films = try await jellyfin.items([
            "ids": ids.joined(separator: ","), "includeItemTypes": "Movie",
            "fields": fields + ",ProviderIds"
        ])
        return Self(title: collection.name, parts: parts, available: films, current: film)
    }

    init?(title: String, parts: [SeerrMedia], available: [Item], current: Item) {
        // Les identifiants Jellyfin renvoyés par Seerr peuvent avoir des tirets.
        // Croiser les identifiants TMDB des résultats du profil, indépendamment de leur ordre.
        let byTMDB = Dictionary(available.compactMap { movie in movie.tmdbID.map { ($0, movie) } },
                                uniquingKeysWith: { first, _ in first })
        func date(_ part: SeerrMedia) -> String {
            guard let date = part.releaseDate, !date.isEmpty else { return "9999" }
            return date
        }
        let ordered = parts.sorted { date($0) < date($1) }
        self.init(title: title, items: ordered.compactMap { byTMDB[$0.id] }, current: current)
    }
}
