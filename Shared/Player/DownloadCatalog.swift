#if !os(tvOS)
import Foundation
import Observation

/// Les profils d’un même serveur partagent les vidéos. Un ancien fichier sans
/// provenance doit être rattaché explicitement avant sa première lecture.
nonisolated struct DownloadID: Hashable {
    let server: String?
    let itemID: String

    static func serverKey(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        parts?.user = nil
        parts?.password = nil
        parts?.query = nil
        parts?.fragment = nil
        let host = parts?.host?.lowercased()
        parts?.host = host
        var key = parts?.string ?? url.absoluteString
        while key.hasSuffix("/") { key.removeLast() }
        return key
    }
}

@MainActor @Observable final class DownloadCatalog {
    struct Entry: Codable, Identifiable {
        var item: Item
        var server: String?
        /// Relatif au dossier de l'app, qui change d'une installation à l'autre.
        var path: String?
        var progress = 0.0
        var done = false
        var error: String?
        /// Les anciens transferts portaient l'identifiant du film dans taskDescription.
        var attempt: String?
        var taskID: Int?
        var finishedAsset: Bool?
        var id: DownloadID { DownloadID(server: server, itemID: item.id) }
        var transfer: DownloadAttempt { DownloadAttempt(itemID: item.id, token: attempt, taskID: taskID) }
        var token: String { transfer.description }
        var url: URL? { path.flatMap(DownloadLocation.url) }
        var hasFile: Bool { url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    }

    private(set) var entries: [Entry]
    // Observer aussi un identifiant absent, sans toucher à la liste à chaque progression.
    private var indexByID: [DownloadID: Int] = [:]
    @ObservationIgnored private var indexByToken: [String: Int] = [:]

    init(_ initial: [Entry] = []) {
        entries = initial
        reindex()
    }

    private func reindex() {
        var ids: [DownloadID: Int] = [:]
        var tokens: [String: Int] = [:]
        ids.reserveCapacity(entries.count)
        tokens.reserveCapacity(entries.count)
        for (i, entry) in entries.enumerated() {
            ids[entry.id] = i
            tokens[entry.token] = i
        }
        indexByID = ids
        indexByToken = tokens
    }

    func entry(_ id: DownloadID) -> Entry? {
        guard let index = indexByID[id] else { return nil }
        return entries[index]
    }

    func transfer(_ token: String) -> Entry? {
        guard let index = indexByToken[token] else { return nil }
        return entries[index]
    }

    func append(_ entry: Entry) {
        let index = entries.count
        entries.append(entry)
        indexByID[entry.id] = index
        indexByToken[entry.token] = index
    }

    func remove(_ id: DownloadID) -> Entry? {
        guard let index = indexByID[id] else { return nil }
        let removed = entries.remove(at: index)
        reindex()
        return removed
    }

    @discardableResult
    func update(_ token: String, _ change: (inout Entry) -> Void) -> Bool {
        guard let index = indexByToken[token] else { return false }
        let oldID = entries[index].id
        change(&entries[index])
        if entries[index].id != oldID || entries[index].token != token { reindex() }
        return true
    }

    func attach(_ entry: Entry, to server: String) -> Bool {
        guard entry.server == nil, let current = transfer(entry.token), current.id == entry.id,
              indexByID[DownloadID(server: server, itemID: entry.item.id)] == nil else { return false }
        return update(entry.token) { $0.server = server }
    }
}
#endif
