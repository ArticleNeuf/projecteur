import Foundation
import Security
import TVServices

/// Le Top Shelf : « Reprendre » et « À suivre » du compte courant, en grandes vignettes.
/// Un appui ouvre la fiche, Lecture lance directement (`projecteur://`).
/// Le compte vient du groupe d'apps, le jeton du trousseau partagé (voir `Session`).
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        let defaults = UserDefaults(suiteName: ShelfAccount.group)
        guard let current = ShelfAccount(defaults?.dictionary(forKey: ShelfAccount.key)),
              let server = URL(string: current.server), let token = Self.token(for: current.account)
        else { return nil }
        let user = current.userId
        async let resume = Self.items(server, "UserItems/Resume", ["userId": user, "mediaTypes": "Video", "limit": "10"], token)
        async let next = Self.items(server, "Shows/NextUp", ["userId": user, "limit": "10", "enableResumable": "false"], token)
        let sections = [("Reprendre", await resume), ("À suivre", await next)].compactMap { title, items -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? in
            let entries = items.compactMap { shelfItem($0, server) }
            guard !entries.isEmpty else { return nil }
            let collection = TVTopShelfItemCollection(items: entries)
            collection.title = title
            return collection
        }
        guard ShelfAccount(defaults?.dictionary(forKey: ShelfAccount.key))?.account == current.account else { return nil }
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }

    private func shelfItem(_ item: [String: Any], _ server: URL) -> TVTopShelfSectionedItem? {
        guard let id = item["Id"] as? String, let details = ShelfDestination(.item, id: id),
              let play = ShelfDestination(.play, id: id) else { return nil }
        let shelf = TVTopShelfSectionedItem(identifier: id)
        let episode = item["Type"] as? String == "Episode"
        shelf.title = episode ? "\(item["SeriesName"] as? String ?? "") · \(item["Name"] as? String ?? "")" : item["Name"] as? String
        shelf.imageShape = .hdtv
        // L'image d'un épisode, l'arrière-plan d'un film.
        let tags = item["ImageTags"] as? [String: String] ?? [:]
        let (imageId, type) = episode ? (id, "Primary")
            : tags["Thumb"] != nil ? (id, "Thumb") : (item["ParentBackdropItemId"] as? String ?? id, "Backdrop")
        var image = URLComponents(url: server.appending(path: "Items/\(imageId)/Images/\(type)"), resolvingAgainstBaseURL: false)!
        image.queryItems = [URLQueryItem(name: "maxWidth", value: "1000")]
        shelf.setImageURL(image.url, for: [.screenScale1x, .screenScale2x])
        let data = item["UserData"] as? [String: Any]
        if let position = data?["PlaybackPositionTicks"] as? Double, let total = item["RunTimeTicks"] as? Double, total > 0, position > 0 {
            shelf.playbackProgress = min(position / total, 1)
        }
        shelf.displayAction = TVTopShelfAction(url: details.url)
        shelf.playAction = TVTopShelfAction(url: play.url)
        return shelf
    }

    private static func items(_ server: URL, _ path: String, _ query: [String: String], _ token: String) async -> [[String: Any]] {
        var components = URLComponents(url: server.appending(path: path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0, value: $1) }
        var request = URLRequest(url: components.url!)
        request.setValue(#"MediaBrowser Client="Projecteur", Device="Apple TV", DeviceId="topshelf", Version="1.0", Token="\#(token)""#,
                         forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return json["Items"] as? [[String: Any]] ?? []
    }

    private static func token(for account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "fr.cbrunie.projecteur",
            kSecAttrAccount: account, kSecAttrAccessGroup: ShelfAccount.group, kSecReturnData: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
