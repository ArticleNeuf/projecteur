import Foundation

/// Un compte sur un serveur. Le jeton est dans le trousseau, sous `id`.
struct Account: Codable, Hashable, Identifiable {
    let server: String
    let userId: String
    let userName: String
    var id: String { userId + "@" + server }

    static func == (a: Account, b: Account) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Une ancienne sauvegarde peut contenir deux noms pour la même personne.
    static func deduplicated(_ values: [Account]) -> [Account] {
        var unique: [Account] = []
        for account in values {
            if let index = unique.firstIndex(of: account) { unique[index] = account }
            else { unique.append(account) }
        }
        return unique
    }
}
