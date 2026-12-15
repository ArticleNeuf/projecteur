import Foundation

/// Les URL AVFoundation peuvent être absolues, relatives au conteneur, ou provenir
/// du conteneur d'une installation antérieure. Le catalogue garde la partie stable.
nonisolated enum DownloadLocation {
    static func relative(_ path: String, home: String = NSHomeDirectory()) -> String? {
        var relative = path
        if path.hasPrefix("/") {
            if path.hasPrefix(home + "/") {
                relative = String(path.dropFirst(home.count + 1))
            } else if let library = path.range(of: "/Library/", options: .backwards) {
                // Ancien UUID de conteneur ou préfixe /private ajouté par le système.
                relative = String(path[library.lowerBound...].dropFirst())
            } else {
                return nil
            }
        }
        let components = relative.split(separator: "/")
        guard components.count > 1, !components.contains(".."), !components.contains(".") else { return nil }
        return components.joined(separator: "/")
    }

    static func url(_ path: String) -> URL? {
        guard let relative = relative(path) else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: relative)
    }
}

/// Les tâches du premier catalogue utilisaient directement l’identifiant du film.
/// Le nouveau catalogue distingue les tentatives, même avant le retour de la session système.
nonisolated struct DownloadAttempt {
    let itemID: String
    let token: String?
    let taskID: Int?

    var description: String { token ?? itemID }

    func matches(description: String?, taskID: Int) -> Bool {
        description == self.description && (self.taskID == nil || self.taskID == taskID)
    }
}
