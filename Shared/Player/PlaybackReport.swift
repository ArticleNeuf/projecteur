import Foundation

/// Un seul flux vidéo, mais une session de lecture par spectateur. Jellyfin applique
/// ses propres règles de reprise et de fin de lecture à chaque compte.
nonisolated struct PlaybackReport: Sendable {
    enum Event: String { case start = "", progress = "/Progress", stop = "/Stopped" }
    let event: Event
    let itemID: String
    let sourceID: String
    let playSession: String?
    let seconds: Double
    let paused: Bool
    let audio: Int
    let subtitle: Int

    func body(isCompanion: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "ItemId": itemID,
            "MediaSourceId": sourceID,
            "PositionTicks": (seconds.isFinite ? max(0, seconds) : 0).ticks,
            "IsPaused": paused,
            "CanSeek": true,
            "PlayMethod": isCompanion ? "DirectPlay" : "Transcode",
            "AudioStreamIndex": audio,
            "SubtitleStreamIndex": subtitle,
        ]
        // Un arrêt avec cet identifiant coupe le transcodage du profil principal.
        if !isCompanion, let playSession { body["PlaySessionId"] = playSession }
        return body
    }

    func send(to lead: Jellyfin, companions: [Jellyfin]) async {
        guard lead.cache.isValid else { return }
        await withTaskGroup(of: Void.self) { group in
            for client in [lead] + companions where client.cache.isValid {
                group.addTask { await client.report(self) }
            }
        }
    }
}
