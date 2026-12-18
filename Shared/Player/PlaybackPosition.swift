import Foundation

extension Double {
    /// Durée d'un titre ou temps restant, y compris les extraits de moins d'une minute.
    var duration: String {
        guard self > 0, isFinite else { return "0 s" }
        if self < 60 { return "\(Int(rounded(.up))) s" }
        let minutes = Int(self / 60)
        return minutes >= 60 ? "\(minutes / 60) h \(String(format: "%02d", minutes % 60))" : "\(minutes) min"
    }
}

nonisolated enum PlaybackPosition {
    /// Le seuil de fin concerne uniquement les reprises depuis l’historique.
    static func resume(_ seconds: Double, duration: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return duration > 0 && seconds >= duration - 10 ? 0 : seconds
    }

    static func endTime(at position: Double, duration: Double, rate: Double, now: Date = .now) -> Date? {
        guard duration.isFinite, duration > 0, position.isFinite else { return nil }
        let speed = rate.isFinite && rate > 0 ? rate : 1
        return now.addingTimeInterval(max(0, duration - max(0, position)) / speed)
    }
}

/// L'Apple TV répond au premier appui immédiatement. Le second repart du même
/// point, même si AVPlayer n'a pas encore terminé le premier déplacement.
nonisolated struct TVRemoteSkip {
    private var first: (forward: Bool, time: TimeInterval, origin: Double)?

    mutating func press(forward: Bool, at time: TimeInterval, from position: Double,
                        duration: Double) -> (target: Double, isDouble: Bool) {
        let origin: Double
        let isDouble: Bool
        if let first, first.forward == forward, time >= first.time, time <= first.time + 0.35 {
            origin = first.origin
            isDouble = true
            self.first = nil
        } else {
            origin = position
            isDouble = false
            first = (forward, time, position)
        }
        let step: Double = isDouble ? 30 : 10
        let target = max(0, origin + (forward ? step : -step))
        return (duration > 0 ? min(target, duration) : target, isDouble)
    }
}

/// Le même titre peut venir du rayon de n'importe quel spectateur. Une position
/// inconnue ne veut pas dire que la personne n'a encore rien vu.
nonisolated struct ResumeOption: Equatable {
    let seconds: Double
    var names: [String]

    static func choices(_ positions: [(name: String, seconds: Double?)], duration: Double) -> [Self] {
        var groups: [Int: Self] = [:]
        for (name, value) in positions {
            guard let value else { continue }
            let seconds = PlaybackPosition.resume(value, duration: duration)
            // Garder le début distinct d'une reprise avant la première minute.
            let key = seconds > 0 ? Int(seconds / 60) : -1
            groups[key, default: Self(seconds: seconds, names: [])].names.append(name)
        }
        return groups.values.sorted { $0.seconds > $1.seconds }
    }
}
