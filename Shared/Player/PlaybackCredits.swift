import Foundation

/// Une seule rangée pour les personnes et les sociétés de la fiche du titre.
nonisolated struct PlaybackCredits: Sendable {
    struct Entry: Hashable, Sendable {
        enum Kind: Sendable { case cast, director, writer, studio, network }
        let name: String
        let role: String?
        let image: URL?
        let kind: Kind
        var isCompany: Bool { kind == .studio || kind == .network }
    }

    let entries: [Entry]
    let title: String

    static func load(for item: Item, jellyfin: Jellyfin, seerr: Seerr?) async -> PlaybackCredits {
        let episode = item.type == "Episode"
        let needsDetails = item.people == nil || item.studios == nil || (!episode && seerr != nil && item.tmdbID == nil)
        let details = needsDetails ? try? await jellyfin.item(item.id) : nil
        let shown = details ?? item
        var series: Item?
        if episode, let id = shown.seriesId ?? item.seriesId, !Task.isCancelled,
           seerr != nil || shown.studios?.isEmpty != false || !hasCast(shown) {
            series = try? await jellyfin.item(id)
        }
        var companies: [SeerrMedia.Named] = []
        if let seerr, let tmdb = episode ? series?.tmdbID : shown.tmdbID, !Task.isCancelled,
           let metadata = try? await seerr.details(kind: episode ? "tv" : "movie", id: tmdb) {
            companies = (episode ? metadata.networks : metadata.productionCompanies) ?? []
        }
        return Self(item: shown, series: series, companies: companies, jellyfin: jellyfin)
    }

    private static func hasCast(_ item: Item) -> Bool {
        item.people?.contains { $0.type == "Actor" && $0.name?.isEmpty == false } == true
    }

    init(item: Item, series: Item? = nil, companies: [SeerrMedia.Named] = [], jellyfin: Jellyfin) {
        let people = (item.people ?? []).filter { $0.name?.isEmpty == false }
        var cast = people.filter { $0.type == "Actor" || $0.type == "GuestStar" }
        // Une fiche d'épisode peut ne citer que les invités. Seuls les acteurs
        // réguliers de la série complètent alors la distribution de l'épisode.
        if item.type == "Episode", !Self.hasCast(item) {
            cast += (series?.people ?? []).filter { $0.type == "Actor" && $0.name?.isEmpty == false }
        }
        let directors = people.filter { $0.type == "Director" }
        let writers = people.filter { $0.type == "Writer" }
        let credits = Dictionary(grouping: cast + directors + writers, by: \.id)
        var seen = Set<String>()
        // La réalisation reste visible dès l'ouverture, même avec 25 acteurs.
        let crew = (directors + writers).filter { seen.insert($0.id).inserted }.prefix(12)
        let actors = cast.prefix(25)
        let ordered = Array(actors.prefix(3)) + Array(crew) + Array(actors.dropFirst(3))
        seen.removeAll()
        var result: [Entry] = []
        for person in ordered where seen.insert(person.id).inserted {
            guard let name = person.name, let roles = credits[person.id] else { continue }
            var labels: [String] = []
            for role in roles where role.type == "Actor" || role.type == "GuestStar" {
                if let part = role.role, !part.isEmpty, !labels.contains(part) { labels.append(part) }
            }
            let directs = roles.contains { $0.type == "Director" }
            let writes = roles.contains { $0.type == "Writer" }
            if directs { labels.append(writes ? "Réalisation et scénario" : "Réalisation") }
            else if writes { labels.append("Scénario") }
            let photo = Demo.isDemo(jellyfin.server) ? nil : jellyfin.image(person.id, width: 300)
            result.append(Entry(name: name, role: labels.isEmpty ? nil : labels.joined(separator: " · "),
                                image: photo, kind: directs ? .director : writes ? .writer : .cast))
        }

        let network = item.type == "Episode" && !companies.isEmpty
        let kind = network ? "Chaîne" : "Studio"
        var companies = companies
        if companies.isEmpty {
            let studios = item.studios?.isEmpty == false ? item.studios : series?.studios
            companies = (studios ?? []).compactMap(\.name).map { SeerrMedia.Named(id: nil, name: $0) }
        }
        var added = Set<String>()
        for company in companies where !company.name.isEmpty && added.insert(company.name).inserted {
            let logo = company.id.flatMap {
                SeerrCompany(id: $0, name: company.name, logoPath: company.logoPath).logo
            }
            result.append(Entry(name: company.name, role: kind, image: logo, kind: network ? .network : .studio))
        }
        entries = result
        if cast.isEmpty && crew.isEmpty { title = added.isEmpty ? "" : kind + (added.count > 1 ? "s" : "") }
        else if cast.isEmpty { title = "Équipe" }
        else { title = crew.isEmpty && added.isEmpty ? "Distribution" : "Distribution et équipe" }
    }
}
