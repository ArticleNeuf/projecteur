import Coulisse
import Foundation
import Synchronization
import UIKit

/// Le client Jellyfin (10.9+, routes `/UserItems`, `/Items/Latest`…). Sans état :
/// le jeton et l'utilisateur viennent de `Session`.
nonisolated struct Jellyfin {
    let server: URL
    var token: String?
    var userId: String = ""
    var cache = ProfileCache()
    var isCompanion = false

    enum Failure: LocalizedError {
        case status(Int)
        var errorDescription: String? {
            switch self {
            case .status(401): "Identifiants refusés par le serveur."
            case .status(let code): "Le serveur a répondu \(code)."
            }
        }
    }

    /// Le nom de l'appareil, lu une fois sur le fil principal au lancement (`UIDevice` n'y est lisible que là).
    nonisolated(unsafe) static var deviceName = "Apple"

    static let deviceId: String = {
        if let id = UserDefaults.standard.string(forKey: "deviceId") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "deviceId")
        return id
    }()

    var authorization: String {
        // Jellyfin 10.9 et 10.10 identifient la session de lecture par client et appareil.
        // Un autre profil ne doit pas prendre la place de celui qui reçoit le flux HLS.
        let device = isCompanion ? Self.deviceId + "-" + userId : Self.deviceId
        var header = #"MediaBrowser Client="Projecteur", Device="\#(Self.deviceName)", DeviceId="\#(device)", Version="1.0""#
        if let token { header += #", Token="\#(token)""# }
        return header
    }

    // MARK: Requêtes

    /// Le serveur répond-il, en quelques secondes ? Sinon l'app s'ouvre sur les téléchargements.
    func isReachable() async -> Bool {
        let request = URLRequest(url: server.appending(path: "System/Ping"), timeoutInterval: 4)
        return ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200
    }

    static var fromDisk: Bool { CachedLoad.fromDisk }

    /// Réseau et décodage hors du fil principal : le défilement ne les attend jamais.
    @concurrent
    func data(_ method: String = "GET", _ path: String, _ query: [String: String?] = [:], body: sending Any? = nil) async throws -> Data {
        try await response(method, path, query, body: body).data
    }

    @concurrent
    private func response(_ method: String = "GET", _ path: String, _ query: [String: String?] = [:], body: sending Any? = nil,
                          timeout: TimeInterval = 60) async throws -> CachedResponse {
        var components = URLComponents(url: server.appending(path: path), resolvingAgainstBaseURL: false)!
        let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        if !items.isEmpty { components.queryItems = items.sorted { $0.name < $1.name } }
        var request = URLRequest(url: components.url!, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await cache.response(for: request, service: "Jellyfin", fromDisk: CachedLoad.fromDisk) { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Failure.status(code) }
            return data
        }
    }

    @concurrent
    func get<T: Decodable>(_ path: String, _ query: [String: String?] = [:]) async throws -> T {
        let payload = try await response("GET", path, query)
        return try payload.decode { try Self.decoder.decode(T.self, from: $0) }
    }

    func list(_ path: String, _ query: [String: String?] = [:]) async throws -> [Item] {
        try await (get(path, query) as Items).items
    }

    @concurrent
    func post<T: Decodable>(_ path: String, _ query: [String: String?] = [:], body: sending Any? = nil) async throws -> T {
        try Self.decoder.decode(T.self, from: await data("POST", path, query, body: body ?? [String: String]()))
    }

    /// Jellyfin parle en PascalCase : `RunTimeTicks` devient `runTimeTicks`.
    /// Attention, les clés des dictionnaires (`ImageTags`) passent aussi en minuscule.
    private static let keyCache = Mutex<[String: AnyKey]>([:])

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { keys in
            let key = keys.last!.stringValue
            guard let first = key.utf8.first else { return AnyKey(stringValue: key) }
            // Fast-path : déjà en minuscule ou non-majuscule ASCII.
            if first < 65 || first > 90 { return AnyKey(stringValue: key) }
            return keyCache.withLock { cache in
                if let cached = cache[key] { return cached }
                var bytes = Array(key.utf8)
                bytes[0] = first &+ 32
                let converted = AnyKey(stringValue: String(decoding: bytes, as: UTF8.self))
                if cache.count < 1024 { cache[key] = converted }
                return converted
            }
        }
        return decoder
    }()

    private struct AnyKey: CodingKey, Sendable {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    // MARK: Administration

    /// Vrai pour un administrateur du serveur : la roue des réglages s'affiche.
    func isAdmin() async -> Bool {
        ((try? await get("Users/Me") as AdminUser)?.policy?.isAdministrator) == true
    }

    func systemInfo() async throws -> SystemInfo { try await get("System/Info") }
    func libraries() async throws -> [VirtualFolder] { try await get("Library/VirtualFolders") }
    func users() async throws -> [AdminUser] { try await get("Users") }
    func sessions() async throws -> [SessionInfo] { try await get("Sessions", ["activeWithinSeconds": "960"]) }
    func tasks() async throws -> [TaskInfo] { try await get("ScheduledTasks", ["isHidden": "false"]) }

    func refreshLibraries() async throws { _ = try await data("POST", "Library/Refresh") }
    func runTask(_ id: String) async throws { _ = try await data("POST", "ScheduledTasks/Running/\(id)") }
    func restart() async throws { _ = try await data("POST", "System/Restart") }

    /// La configuration du serveur telle quelle : on n'en change que quelques clés, le reste repart intact.
    func configuration() async throws -> Data { try await data("GET", "System/Configuration") }
    func saveConfiguration(_ json: Data) async throws {
        guard let object = try JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        _ = try await data("POST", "System/Configuration", body: object)
    }

    // MARK: Connexion

    func authenticate(username: String, password: String) async throws -> AuthResult {
        try await post("Users/AuthenticateByName", body: ["Username": username, "Pw": password])
    }

    func quickConnectInitiate() async throws -> QuickConnect { try await post("QuickConnect/Initiate") }
    func quickConnectState(_ secret: String) async throws -> QuickConnect { try await get("QuickConnect/Connect", ["Secret": secret]) }
    func quickConnectAuthenticate(_ secret: String) async throws -> AuthResult {
        try await post("Users/AuthenticateWithQuickConnect", body: ["Secret": secret])
    }

    // MARK: Bibliothèque

    static let listFields = "Overview,PrimaryImageAspectRatio,ParentId"
    static let detailFields = "Overview,Genres,People,Taglines,MediaStreams,MediaSources,ChildCount,RemoteTrailers,Studios,Tags,ProviderIds,PremiereDate,CriticRating,OriginalTitle"

    func resume() async throws -> [Item] {
        try await list("UserItems/Resume", ["userId": userId, "mediaTypes": "Video", "limit": "20", "fields": Self.listFields])
    }

    func nextUp(series: String? = nil) async throws -> [Item] {
        try await list("Shows/NextUp", ["userId": userId, "seriesId": series, "limit": "20", "fields": Self.listFields,
                                        // L'accueil a déjà « Reprendre » ; une série veut son épisode entamé.
                                        "enableResumable": series == nil ? "false" : "true"])
    }

    func views() async throws -> [Item] { try await list("UserViews", ["userId": userId]) }

    /// `/Items/Latest` renvoie un tableau nu, les épisodes regroupés par série.
    func latest(in parent: String) async throws -> [Item] {
        try await get("Items/Latest", ["userId": userId, "parentId": parent, "limit": "20", "fields": Self.listFields])
    }

    func items(_ query: [String: String?]) async throws -> [Item] {
        var query = query
        query["userId"] = userId
        query["recursive"] = query["recursive"] ?? "true"
        query["fields"] = query["fields"] ?? Self.listFields
        return try await list("Items", query)
    }

    func item(_ id: String) async throws -> Item {
        try await get("Items/\(id)", ["userId": userId, "fields": Self.detailFields])
    }

    func seasons(_ series: String) async throws -> [Item] {
        try await list("Shows/\(series)/Seasons", ["userId": userId])
    }

    func episodes(_ series: String, season: String? = nil, startItem: String? = nil, limit: Int? = nil) async throws -> [Item] {
        try await list("Shows/\(series)/Episodes", ["userId": userId, "seasonId": season, "startItemId": startItem,
                                                   "limit": limit.map(String.init), "fields": Self.listFields + ",MediaStreams"])
    }

    func similar(_ id: String) async throws -> [Item] {
        try await list("Items/\(id)/Similar", ["userId": userId, "limit": "16"])
    }

    func setPlayed(_ id: String, _ played: Bool) async throws {
        _ = try await data(played ? "POST" : "DELETE", "UserPlayedItems/\(id)", ["userId": userId])
    }

    func setFavorite(_ id: String, _ favorite: Bool) async throws {
        _ = try await data(favorite ? "POST" : "DELETE", "UserFavoriteItems/\(id)", ["userId": userId])
    }

    // MARK: Lecture

    /// Le profil d'un appareil Apple : tout passe en HLS fMP4. Quand les codecs suivent, le
    /// serveur remuxe sans réencoder (DirectStream) ; sinon il transcode.
    // ponytail: pas de lecture directe du fichier ; le HLS est le seul moyen de livrer les
    // sous-titres texte à AVPlayer (pistes WebVTT du manifeste) quel que soit le conteneur.
    nonisolated(unsafe) static let deviceProfile: [String: Any] = [
        "Name": "Projecteur",
        "MaxStreamingBitrate": 120_000_000,
        "DirectPlayProfiles": [[String: Any]](),
        "TranscodingProfiles": [[
            "Container": "mp4", "Type": "Video", "Protocol": "hls", "Context": "Streaming",
            "VideoCodec": "hevc,h264", "AudioCodec": "aac,ac3,eac3",
            "MaxAudioChannels": "8", "MinSegments": 2, "BreakOnNonKeyFrames": true,
        ]],
        "SubtitleProfiles": ["vtt", "subrip", "srt", "ass", "ssa", "mov_text"].map { ["Format": $0, "Method": "Hls"] }
            + ["pgssub", "dvdsub", "dvbsub"].map { ["Format": $0, "Method": "Encode"] },
    ]

    /// Sans `MediaSourceId`, Jellyfin ignore les index de pistes demandés.
    /// `maxBitrate` : la qualité choisie dans le lecteur (en bit/s) ; nil laisse le serveur copier ce qu'il peut.
    func playbackInfo(_ item: Item, audio: Int?, subtitle: Int?, maxBitrate: Int? = nil) async throws -> PlaybackInfo {
        var body: [String: Any] = ["DeviceProfile": Self.deviceProfile, "UserId": userId, "AutoOpenLiveStream": true,
                                   "MediaSourceId": item.mediaSources?.first?.id ?? item.id,
                                   "EnableDirectPlay": false, "EnableDirectStream": true, "EnableTranscoding": true]
        if let audio { body["AudioStreamIndex"] = audio }
        if let subtitle { body["SubtitleStreamIndex"] = subtitle }
        if let maxBitrate { body["MaxStreamingBitrate"] = maxBitrate }
        return try await post("Items/\(item.id)/PlaybackInfo", ["userId": userId], body: body)
    }

    /// L'accueil mélange les rayons de plusieurs profils. Relire la position de chacun,
    /// y compris celle du profil principal, sans télécharger la fiche entière.
    func resumeSeconds(_ id: String) async throws -> Double {
        let payload = try await response("GET", "UserItems/\(id)/UserData", ["userId": userId], timeout: 5)
        let data = try payload.decode { try Self.decoder.decode(UserData?.self, from: $0) }
        return (data?.playbackPositionTicks ?? 0).seconds
    }

    func report(_ report: PlaybackReport) async {
        let query = Demo.isDemo(server) ? ["userId": userId] : [:]
        _ = try? await response("POST", "Sessions/Playing" + report.event.rawValue, query,
                                body: report.body(isCompanion: isCompanion), timeout: 10)
    }

    /// L'adresse de Seerr que l'admin a donnée au plugin JellyTV du serveur, s'il est installé.
    func seerrFromServer() async -> String? {
        struct Answer: Decodable { let baseUrl: String? }
        let answer: Answer? = try? await get("Plugins/6e2f3159-1f9e-4972-b70c-8a076905f2b3/JellyTV/seerr")
        return answer?.baseUrl.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Les planches de vignettes (« trickplay ») qu'a générées le serveur pour l'aperçu au défilement :
    /// la plus petite largeur, la seule que l'on affiche.
    func trickplay(_ id: String) async -> Trickplay? {
        struct Answer: Decodable { let trickplay: [String: [String: Trickplay]]? }
        let answer: Answer? = try? await get("Items/\(id)", ["userId": userId, "fields": "Trickplay"])
        return answer?.trickplay?.values.first?.values.min { $0.width < $1.width }
    }

    /// Une planche de vignettes : `tilesWide × tilesHigh` images, l'une après l'autre toutes les `interval` ms.
    func trickplayTile(_ id: String, width: Int, index: Int) async -> UIImage? {
        (try? await data("GET", "Videos/\(id)/Trickplay/\(width)/\(index).jpg")).flatMap(UIImage.init(data:))
    }

    /// L'intro et le générique de fin d'un épisode, calculés par le plugin Intro Skipper : Jellyfin
    /// seul n'en connaît aucun.
    func segments(_ id: String) async -> (intro: ClosedRange<Double>?, outro: ClosedRange<Double>?) {
        guard let segments: Segments = try? await get("MediaSegments/\(id)", ["includeSegmentTypes": "Intro,Outro"])
        else { return (nil, nil) }
        func range(_ type: String) -> ClosedRange<Double>? {
            segments.items.first { $0.type == type && $0.endTicks > $0.startTicks }
                .map { $0.startTicks.seconds...$0.endTicks.seconds }
        }
        return (range("Intro"), range("Outro"))
    }

    // MARK: Images

    func image(_ id: String?, _ type: String = "Primary", width: Int) -> URL? {
        guard let id else { return nil }
        if Demo.isDemo(server) { return Demo.image(id, type) }
        var base = server.absoluteString
        if base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/Items/\(id)/Images/\(type)?maxWidth=\(width)&quality=90")
    }

    func poster(_ item: Item) -> URL? {
        item.type == "Episode" || item.type == "Season" && !item.has("Primary")
            ? image(item.seriesId ?? item.id, width: 500) : image(item.id, width: 500)
    }

    func landscape(_ item: Item) -> URL? {
        if item.type == "Episode" { return image(item.id, width: 800) }
        if item.has("Thumb") { return image(item.id, "Thumb", width: 800) }
        return backdrop(item, width: 800)
    }

    func backdrop(_ item: Item, width: Int = 1920) -> URL? {
        let id = item.backdropImageTags?.isEmpty == false ? item.id : item.parentBackdropItemId ?? item.seriesId ?? item.id
        return image(id, "Backdrop", width: width)
    }

    func logo(_ item: Item) -> URL? {
        image(item.has("Logo") ? item.id : item.parentLogoItemId ?? item.seriesId, "Logo", width: 800)
    }
}

// MARK: Modèles

nonisolated struct AuthResult: Decodable { let accessToken: String; let user: User }
nonisolated struct User: Decodable { let id: String; let name: String }
nonisolated struct QuickConnect: Decodable { let secret: String; let code: String; let authenticated: Bool }
nonisolated struct Items: Decodable { let items: [Item] }
nonisolated struct Segments: Decodable { let items: [Segment] }
nonisolated struct Trickplay: Decodable, Sendable {
    let width: Int
    let height: Int
    let tileWidth: Int
    let tileHeight: Int
    let thumbnailCount: Int
    /// En millisecondes.
    let interval: Int
}
nonisolated struct Segment: Decodable { let type: String?; let startTicks: Int64; let endTicks: Int64 }
nonisolated struct PlaybackInfo: Decodable { let mediaSources: [MediaSource]; let playSessionId: String? }

nonisolated struct Item: Codable, Identifiable, Hashable {
    let id: String
    var name: String?
    var type: String?
    var collectionType: String?
    var locationType: String?
    var isPlaceHolder: Bool?
    var playAccess: String?
    var overview: String?
    var taglines: [String]?
    var productionYear: Int?
    var officialRating: String?
    var communityRating: Double?
    var runTimeTicks: Int64?
    var genres: [String]?
    var seriesId: String?
    var seriesName: String?
    var seasonId: String?
    var parentIndexNumber: Int?
    var indexNumber: Int?
    var childCount: Int?
    var imageTags: [String: String]?
    var backdropImageTags: [String]?
    var parentBackdropItemId: String?
    var parentLogoItemId: String?
    var userData: UserData?
    var people: [Person]?
    var mediaStreams: [MediaStream]?
    var mediaSources: [MediaSource]?
    /// Sur la fiche seulement (`detailFields`).
    var remoteTrailers: [Trailer]?
    var studios: [Studio]?
    var tags: [String]?
    /// La note des critiques (Rotten Tomatoes), en pourcentage.
    var criticRating: Double?
    var premiereDate: String?
    var originalTitle: String?
    /// Les identifiants ailleurs (`Tmdb`, `Imdb`) ; la casse des clés varie, on la laisse de côté.
    var providerIds: [String: String]?
    var tmdbID: Int? { providerIds?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) } }

    struct Trailer: Codable, Hashable {
        let url: String?
        let name: String?
    }

    struct Studio: Codable, Hashable {
        let name: String?
    }

    var title: String { name ?? "" }
    var isFolder: Bool { ["Series", "Season", "BoxSet", "Folder", "CollectionFolder", "Person"].contains(type ?? "") }
    var resumeSeconds: Double { (userData?.playbackPositionTicks ?? 0).seconds }
    var runtime: Double { (runTimeTicks ?? 0).seconds }
    var progress: Double? {
        guard runtime > 0, resumeSeconds > 0 else { return nil }
        return min(resumeSeconds / runtime, 1)
    }
    var played: Bool { userData?.played == true }
    var episodeLabel: String? {
        guard type == "Episode", let index = indexNumber else { return nil }
        return parentIndexNumber.map { "S\($0) · É\(index)" } ?? "É\(index)"
    }
    /// Les clés d'`ImageTags` arrivent en minuscule (voir `Jellyfin.decoder`).
    func has(_ image: String) -> Bool {
        guard let imageTags else { return false }
        if imageTags[image] != nil { return true }
        let lower = image.lowercased()
        if imageTags[lower] != nil { return true }
        return imageTags.keys.contains { $0.caseInsensitiveCompare(image) == .orderedSame }
    }

    var streams: [MediaStream] { mediaSources?.first?.mediaStreams ?? mediaStreams ?? [] }
    var audioStreams: [MediaStream] { streams.filter { $0.type == "Audio" } }
    var subtitleStreams: [MediaStream] { streams.filter { $0.type == "Subtitle" } }
    var video: MediaStream? { streams.first { $0.type == "Video" } }
}

nonisolated struct UserData: Codable, Hashable {
    var playbackPositionTicks: Int64?
    var played: Bool?
    var isFavorite: Bool?
    var unplayedItemCount: Int?
}

nonisolated struct Person: Codable, Hashable, Identifiable {
    let id: String
    let name: String?
    let role: String?
    let type: String?
}

nonisolated struct MediaStream: Codable, Hashable {
    let index: Int
    let type: String
    let displayTitle: String?
    let language: String?
    let codec: String?
    let isDefault: Bool?
    let isTextSubtitleStream: Bool?
    let videoRangeType: String?
    let width: Int?
}

nonisolated struct MediaSource: Codable, Hashable {
    let id: String
    let mediaStreams: [MediaStream]?
    let transcodingUrl: String?
    let defaultAudioStreamIndex: Int?
    let defaultSubtitleStreamIndex: Int?
}

nonisolated extension Int64 {
    var seconds: Double { Double(self) / 10_000_000 }
}

nonisolated extension Double {
    var ticks: Int64 { Int64(self * 10_000_000) }
}

// MARK: Administration

nonisolated struct SystemInfo: Decodable {
    let serverName: String?
    let version: String?
    let operatingSystemDisplayName: String?
    let hasPendingRestart: Bool?
    let hasUpdateAvailable: Bool?
    let canSelfRestart: Bool?
}

nonisolated struct VirtualFolder: Decodable, Identifiable {
    let name: String
    let collectionType: String?
    let locations: [String]?
    let itemId: String?
    let refreshStatus: String?
    let refreshProgress: Double?
    var id: String { itemId ?? name }
}

nonisolated struct AdminUser: Decodable, Identifiable {
    let id: String
    let name: String?
    let lastActivityDate: String?
    let policy: Policy?

    struct Policy: Decodable {
        let isAdministrator: Bool?
        let isDisabled: Bool?
    }
}

nonisolated struct SessionInfo: Decodable, Identifiable {
    let id: String
    let userName: String?
    let client: String?
    let deviceName: String?
    let nowPlayingItem: Item?
    let playState: PlayState?
    let transcodingInfo: Transcoding?

    struct PlayState: Decodable {
        let positionTicks: Int64?
        let isPaused: Bool?
    }

    struct Transcoding: Decodable {
        let isVideoDirect: Bool?
        let isAudioDirect: Bool?
    }
}

nonisolated struct TaskInfo: Decodable, Identifiable {
    let id: String
    let name: String
    let state: String?
    let category: String?
    let currentProgressPercentage: Double?
    let lastExecutionResult: Result?

    struct Result: Decodable {
        let status: String?
        let endTimeUtc: String?
    }
}
