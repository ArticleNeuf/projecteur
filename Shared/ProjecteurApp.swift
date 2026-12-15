import AVFoundation
import SwiftUI

/// Une seule app pour iPhone, iPad, Mac (Catalyst) et Apple TV.
@main
struct ProjecteurApp: App {
    init() {
        Jellyfin.deviceName = UIDevice.current.name
        Palette.current = .projecteur
        // Les affiches reviennent sans cesse : `ImageLoader` passe par URLSession.shared, donc par ce cache disque.
        URLProtocol.registerClass(DemoServer.self)
        URLCache.shared = URLCache(memoryCapacity: 100_000_000, diskCapacity: 1_000_000_000)
        // Le son des films, même en mode silencieux, et le PiP en arrière-plan.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #if targetEnvironment(macCatalyst)
        // Comme Platine : avec une souris, macOS laisse les barres de défilement à l'écran, par-dessus les
        // carrousels et les rayons ; SwiftUI ne sait pas les retirer. Ce réglage, pour cette app seule.
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
        #endif
    }

    var body: some Scene {
        WindowGroup {
            // Comme sur Apple TV : pas de barre de titre, l'image des en-têtes monte jusqu'en haut de la fenêtre.
            RootView()
                .echoLaunch(.projecteur)
                .macWindowChrome()
        }
    }
}
