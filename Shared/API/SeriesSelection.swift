import Foundation

/// Une sélection distincte par profil, y compris si deux serveurs ont les mêmes identifiants.
nonisolated struct SeasonSelection<Show: Equatable, Season: Equatable>: Equatable {
    let profile: UUID?
    let show: Show
    let season: Season?
    var refresh = 0
}

nonisolated struct FollowSelection: Equatable {
    struct Title: Hashable {
        let kind: String
        let tmdb: Int
    }

    let profile: UUID?
    /// nil tant que Jellyfin n’a pas répondu, [] si seuls les suivis Seerr comptent.
    let favorites: [Title]?
    let shows: [Int]
    let sagas: [Int]
    let refresh: Int

    var titles: [Title] {
        var seen = Set<Title>()
        let all = (favorites ?? []) + shows.map { Title(kind: "tv", tmdb: $0) }
        return Array(all.filter { seen.insert($0).inserted }.prefix(60))
    }
}
