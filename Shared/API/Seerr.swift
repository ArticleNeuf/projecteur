import Coulisse
import Foundation
import SwiftUI

/// Chaque connexion Seerr a son propre stockage de cookies. Une tentative pour un autre compte
/// ne modifie donc pas les demandes du profil actif.
nonisolated final class Seerr: Sendable {
    let server: URL
    let cache: ProfileCache
    private let session: URLSession

    init(server: URL, cache: ProfileCache = ProfileCache(), cookie: String? = nil) {
        self.server = server
        self.cache = cache
        let config = URLSessionConfiguration.ephemeral
        if let cookie, let domain = server.host(),
           let saved = HTTPCookie(properties: [.name: "connect.sid", .value: cookie, .domain: domain, .path: "/"]) {
            config.httpCookieStorage?.setCookie(saved)
        }
        session = URLSession(configuration: config)
    }

    deinit { session.invalidateAndCancel() }

    var cookie: String? {
        session.configuration.httpCookieStorage?.cookies(for: server)?.first { $0.name == "connect.sid" }?.value
    }

    @concurrent
    func data(_ method: String = "GET", _ path: String, _ query: [String: String] = [:], body: sending Any? = nil) async throws -> Data {
        try await response(method, path, query, body: body).data
    }

    @concurrent
    private func response(_ method: String = "GET", _ path: String, _ query: [String: String] = [:], body: sending Any? = nil) async throws -> CachedResponse {
        var components = URLComponents(url: server.appending(path: "api/v1/" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0, value: $1) }.sorted { $0.name < $1.name } }
        // Seerr refuse les caractères que URLComponents laisse passer dans une requête (« ' », « ! »…).
        components.percentEncodedQuery = components.percentEncodedQuery?
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "%=&-._~")))
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await cache.response(for: request, service: "Seerr", fromDisk: CachedLoad.fromDisk) { request in
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Jellyfin.Failure.status(code) }
            return data
        }
    }

    private static let decoder = JSONDecoder()

    @concurrent
    func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        let payload = try await response("GET", path, query)
        return try payload.decode { try Self.decoder.decode(T.self, from: $0) }
    }

    func login(username: String, password: String) async throws {
        _ = try await data("POST", "auth/jellyfin", body: ["username": username, "password": password])
    }

    func isLoggedIn() async -> Bool { (try? await data("GET", "auth/me")) != nil }

    func logout() async { _ = try? await data("POST", "auth/logout", body: [String: String]()) }

    /// Une page de `discover/<path>` (`trending`, `movies`, `tv/upcoming`, `movies/genre/28`…) avec ses
    /// filtres (`sortBy`, `voteCountGte`…), et le nombre de pages.
    func discover(_ path: String, _ query: [String: String] = [:], page: Int = 1) async throws -> (media: [SeerrMedia], pages: Int) {
        let found: Page = try await get("discover/" + path, query.merging(["page": String(page)]) { first, _ in first })
        return (found.results.filter(\.isMedia), found.totalPages ?? 1)
    }

    /// Les genres de films (`movie`) ou de séries (`tv`), avec des images de fond.
    func genres(_ kind: String) async throws -> [SeerrGenre] { try await get("discover/genreslider/\(kind)") }

    func network(_ id: Int) async throws -> SeerrCompany { try await get("network/\(id)") }

    /// Une personne de TMDB : son nom, sa photo, sa biographie.
    func person(_ id: Int) async throws -> SeerrPerson { try await get("person/\(id)") }

    /// Tout ce qu'a fait une personne (identifiant TMDB), devant et derrière la caméra.
    func credits(person: Int) async throws -> [SeerrMedia] {
        let found: Credits = try await get("person/\(person)/combined_credits")
        let crew = found.crew.filter { ["Director", "Screenplay", "Writer", "Creator"].contains($0.job ?? "") }
        var seen = Set<String>()
        return (found.cast + crew).filter(\.isMedia).filter { seen.insert("\($0.kind)-\($0.id)").inserted }
    }

    private struct Credits: Decodable {
        let cast: [SeerrMedia]
        let crew: [SeerrMedia]
    }

    /// `similar` ou `recommendations` d'un titre.
    func related(_ media: SeerrMedia, _ kind: String) async throws -> [SeerrMedia] {
        try await (get("\(media.kind)/\(media.id)/\(kind)") as Page).results.filter(\.isMedia).map {
            var related = $0
            related.mediaType = related.mediaType ?? media.kind
            return related
        }
    }
    func studio(_ id: Int) async throws -> SeerrCompany { try await get("studio/\(id)") }

    /// La même réponse contient les films, les séries et les personnes.
    func searchResults(_ query: String) async throws -> SearchResults {
        try await get("search", ["query": query])
    }

    struct SearchResults: Decodable {
        private(set) var incomplete = false
        var media: [SeerrMedia] = []
        var people: [SeerrPersonHit] = []

        private enum Keys: String, CodingKey { case results, mediaType }

        init(from decoder: Decoder) throws {
            var results = try decoder.container(keyedBy: Keys.self).nestedUnkeyedContainer(forKey: .results)
            var titles = Set<String>()
            var persons = Set<Int>()
            while !results.isAtEnd {
                // Avancer avant le décodage pour isoler une ligne mal formée.
                let item = try results.superDecoder()
                do {
                    let type = try item.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .mediaType)
                    switch type {
                    case "person":
                        let hit = try SeerrPersonHit(from: item)
                        if persons.insert(hit.id).inserted { people.append(hit) }
                    case "movie", "tv", nil:
                        let hit = try SeerrMedia(from: item)
                        if titles.insert(hit.presentationID).inserted { media.append(hit) }
                    default: continue
                    }
                } catch { incomplete = true }
            }
            if incomplete, media.isEmpty, people.isEmpty {
                throw DecodingError.dataCorruptedError(in: results, debugDescription: "Aucun résultat Seerr lisible.")
            }
        }
    }

    /// Les studios dont le nom répond à la recherche, ceux qui ont un logo (les autres sont des
    /// homonymes obscurs). TMDB les donne sans ordre : les trois premières pages, d'un coup.
    func searchCompanies(_ query: String) async throws -> (items: [SeerrCompany], incomplete: Bool) {
        try await Self.companyPages { page in
            let found: Companies = try await self.get("search/company", ["query": query, "page": String(page)])
            return found.results.compactMap { hit in
                hit.logo_path.map { SeerrCompany(id: hit.id, name: hit.name, logoPath: $0) }
            }
        }
    }

    static func companyPages(_ fetch: @escaping @Sendable (Int) async throws -> [SeerrCompany])
        async throws -> (items: [SeerrCompany], incomplete: Bool) {
        let pages = await orderedMap([1, 2, 3]) { page in try? await fetch(page) }
        try Task.checkCancellation()
        let successful = pages.compactMap { $0 }
        guard !successful.isEmpty else { throw URLError(.cannotLoadFromNetwork) }
        var seen = Set<Int>()
        return (successful.joined().filter { seen.insert($0.id).inserted }, successful.count < pages.count)
    }

    /// Seerr renvoie ici la réponse de TMDB telle quelle, en snake_case.
    private struct Companies: Decodable {
        let results: [Hit]
        struct Hit: Decodable { let id: Int; let name: String; let logo_path: String? }
    }

    /// La fiche d'un titre par son identifiant TMDB (`movie` ou `tv`) : un titre de la bibliothèque.
    /// Un titre du catalogue à ouvrir, connu seulement par son identifiant TMDB.
    static func media(kind: String, id: Int) -> SeerrMedia? {
        SeerrMedia(id: id, mediaType: kind)
    }

    func details(kind: String, id: Int) async throws -> SeerrMedia {
        var details: SeerrMedia = try await get("\(kind)/\(id)")
        details.mediaType = kind
        return details
    }

    /// Les épisodes d'une saison, même ceux qu'on n'a pas : leur image, leur titre et leur résumé.
    func season(_ show: Int, _ number: Int) async throws -> [SeerrEpisode] {
        try await (get("tv/\(show)/season/\(number)") as SeasonPage).episodes ?? []
    }

    private struct SeasonPage: Decodable { let episodes: [SeerrEpisode]? }

    /// Les volets d'une saga.
    func collection(_ id: Int) async throws -> [SeerrMedia] {
        try await (get("collection/\(id)") as Parts).parts.map { var part = $0; part.mediaType = "movie"; return part }
    }

    private struct Parts: Decodable { let parts: [SeerrMedia] }

    func details(_ media: SeerrMedia) async throws -> SeerrMedia {
        var details: SeerrMedia = try await get("\(media.kind)/\(media.id)")
        details.mediaType = media.kind
        return details
    }

    /// Mes demandes, les plus récentes d'abord (un admin voit celles de tout le monde).
    func requests() async throws -> [SeerrRequest] {
        try await (get("request", ["take": "50", "skip": "0", "sort": "added", "filter": "all"]) as RequestPage).results
    }

    /// La fiche d'un titre demandé, pour son affiche et son nom.
    func media(_ request: SeerrRequest) async throws -> SeerrMedia {
        var found: SeerrMedia = try await get("\(request.media.mediaType)/\(request.media.tmdbId)")
        found.mediaType = request.media.mediaType
        return found
    }

    private struct RequestPage: Decodable { let results: [SeerrRequest] }

    /// Une série : les saisons choisies, toutes si `seasons` est vide.
    func request(_ media: SeerrMedia, seasons: [Int] = []) async throws {
        var body: [String: Any] = ["mediaType": media.kind, "mediaId": media.id]
        if media.kind == "tv" { body["seasons"] = seasons.isEmpty ? "all" : seasons }
        _ = try await data("POST", "request", body: body)
    }

    private struct Page: Decodable {
        let results: [SeerrMedia]
        let totalPages: Int?
    }
}

nonisolated struct SeerrGenre: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let backdrops: [String]?

    var backdrop: URL? { backdrops?.first.flatMap { URL(string: "https://image.tmdb.org/t/p/w780" + $0) } }
}

/// Une chaîne (Netflix…) ou un studio (Pixar…).
/// Un épisode du catalogue (TMDB).
nonisolated struct SeerrEpisode: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let overview: String?
    let episodeNumber: Int?
    let airDate: String?
    let stillPath: String?
    var still: URL? { stillPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500" + $0) } }
}

nonisolated struct SeerrCompany: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let logoPath: String?

    /// Le logo passé en blanc par TMDB, lisible sur fond sombre.
    var logo: URL? { logoPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500_filter(duotone,ffffff,bababa)" + $0) } }
}

nonisolated struct SeerrMedia: Decodable, Identifiable, Hashable {
    let id: Int
    var mediaType: String?
    let title: String?
    let name: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let firstAirDate: String?
    let voteAverage: Double?
    let voteCount: Int?
    let popularity: Double?
    /// Dans la filmographie d'une personne : son rôle ou son métier.
    let character: String?
    let job: String?
    /// Dans les listes de découverte : les genres, à nommer avec `genres(_:)`.
    let genreIds: [Int]?
    let mediaInfo: Info?
    /// Dans le détail d'une série seulement.
    let seasons: [Season]?
    // Dans le détail seulement.
    let genres: [Named]?
    let runtime: Int?
    let episodeRunTime: [Int]?
    let numberOfSeasons: Int?
    let tagline: String?
    let credits: Credits?
    let relatedVideos: [Video]?
    let keywords: [Named]?
    let productionCompanies: [Named]?
    let networks: [Named]?
    let watchProviders: [Providers]?
    let releases: Releases?
    let contentRatings: ContentRatings?
    let originalTitle: String?
    let originalName: String?
    /// Une série : son dernier épisode sorti et le prochain annoncé.
    let lastEpisodeToAir: Episode?
    let nextEpisodeToAir: Episode?
    /// Un film : sa saga (« Dune », « Harry Potter »…), pour en voir les autres volets.
    let collection: Named?

    init(id: Int, mediaType: String?) {
        self.id = id
        self.mediaType = mediaType
        title = nil; name = nil; overview = nil; posterPath = nil; backdropPath = nil
        releaseDate = nil; firstAirDate = nil; voteAverage = nil; voteCount = nil; popularity = nil
        character = nil; job = nil; genreIds = nil; mediaInfo = nil; seasons = nil; genres = nil
        runtime = nil; episodeRunTime = nil; numberOfSeasons = nil; tagline = nil; credits = nil
        relatedVideos = nil; keywords = nil; productionCompanies = nil; networks = nil
        watchProviders = nil; releases = nil; contentRatings = nil; originalTitle = nil
        originalName = nil; lastEpisodeToAir = nil; nextEpisodeToAir = nil; collection = nil
    }

    struct Episode: Decodable, Hashable {
        let airDate: String?
        let seasonNumber: Int?
        let episodeNumber: Int?
        let name: String?
    }

    struct Named: Decodable, Hashable {
        let id: Int?
        let name: String
        /// Le logo d'un studio ou d'une chaîne ; nil pour un genre ou un mot-clé.
        var logoPath: String? = nil
    }

    struct Credits: Decodable, Hashable {
        let cast: [Member]?
        let crew: [Member]?
    }

    struct Member: Decodable, Hashable {
        let id: Int
        let name: String
        let character: String?
        let job: String?
        let profilePath: String?
        var photo: URL? { profilePath.flatMap { URL(string: "https://image.tmdb.org/t/p/w300" + $0) } }
    }

    struct Video: Decodable, Hashable {
        let key: String?
        let name: String?
        let site: String?
        let type: String?
        var youtube: (watch: URL, thumbnail: URL)? {
            guard site == "YouTube", let key,
                  let watch = URL(string: "https://www.youtube.com/watch?v=" + key),
                  let thumbnail = URL(string: "https://img.youtube.com/vi/\(key)/hqdefault.jpg") else { return nil }
            return (watch, thumbnail)
        }
    }

    struct Providers: Decodable, Hashable {
        let region: String?
        let flatrate: [Provider]?

        enum CodingKeys: String, CodingKey {
            case region = "iso_3166_1", flatrate
        }
    }

    struct Provider: Decodable, Hashable {
        let id: Int
        let name: String
        let logoPath: String?
        var logo: URL? { logoPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w154" + $0) } }
    }

    struct Releases: Decodable, Hashable {
        let results: [Release]?
        struct Release: Decodable, Hashable {
            let region: String?
            let dates: [Dated]?
            enum CodingKeys: String, CodingKey { case region = "iso_3166_1", dates = "release_dates" }
        }
        struct Dated: Decodable, Hashable {
            let certification: String?
            /// 2 : en salle, en sortie limitée ; 3 : en salle ; au-delà, vidéo, télé…
            let type: Int?
            let releaseDate: String?
            enum CodingKeys: String, CodingKey { case certification, type, releaseDate = "release_date" }
        }
    }

    struct ContentRatings: Decodable, Hashable {
        let results: [Rated]?
        struct Rated: Decodable, Hashable {
            let region: String?
            let rating: String?
            enum CodingKeys: String, CodingKey { case region = "iso_3166_1", rating }
        }
    }

    struct Season: Decodable, Hashable {
        let seasonNumber: Int
        let name: String?
        let episodeCount: Int?
    }

    struct Info: Decodable, Hashable {
        /// 1 inconnu, 2 en attente, 3 en cours, 4 partiellement disponible, 5 disponible.
        let status: Int?
        let jellyfinMediaId: String?
        /// L'état saison par saison, pour ne pas redemander ce qui est déjà là.
        let seasons: [SeasonStatus]?
        /// Les demandes en cours : leurs saisons ne sont pas encore dans `seasons`.
        let requests: [Request]?
    }

    struct Request: Decodable, Hashable {
        /// 1 en attente, 2 approuvée, 3 refusée.
        let status: Int
        let seasons: [SeasonStatus]?
    }

    struct SeasonStatus: Decodable, Hashable {
        let seasonNumber: Int
        let status: Int
    }

    /// Les saisons qu'on peut encore demander (hors spéciaux).
    var requestableSeasons: [Season] {
        let requested = (mediaInfo?.requests ?? []).filter { $0.status != 3 }.flatMap { $0.seasons ?? [] }
        let known = Set(((mediaInfo?.seasons ?? []).filter { $0.status >= 2 } + requested).map(\.seasonNumber))
        return (seasons ?? []).filter { $0.seasonNumber > 0 && !known.contains($0.seasonNumber) }
    }

    var isMedia: Bool { mediaType == nil || mediaType == "movie" || mediaType == "tv" }
    var kind: String { mediaType ?? (title != nil ? "movie" : "tv") }
    /// Les films et séries ont des espaces de numérotation distincts dans TMDB.
    var presentationID: String { "\(kind):\(id)" }
    var displayTitle: String { title ?? name ?? "" }
    var year: String? { (releaseDate ?? firstAirDate).flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil } }
    var status: Int { mediaInfo?.status ?? 1 }
    var statusLabel: String? {
        switch status {
        case 2: "En attente"
        case 3: "En cours"
        case 4: "En partie disponible"
        case 5: "Disponible"
        default: nil
        }
    }
    /// Le jour de sa sortie en salle dans un pays (« FR ») : « 2026-12-15 ».
    func theatrical(in region: String) -> String? {
        releases?.results?.first { $0.region == region }?.dates?
            .filter { $0.type == 3 || $0.type == 2 }.compactMap { $0.releaseDate.map { String($0.prefix(10)) } }.min()
    }

    /// L'âge conseillé : celui de la France, sinon des États-Unis.
    var certification: String? {
        let movie = ["FR", "US"].lazy.compactMap { region in
            self.releases?.results?.first { $0.region == region }?.dates?.compactMap(\.certification).first { !$0.isEmpty }
        }.first
        let tv = ["FR", "US"].lazy.compactMap { region in
            self.contentRatings?.results?.first { $0.region == region }?.rating.flatMap { $0.isEmpty ? nil : $0 }
        }.first
        return movie ?? tv
    }

    /// Les plateformes d'abonnement du pays de l'appareil.
    var streamingProviders: [Provider] {
        let region = Locale.current.region?.identifier ?? "FR"
        return watchProviders?.first { $0.region == region }?.flatrate ?? []
    }

    var poster: URL? { posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500" + $0) } }
    var posterLarge: URL? { posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w780" + $0) } }
    var backdrop: URL? { backdropPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w1280" + $0) } }
}

/// Une demande de Seerr : son état, et le titre demandé.
nonisolated struct SeerrRequest: Decodable, Identifiable {
    let id: Int
    /// 1 en attente, 2 approuvée, 3 refusée.
    let status: Int
    let createdAt: String?
    let media: Media
    let requestedBy: Person?

    struct Media: Decodable {
        let tmdbId: Int
        let mediaType: String
        /// 1 inconnu, 2 en attente, 3 en cours, 4 partiellement disponible, 5 disponible.
        let status: Int?
    }

    struct Person: Decodable {
        let displayName: String?
    }

    /// Où en est la demande, dit en clair.
    var label: String {
        if status == 3 { return "Refusée" }
        switch media.status ?? 1 {
        case 5: return "Disponible"
        case 4: return "En partie disponible"
        case 3: return "En cours d'ajout"
        default: return status == 2 ? "Approuvée" : "En attente de validation"
        }
    }

    var color: Color {
        if status == 3 { return .red }
        switch media.status ?? 1 {
        case 5: return .green
        case 3, 4: return .blue
        default: return .orange
        }
    }
}

/// Une personne de TMDB, ouverte depuis une fiche du catalogue.
/// Une personne trouvée par la recherche : son nom, sa photo et son métier.
nonisolated struct SeerrPersonHit: Decodable, Hashable, Identifiable {
    let id: Int
    let mediaType: String?
    let name: String?
    let profilePath: String?
    let knownForDepartment: String?
    var photo: URL? { profilePath.flatMap { URL(string: "https://image.tmdb.org/t/p/w300" + $0) } }

    /// « Acteur », « Réalisation »…
    var role: String? {
        switch knownForDepartment {
        case "Acting": "Acteur"
        case "Directing": "Réalisation"
        case "Writing": "Scénario"
        case "Production": "Production"
        case nil: nil
        default: knownForDepartment
        }
    }
}

nonisolated struct SeerrPerson: Decodable, Hashable {
    let id: Int
    let name: String
    let biography: String?
    let profilePath: String?
    var photo: URL? { profilePath.flatMap { URL(string: "https://image.tmdb.org/t/p/h632" + $0) } }
}
