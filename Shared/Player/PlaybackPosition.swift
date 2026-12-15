import Foundation

nonisolated enum PlaybackPosition {
    /// Le seuil de fin concerne uniquement les reprises depuis l’historique.
    static func resume(_ seconds: Double, duration: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return duration > 0 && seconds >= duration - 10 ? 0 : seconds
    }
}
