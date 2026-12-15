import AVFoundation

/// Une ouverture du flux, y compris lors d'un changement de qualité ou de langue.
/// Chaque compte et chaque piste restent ceux de ce flux jusqu'au dernier envoi.
@MainActor
final class VideoPlayback {
    let source: MediaSource
    var subtitle: Int?
    private let jellyfin: Jellyfin
    private let companions: [Jellyfin]
    private let item: Item
    private let playerItem: AVPlayerItem
    private let playSession: String?
    private let texts: [MediaStream]
    private let audio: Int?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var lastReport = Date.distantPast
    private var reports: Task<Void, Never>?
    private var sending = false

    init(jellyfin: Jellyfin, item: Item, playerItem: AVPlayerItem, source: MediaSource, playSession: String?,
         texts: [MediaStream], audio: Int?, subtitle: Int?) {
        self.jellyfin = jellyfin
        self.companions = Session.shared.companionClients.map(\.jellyfin)
        self.item = item
        self.playerItem = playerItem
        self.source = source
        self.playSession = playSession
        self.texts = texts
        self.audio = audio
        self.subtitle = subtitle
    }

    func begin(on player: AVPlayer, at seconds: Double, after previous: Task<Void, Never>?,
               tick: @escaping @MainActor (Double) -> Void, end: @escaping @MainActor () -> Void) {
        // Seuls les comptes rendus attendent l'arrêt précédent. La vidéo, elle, démarre immédiatement.
        reports = previous
        report("", at: seconds, paused: player.timeControlStatus == .paused)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                      queue: .main) { time in
            MainActor.assumeIsolated { tick(time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main
        ) { _ in
            MainActor.assumeIsolated { end() }
        }
    }

    func progress(at seconds: Double, paused: Bool) {
        guard !sending, Date().timeIntervalSince(lastReport) > 10 else { return }
        report("/Progress", at: seconds, paused: paused)
    }

    /// Retirer les observateurs immédiatement. Le dernier envoi reste ordonné même
    /// lorsque le contrôleur est fermé pendant une requête de progression.
    func stop(on player: AVPlayer) -> Task<Void, Never>? {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        report("/Stopped", at: player.currentTime().seconds, paused: player.timeControlStatus == .paused)
        return reports
    }

    private func report(_ event: String, at seconds: Double, paused: Bool) {
        lastReport = .now
        sending = true
        let previous = reports
        reports = Task { [subtitle] in
            await previous?.value
            defer { sending = false }
            guard jellyfin.cache.isValid else { return }
            let ticks = (seconds.isFinite ? seconds : 0).ticks
            let finished = event == "/Stopped" && item.runtime > 0 && seconds / item.runtime > 0.9
            let selected = await shownSubtitle(subtitle)
            for other in companions {
                guard jellyfin.cache.isValid else { return }
                if finished { try? await other.setPlayed(item.id, true) }
                else { await other.savePosition(item.id, ticks: ticks) }
            }
            guard jellyfin.cache.isValid else { return }
            await jellyfin.report(event, [
                "ItemId": item.id,
                "MediaSourceId": source.id,
                "PlaySessionId": playSession ?? "",
                "PositionTicks": ticks,
                "IsPaused": paused,
                "CanSeek": true,
                "PlayMethod": "Transcode",
                "AudioStreamIndex": audio ?? source.defaultAudioStreamIndex ?? -1,
                "SubtitleStreamIndex": selected,
            ])
            if event == "/Stopped", jellyfin.cache.isValid {
                NotificationCenter.default.post(name: .playbackEnded, object: nil)
            }
        }
    }

    /// Le choix à l'écran peut aussi venir du menu de l'Apple TV.
    private func shownSubtitle(_ subtitle: Int?) async -> Int {
        guard let group = try? await playerItem.asset.loadMediaSelectionGroup(for: .legible) else { return subtitle ?? -1 }
        let options = AVMediaSelectionGroup.mediaSelectionOptions(from: group.options, withoutMediaCharacteristics: [.containsOnlyForcedSubtitles])
        guard let selected = playerItem.currentMediaSelection.selectedMediaOption(in: group),
              let position = options.firstIndex(of: selected), texts.indices.contains(position) else {
            let current = subtitle ?? source.defaultSubtitleStreamIndex
            let burned = source.mediaStreams?.first { $0.index == current }?.isTextSubtitleStream == false
            return burned ? current ?? -1 : -1
        }
        return texts[position].index
    }
}
