#if os(tvOS)
import CoreHaptics
import GameController

/// Une impulsion par saut, uniquement si la manette utilisée sait vibrer.
@MainActor
final class TVSkipHaptics {
    private weak var controller: GCController?
    private var engine: CHHapticEngine?
    private static let pulse = try? CHHapticPattern(events: [
        CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.45),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.6),
        ], relativeTime: 0),
    ], parameters: [])

    func play() {
        guard let current = GCController.current, let haptics = current.haptics,
              haptics.supportedLocalities.contains(.default), let pulse = Self.pulse else { return }
        if current !== controller || engine == nil {
            controller = current
            engine = haptics.createEngine(withLocality: .default)
            engine?.playsHapticsOnly = true
            engine?.isAutoShutdownEnabled = true
        }
        guard let engine else { return }
        // La lecture continue pendant le réveil éventuel de la manette.
        Task { [weak self] in
            do {
                try await engine.start()
                guard self?.engine === engine, GCController.current === current else { return }
                try engine.makePlayer(with: pulse).start(atTime: CHHapticTimeImmediate)
            } catch {
                if self?.engine === engine { self?.engine = nil }
            }
        }
    }
}
#endif
