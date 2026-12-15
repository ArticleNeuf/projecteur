#if !os(tvOS)
import AVFoundation

/// Les films et épisodes téléchargés pour le hors-ligne (iPhone, iPad, Mac). Le flux HLS de
/// Jellyfin est enregistré tel quel par AVFoundation, avec *toutes* ses pistes de sous-titres :
/// la lecture hors ligne passe par le même lecteur, avec le même menu.
final class Downloads: NSObject {
    static let shared = Downloads()

    typealias Entry = DownloadCatalog.Entry
    private let catalog: DownloadCatalog
    var entries: [Entry] { catalog.entries }
    private var session: AVAssetDownloadURLSession!
    private var tasks: [String: AVAssetDownloadTask] = [:]
    private var observers: [String: NSKeyValueObservation] = [:]
    private static let saveQueue = DispatchQueue(label: "fr.cbrunie.projecteur.downloads.save", qos: .utility)
    private static let file = URL.applicationSupportDirectory.appending(path: "downloads.json")

    override init() {
        var saved = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: Self.file))) ?? []
        for index in saved.indices {
            if let path = saved[index].path, let relative = DownloadLocation.relative(path) {
                saved[index].path = relative
            }
        }
        catalog = DownloadCatalog(saved)
        super.init()
        session = AVAssetDownloadURLSession(configuration: .background(withIdentifier: "fr.cbrunie.projecteur.downloads"),
                                            assetDownloadDelegate: self, delegateQueue: .main)
        reconcileFiles()
        // Limiter la reprise aux transferts connus au lancement. L'utilisateur peut
        // déjà avoir lancé un autre téléchargement au retour de getAllTasks.
        let pending = Set(entries.filter { !$0.done && $0.error == nil }.map(\.token))
        session.getAllTasks { tasks in
            let downloads = tasks.compactMap { $0 as? AVAssetDownloadTask }
            Task { @MainActor in self.restore(downloads, pending: pending) }
        }
    }

    func entry(_ itemID: String, on server: URL) -> Entry? {
        catalog.entry(DownloadID(server: DownloadID.serverKey(server), itemID: itemID))
    }

    func attach(_ entry: Entry, to server: URL) -> Bool {
        guard catalog.attach(entry, to: DownloadID.serverKey(server)) else { return false }
        save()
        return true
    }

    /// Une lecture automatique ne doit jamais deviner le serveur d’un ancien fichier.
    func local(_ id: String, on server: URL) -> (Item, URL)? {
        guard let entry = entry(id, on: server), entry.done else { return nil }
        guard entry.hasFile, let file = entry.url else {
            markMissing(entry.token)
            return nil
        }
        return (entry.item, file)
    }

    func reconcileFiles() {
        for entry in entries where entry.done && !entry.hasFile { markMissing(entry.token) }
    }

    private func markMissing(_ token: String) {
        update(token) {
            $0.done = false
            $0.error = "Le fichier n’est plus disponible sur cet appareil."
        }
    }

    private func restore(_ downloads: [AVAssetDownloadTask], pending: Set<String>) {
        for task in downloads where task.state != .completed && task.state != .canceling {
            guard let token = matching(task) else { task.cancel(); continue }
            if pending.contains(token) {
                track(task)
                if task.state == .suspended { task.resume() }
            }
        }
        for entry in entries where pending.contains(entry.token) && tasks[entry.token] == nil
            && !entry.done && entry.error == nil {
            // Le chemin annoncé par willDownloadTo peut encore désigner un fichier partiel.
            let ready = entry.finishedAsset == true && entry.hasFile
            update(entry.token) {
                $0.done = ready
                if ready { $0.progress = 1 }
                else { $0.error = "Téléchargement interrompu. Réessayez pour le relancer." }
            }
        }
    }

    func start(_ item: Item, with jellyfin: Jellyfin) async {
        let id = DownloadID(server: DownloadID.serverKey(jellyfin.server), itemID: item.id)
        if let existing = catalog.entry(id) {
            guard existing.error != nil else { return }
            delete(id)
        }
        let token = "download-" + UUID().uuidString
        catalog.append(Entry(item: item, server: id.server, attempt: token))
        save()
        do {
            // La fiche complète : pistes et sous-titres par défaut servent hors ligne.
            let full = try await jellyfin.item(item.id)
            guard catalog.entry(id)?.token == token else { return }
            if Demo.isDemo(jellyfin.server) {
                // Mode démo : l'extrait se télécharge tel quel.
                let (temporary, _) = try await URLSession.shared.download(from: Demo.video(item.id))
                guard catalog.entry(id)?.token == token else { return }
                let path = "Library/Demo-\(token).mp4"
                let file = URL(fileURLWithPath: NSHomeDirectory()).appending(path: path)
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: temporary, to: file)
                return update(token) { $0.item = full; $0.path = path; $0.progress = 1; $0.done = true }
            }
            let info = try await jellyfin.playbackInfo(full, audio: nil, subtitle: nil)
            guard catalog.entry(id)?.token == token else { return }
            guard let source = info.mediaSources.first, let path = source.transcodingUrl,
                  let url = PlayerController.streamURL(path, texts: full.textSubtitles, jellyfin: jellyfin)
            else { throw Jellyfin.Failure.status(415) }
            update(token) { $0.item = full }
            // Pas de SubtitleFix : les téléchargements refusent un chargeur, et AVFoundation
            // remet lui-même les sous-titres à l'heure en les enregistrant (mesuré).
            let asset = AVURLAsset(url: url)
            let configuration = AVAssetDownloadConfiguration(asset: asset, title: full.seriesName.map { "\($0) — \(full.title)" } ?? full.title)
            if let poster = jellyfin.poster(full) { configuration.artworkData = try? await URLSession.shared.data(from: poster).0 }
            // Une sélection par sous-titre : AVFoundation les télécharge toutes.
            let preferred = try await asset.load(.preferredMediaSelection)
            if let group = try await asset.loadMediaSelectionGroup(for: .legible) {
                configuration.primaryContentConfiguration.mediaSelections = [preferred] + group.options.map { option in
                    let selection = preferred.mutableCopy() as! AVMutableMediaSelection
                    selection.select(option, in: group)
                    return selection
                }
            }
            guard catalog.entry(id)?.token == token else { return }
            let task = session.makeAssetDownloadTask(downloadConfiguration: configuration)
            task.taskDescription = token
            track(task)
            task.resume()
        } catch {
            update(token) { $0.error = error.localizedDescription }
        }
    }

    func delete(_ id: DownloadID) {
        guard let entry = catalog.remove(id) else { return }
        let task = tasks[entry.token]
        forget(entry.token)
        task?.cancel()
        if let url = entry.url { try? FileManager.default.removeItem(at: url) }
        save()
    }

    /// Une tentative supprimée ne peut plus atteindre la nouvelle, même pendant
    /// le rattachement des tâches d'arrière-plan, avant l'installation de la KVO.
    private func matching(_ task: URLSessionTask) -> String? {
        guard let token = task.taskDescription, let entry = catalog.transfer(token), !entry.done,
              entry.transfer.matches(description: token, taskID: task.taskIdentifier) else { return nil }
        return token
    }

    private func track(_ task: AVAssetDownloadTask) {
        guard let token = matching(task) else { return task.cancel() }
        let taskID = task.taskIdentifier
        update(token) { $0.taskID = taskID }
        tasks[token] = task
        observers[token] = task.progress.observe(\.fractionCompleted, options: [.initial]) { progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in
                guard self.tasks[token]?.taskIdentifier == taskID else { return }
                guard let current = self.catalog.transfer(token)?.progress,
                      value != current, value == 1 || abs(value - current) >= 0.005 else { return }
                self.update(token, save: false) { $0.progress = value }
            }
        }
    }

    private func forget(_ token: String) {
        tasks[token] = nil
        observers[token] = nil
    }

    private func update(_ token: String, save: Bool = true, _ change: (inout Entry) -> Void) {
        guard catalog.update(token, change), save else { return }
        self.save()
    }

    private func save() {
        let snapshot = entries
        let target = Self.file
        Self.saveQueue.async {
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(snapshot).write(to: target, options: .atomic)
        }
    }
}

extension Downloads: AVAssetDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        MainActor.assumeIsolated {
            guard let token = matching(assetDownloadTask) else { return }
            update(token) { $0.path = DownloadLocation.relative(location.path) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated {
            guard let token = matching(assetDownloadTask) else { return }
            update(token) {
                $0.path = DownloadLocation.relative(location.path)
                $0.finishedAsset = true
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let message = error?.localizedDescription
        MainActor.assumeIsolated {
            guard let token = matching(task) else { return }
            forget(token)
            update(token) {
                $0.done = message == nil && $0.hasFile
                $0.error = $0.done ? nil : message ?? "Le fichier du téléchargement est introuvable."
                if $0.done { $0.progress = 1 }
            }
        }
    }
}
#endif

extension Item {
    /// Les sous-titres texte, ceux que Jellyfin met dans le manifeste HLS, dans le même ordre.
    var textSubtitles: [MediaStream] { subtitleStreams.filter { $0.isTextSubtitleStream == true } }
}
