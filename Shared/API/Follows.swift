import Foundation
import Observation

/// Une personne, un studio ou une chaîne qu'on suit, par son identifiant TMDB : de quoi l'afficher
/// sans le recharger.
nonisolated struct Followed: Codable, Hashable, Identifiable, Sendable {
    /// `show` : une série du catalogue (ses nouveaux épisodes) ; `saga` : une collection de films (ses volets).
    enum Kind: String, Codable, Sendable { case person, studio, network, show, saga }

    let kind: Kind
    let tmdb: Int
    let name: String
    /// Le chemin TMDB de la photo (une personne) ou du logo (un studio, une chaîne).
    let imagePath: String?

    var id: String { "\(kind.rawValue)-\(tmdb)" }

    var image: URL? {
        imagePath.flatMap {
            URL(string: [.person, .show, .saga].contains(kind) ? "https://image.tmdb.org/t/p/w300" + $0
                                        : "https://image.tmdb.org/t/p/w500_filter(duotone,ffffff,bababa)" + $0)
        }
    }
}

/// Les suivis, gardés sur l'appareil, à part pour chaque compte.
// ponytail: sur l'appareil seulement ; passer par iCloud (NSUbiquitousKeyValueStore) pour les
// retrouver d'un appareil à l'autre.
@MainActor @Observable final class Follows {
    static let shared = Follows()

    private static let key = "follows"
    private var byAccount: [String: [Followed]]

    private init() {
        byAccount = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([String: [Followed]].self, from: $0) } ?? [:]
    }

    private var account: String { Session.shared.current?.id ?? "" }

    /// Du plus récent au plus ancien.
    var all: [Followed] { byAccount[account] ?? [] }

    func contains(_ followed: Followed) -> Bool { all.contains { $0.id == followed.id } }

    func toggle(_ followed: Followed) {
        var list = all
        if let index = list.firstIndex(where: { $0.id == followed.id }) { list.remove(at: index) } else { list.insert(followed, at: 0) }
        byAccount[account] = list
        if let data = try? JSONEncoder().encode(byAccount) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
