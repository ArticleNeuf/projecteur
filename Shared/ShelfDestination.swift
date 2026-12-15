import Foundation

/// Le contrat partagé entre le Top Shelf et l’app. Les raccourcis utilisent les mêmes liens.
nonisolated struct ShelfDestination: Equatable, Sendable {
    enum Action: String, Sendable { case item, play }

    let action: Action
    let id: String
    let url: URL

    init?(_ action: Action, id: String) {
        guard !id.isEmpty, id != ".", id != "..",
              id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              !id.contains("/"), !id.contains("\\") else { return nil }
        var components = URLComponents()
        components.scheme = "projecteur"
        components.host = action.rawValue
        components.path = "/" + id
        guard let url = components.url else { return nil }
        self.action = action
        self.id = id
        self.url = url
    }

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "projecteur", parts.user == nil, parts.password == nil, parts.port == nil,
              let action = Action(rawValue: parts.host?.lowercased() ?? ""), parts.path.hasPrefix("/") else { return nil }
        self.init(action, id: String(parts.path.dropFirst()))
    }
}

/// Les trois champs publiés dans le groupe d’apps. Le jeton reste dans le trousseau.
nonisolated struct ShelfAccount {
    static let group = "group.fr.cbrunie.projecteur"
    static let key = "current"

    let server: String
    let userId: String
    let account: String

    var dictionary: [String: String] { ["server": server, "userId": userId, "account": account] }
}

extension ShelfAccount {
    init?(_ dictionary: [String: Any]?) {
        guard let server = dictionary?["server"] as? String, !server.isEmpty,
              let userId = dictionary?["userId"] as? String, !userId.isEmpty,
              let account = dictionary?["account"] as? String, !account.isEmpty else { return nil }
        self.init(server: server, userId: userId, account: account)
    }
}
