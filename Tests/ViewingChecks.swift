import Foundation

/// La démo passe par le transport de l'app sans contacter de serveur externe.
@main
struct ViewingChecks {
    static func tvControls() {
        precondition((-1.0).duration == "0 s")
        precondition(0.5.duration == "1 s")
        precondition(45.0.duration == "45 s")
        precondition(60.0.duration == "1 min")
        precondition(6120.0.duration == "1 h 42")
        var skip = TVRemoteSkip()
        let single = skip.press(forward: true, at: 1, from: 100, duration: 300)
        precondition(single.target == 110 && !single.isDouble)
        // Le deuxième appui peut précéder la fin du seek à 110.
        let pair = skip.press(forward: true, at: 1.2, from: 100, duration: 300)
        precondition(pair.target == 130 && pair.isDouble)
        precondition(skip.press(forward: true, at: 1.3, from: 130, duration: 300).target == 140)
        precondition(skip.press(forward: false, at: 1.4, from: 140, duration: 300).target == 130)
        precondition(skip.press(forward: false, at: 1.6, from: 130, duration: 300).target == 110)
        precondition(skip.press(forward: false, at: 2, from: 20, duration: 300).target == 10)
        precondition(skip.press(forward: false, at: 2.5, from: 10, duration: 300).target == 0)
        precondition(skip.press(forward: false, at: 2.6, from: 0, duration: 300).target == 0)
        precondition(skip.press(forward: true, at: 3, from: 285, duration: 300).target == 295)
        precondition(skip.press(forward: true, at: 3.2, from: 295, duration: 300).target == 300)

        let now = Date(timeIntervalSince1970: 86_390)
        precondition(PlaybackPosition.endTime(at: 22, duration: 60, rate: 1, now: now) == now + 38)
        precondition(PlaybackPosition.endTime(at: 22, duration: 60, rate: 0, now: now + 5) == now + 43)
        precondition(PlaybackPosition.endTime(at: 22, duration: 60, rate: 2, now: now) == now + 19)
        precondition(PlaybackPosition.endTime(at: 1, duration: .nan, rate: 1, now: now) == nil)
        precondition(PlaybackPosition.endTime(at: 0, duration: 0, rate: 1, now: now) == nil)
    }

    static func sequences(_ viewer: Jellyfin) async throws {
        // L'ordre de la collection est l'inverse de celui de l'accueil.
        for (title, ids) in [("Films du Blender Studio", ["sintel", "tos"]), ("Courts métrages Blender", ["ed", "bbb"])] {
            for (index, id) in ids.enumerated() {
                let current = try await viewer.item(id)
                let sequence = await PlaybackSequence.load(for: current, jellyfin: viewer, seerr: nil)
                precondition(sequence?.title == title)
                precondition(sequence?.items.map(\.id) == ids)
                precondition(sequence?.currentIndex == index)
                precondition(sequence?.next?.id == (index == 0 ? ids[1] : nil))
            }
        }
        let single = Item(id: "sans-collection", type: "Movie")
        let absent = await PlaybackSequence.load(for: single, jellyfin: viewer, seerr: nil)
        precondition(absent == nil)
        precondition(PlaybackSequence(title: "", items: Demo.movies, current: single) == nil)

        let first = Demo.episodes[0], second = Demo.episodes[1]
        let last = Item(id: "saison-2", type: "Episode", parentIndexNumber: 2, indexNumber: 1)
        let unavailable = [
            Item(id: "manquant", type: "Episode", locationType: "Virtual"),
            Item(id: "annonce", type: "Episode", isPlaceHolder: true),
            Item(id: "interdit", type: "Episode", playAccess: "None")
        ]
        precondition(PlaybackSequence(title: "", items: [first, first] + unavailable, current: first) == nil)
        let sequence = PlaybackSequence(title: "", items: [first, second, first] + unavailable + [last], current: second)
        precondition(sequence?.items.map(\.id) == [first.id, second.id, last.id])
        precondition(sequence?.currentIndex == 1 && sequence?.next?.id == last.id)

        // Seerr a aussi un volet absent du serveur. L'ordre des réponses ne fait pas foi.
        let parts = try JSONDecoder().decode([SeerrMedia].self, from: Data("""
            [{"id":3,"releaseDate":"2018-05-01"},{"id":1,"releaseDate":"2014-04-21"},
             {"id":2,"releaseDate":"2016-05-01"},{"id":4,"releaseDate":""}]
            """.utf8))
        let films = [4, 3, 1].map { Item(id: "film-\($0)", type: "Movie", providerIds: ["Tmdb": String($0)]) }
        let saga = PlaybackSequence(title: "Saga", parts: parts, available: films, current: films[2])
        precondition(saga?.items.map(\.id) == ["film-1", "film-3", "film-4"])
        precondition(saga?.next?.id == "film-3")
    }

    static func credits(_ viewer: Jellyfin) async {
        let sparse = Item(id: Demo.movies[0].id, type: "Movie")
        let loaded = await PlaybackCredits.load(for: sparse, jellyfin: viewer, seerr: nil)
        precondition(loaded.entries.contains { $0.kind == .cast && $0.image == nil })
        precondition(loaded.entries.contains { $0.kind == .studio && $0.name == "Blender Studio" })

        let local = Jellyfin(server: URL(string: "https://bibliotheque.invalid")!)
        let actors = (1...27).map { Person(id: "\($0)", name: "Acteur \($0)", role: "Rôle \($0)", type: "Actor") }
        let director = Person(id: "cam", name: "Léa", role: nil, type: "Director")
        let writer = Person(id: "cam", name: "Léa", role: nil, type: "Writer")
        let movie = Item(id: "film", type: "Movie", people: actors + [writer, director, writer])
        let team = PlaybackCredits(item: movie, jellyfin: local)
        precondition(team.title == "Distribution et équipe" && team.entries.count == 26)
        precondition(team.entries[3].name == "Léa" && team.entries[3].role == "Réalisation et scénario")
        precondition(team.entries[3].kind == .director && team.entries[3].image == local.image("cam", width: 300))
        precondition(team.entries[0].role == "Rôle 1")

        let series = Item(id: "série", type: "Series", people: [actors[0], director], studios: [.init(name: "Studio A")])
        let guest = Person(id: "guest", name: "Lou", role: "Alex", type: "GuestStar")
        let episode = Item(id: "épisode", type: "Episode", people: [guest])
        let fallback = PlaybackCredits(item: episode, series: series, jellyfin: local)
        precondition(fallback.entries.map(\.name) == ["Lou", "Acteur 1", "Studio A"])
        precondition(fallback.entries.last?.role == "Studio")
        let channel = SeerrMedia.Named(id: 1, name: "Chaîne B", logoPath: "/logo.png")
        let remote = PlaybackCredits(item: episode, series: series, companies: [channel], jellyfin: local)
        precondition(remote.entries.map(\.name) == ["Lou", "Acteur 1", "Chaîne B"])
        precondition(remote.entries.last?.kind == .network)
        precondition(remote.entries.last?.role == "Chaîne" && remote.entries.last?.image != nil)
        let studio = Item(id: "studio", type: "Movie", studios: [.init(name: "Studio A")])
        precondition(PlaybackCredits(item: studio, jellyfin: local).title == "Studio")
        precondition(PlaybackCredits(item: sparse, jellyfin: local).entries.isEmpty)
    }

    static func main() async throws {
        tvControls()
        URLProtocol.registerClass(DemoServer.self)
        defer { URLProtocol.unregisterClass(DemoServer.self) }
        let client = Jellyfin(server: Demo.server)
        let a = try await client.authenticate(username: "demo", password: "")
        let b = try await client.authenticate(username: "demo2", password: "")
        let lead = Jellyfin(server: Demo.server, token: a.accessToken, userId: a.user.id)
        let guest = Jellyfin(server: Demo.server, token: b.accessToken, userId: b.user.id, isCompanion: true)
        precondition(lead.userId != guest.userId)
        precondition(lead.authorization.contains("DeviceId=\"\(Jellyfin.deviceId)\""))
        precondition(!guest.authorization.contains("DeviceId=\"\(Jellyfin.deviceId)\""))
        try await sequences(lead)
        await credits(lead)

        for item in [Demo.movies[0], Demo.episodes[0]] {
            let fromGuest = try await guest.resume().first { $0.id == item.id }
            precondition(fromGuest?.resumeSeconds == 20)
            precondition(fromGuest.map { ($0.runtime - $0.resumeSeconds).duration } == (item.type == "Movie" ? "40 s" : "25 s"))
            let positions = try await [(a.user.name, lead.resumeSeconds(item.id)), (b.user.name, guest.resumeSeconds(item.id))]
            let options = ResumeOption.choices(positions, duration: item.runtime)
            precondition(options == [.init(seconds: 20, names: [b.user.name]), .init(seconds: 0, names: [a.user.name])])

            func report(_ event: PlaybackReport.Event, _ seconds: Double) -> PlaybackReport {
                PlaybackReport(event: event, itemID: item.id, sourceID: item.id, playSession: "HLS",
                               seconds: seconds, paused: false, audio: 1, subtitle: -1)
            }
            let start = report(.start, 0)
            precondition(start.body(isCompanion: true)["PlaySessionId"] == nil)
            precondition(start.body(isCompanion: false)["PlaySessionId"] as? String == "HLS")
            try await guest.setFavorite(item.id, true)
            await start.send(to: lead, companions: [guest])
            await report(.progress, 12).send(to: lead, companions: [guest])
            for viewer in [lead, guest] {
                let current = try await viewer.resumeSeconds(item.id)
                precondition(current == 12)
            }
            await report(.stop, 21).send(to: lead, companions: [guest])
            let resumed = try await [lead.resumeSeconds(item.id), guest.resumeSeconds(item.id)]
            precondition(resumed == [21, 21])
            await report(.start, 21).send(to: lead, companions: [guest])
            await report(.stop, item.runtime).send(to: lead, companions: [guest])
            let watched = try await [lead.item(item.id), guest.item(item.id)]
            precondition(watched.allSatisfy { $0.played && $0.resumeSeconds == 0 })
            precondition(watched[0].userData?.isFavorite != true && watched[1].userData?.isFavorite == true)
        }
        let next = try await guest.nextUp().first
        precondition(next?.id == Demo.episodes[1].id)
        let options = ResumeOption.choices([("Anne", 65), ("Zoé", 79), ("Jo", nil), ("Léa", 119)], duration: 120)
        precondition(options == [.init(seconds: 65, names: ["Anne", "Zoé"]), .init(seconds: 0, names: ["Léa"])])

        guest.cache.invalidate()
        let id = Demo.movies[1].id
        await PlaybackReport(event: .progress, itemID: id, sourceID: id, playSession: nil, seconds: 15,
                             paused: true, audio: 1, subtitle: -1).send(to: lead, companions: [guest])
        let returning = Jellyfin(server: guest.server, token: guest.token, userId: guest.userId)
        let positions = try await [lead.resumeSeconds(id), returning.resumeSeconds(id)]
        precondition(positions == [15, 20])
        print("Projecteur — films, épisodes, positions, favoris, fin et retrait d'un profil vérifiés")
    }
}
