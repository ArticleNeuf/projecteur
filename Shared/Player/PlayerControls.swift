#if !os(tvOS)
import AVKit
import MediaPlayer
import SwiftUI

/// Ce que montrent nos commandes, tenu à jour par `PlayerController`.
@Observable
final class PlayerModel {
    @ObservationIgnored weak var controller: PlayerController?
    var title = ""
    var subtitle: String?
    var elapsed: Double = 0
    var duration: Double = 0
    var isPlaying = false
    var isBuffering = true
    var isMuted = false
    /// Le volume de l'appareil (0 à 1) ; `adjustingVolume` pendant qu'on le glisse, pour ne pas être contredit.
    var volume: Float = SystemVolume.current
    var adjustingVolume = false
    var rate: Float = 1
    var showsSkipIntro = false
    var showsNextEpisode = false
    var canPictureInPicture = false
    /// Comme le système : la barre d'état (heure, batterie) paraît avec les commandes.
    var controlsVisible = true { didSet { controller?.setNeedsStatusBarAppearanceUpdate() } }
    /// Pendant qu'on glisse sur la barre : la position visée, pas encore envoyée au lecteur.
    var scrubbing: Double?
    /// Sous la souris, sans clic (Mac, iPad avec un pointeur) : l'aperçu de cet endroit.
    var hovering: Double?
    /// La vignette de la position visée, au-dessus de la barre (planches trickplay de Jellyfin).
    var preview: UIImage?
    var audioTracks: [MediaStream] = []
    var audioIndex: Int?
    var subtitleTracks: [MediaStream] = []
    var subtitleIndex = -1
    /// En ligne seulement : hors ligne, le fichier téléchargé n'a qu'une qualité et une piste.
    var online = false
    var quality: Int?
    @ObservationIgnored private var hiding: Task<Void, Never>?

    /// Les qualités proposées : le débit maximal demandé à Jellyfin, nil = l'original.
    static let qualities: [(label: String, bitrate: Int?)] = [
        ("Originale", nil), ("1080p · 20 Mb/s", 20_000_000), ("1080p · 10 Mb/s", 10_000_000),
        ("720p · 4 Mb/s", 4_000_000), ("480p · 1,5 Mb/s", 1_500_000),
    ]
    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    func show(_ item: Item) {
        scrubbing = nil
        hovering = nil
        preview = nil
        showsSkipIntro = false
        showsNextEpisode = false
        let episode = item.type == "Episode"
        title = item.title
        subtitle = episode ? [item.seriesName, item.episodeLabel].compactMap(\.self).joined(separator: " · ") : nil
        elapsed = item.resumeSeconds
        duration = item.runtime
        isBuffering = true
    }

    func update(elapsed: Double, duration: Double, status: AVPlayer.TimeControlStatus, inIntro: Bool, inCredits: Bool) {
        if scrubbing == nil { self.elapsed = elapsed }
        // Les boutons latéraux changent aussi le volume : la barre les suit.
        if !adjustingVolume { volume = SystemVolume.current }
        self.duration = duration
        isPlaying = status != .paused
        isBuffering = status == .waitingToPlayAtSpecifiedRate
        showsSkipIntro = inIntro
        showsNextEpisode = inCredits && !inIntro
    }

    func streams(audio: [MediaStream], audioIndex: Int?, subtitles: [MediaStream], subtitleIndex: Int, online: Bool, quality: Int?) {
        audioTracks = audio
        self.audioIndex = audioIndex
        subtitleTracks = subtitles
        self.subtitleIndex = subtitleIndex
        self.online = online
        self.quality = quality
        scheduleHide()
    }

    /// Les commandes se retirent après 4 s de lecture sans toucher l'écran.
    func scheduleHide() {
        #if DEBUG
        // `-debugAwake YES` : les commandes ne se masquent jamais, pour les captures.
        if UserDefaults.standard.bool(forKey: "debugAwake") { return }
        #endif
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, isPlaying, scrubbing == nil, hovering == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { controlsVisible = false }
        }
    }

    func toggleControls() {
        withAnimation(.easeOut(duration: 0.2)) { controlsVisible.toggle() }
        if controlsVisible { scheduleHide() }
    }

    /// L'heure de fin, à la vitesse choisie.
    var endTime: Date { .now + max(0, duration - elapsed) / Double(max(rate, 0.1)) }
}

/// Les commandes du lecteur, copie de celles du système (iOS 27, mesurées dans le simulateur avec
/// `-debugNativePlayer`) : en haut fermer, PiP et AirPlay dans des ronds de verre, le son à droite ; au
/// centre −10 s, lecture, +10 s ; en bas le titre, les réglages (« … » en portrait, une pastille en
/// paysage) et la barre dans une capsule de verre. L'image s'assombrit sous les commandes.
struct PlayerControls: View {
    @Bindable var model: PlayerModel
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Un iPhone en portrait : peu de largeur, les réglages passent dans « … ».
    private var portrait: Bool { horizontalSizeClass == .compact && verticalSizeClass == .regular }
    private var childPlayback: Bool { model.controller?.childPlayback == true }

    var body: some View {
        ZStack {
            // Comme le système : toute l'image s'assombrit sous les commandes (pas sur Mac).
            Color.black.opacity(model.controlsVisible && !Self.mac ? 0.35 : 0)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { model.toggleControls() }

            if model.controlsVisible {
                // Les bords du système : la zone sûre, mais au moins 21 pt sur les côtés et 24 en haut et en bas.
                GeometryReader { proxy in
                    let insets = proxy.safeAreaInsets
                    GlassEffectContainer {
                        if Self.mac {
                            macControls
                        } else {
                            ZStack {
                                controls(insets)
                                centerButtons
                            }
                        }
                    }
                    .ignoresSafeArea()
                }
                .transition(.opacity)
            }

            if model.isBuffering, !model.controlsVisible {
                ProgressView().controlSize(.large).tint(.white)
            }

            if model.showsSkipIntro || model.showsNextEpisode {
                Button(model.showsSkipIntro ? "Passer l'intro" : "Épisode suivant", systemImage: "forward.end.fill") {
                    if model.showsSkipIntro { model.controller?.skipIntro() } else { model.controller?.finished() }
                }
                    // Le même que sur Apple TV : un rectangle arrondi blanc, le texte noir.
                    .labelStyle(.titleOnly)
                    .font(.headline)
                    .foregroundStyle(Color(red: 0.11, green: 0.12, blue: 0.16))
                    .padding(.horizontal, 26)
                    .frame(height: 48)
                    .background(Color(white: 0.95), in: .rect(cornerRadius: 9))
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                    .buttonStyle(.plain).pointer()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    // Juste au-dessus du titre et des réglages quand les commandes sont là.
                    .padding(.bottom, model.controlsVisible ? 130 : 40)
                    .padding(.trailing, 21)
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
        .animation(.easeOut(duration: 0.2), value: model.controlsVisible)
        // Sur Mac, comme le système : la souris qui bouge fait paraître les commandes.
        .onContinuousHover { phase in
            guard Self.mac, case .active = phase else { return }
            if !model.controlsVisible { model.controlsVisible = true }
            model.scheduleHide()
        }
    }

    // MARK: Mac

    /// Le lecteur du Mac (Catalyst) : en haut fermer, PiP et AirPlay, le volume ; en bas une seule capsule
    /// (−15 s, lecture, +15 s, temps, barre, réglages). Ni titre, ni boutons au centre.
    private var macControls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                circle("xmark", "Fermer", size: 35, font: .system(size: 15, weight: .semibold)) { model.controller?.closePlayer() }
                HStack(spacing: 0) {
                    if model.canPictureInPicture {
                        Button { model.controller?.togglePictureInPicture() } label: {
                            Image(systemName: "pip.enter").font(.system(size: 15, weight: .medium)).frame(width: 45, height: 35).contentShape(.rect)
                        }
                        .buttonStyle(.plain).pointer()
                        .accessibilityLabel("Image dans l'image")
                    }
                    AirPlayButton().font(.system(size: 15, weight: .medium)).frame(width: 45, height: 35)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                Spacer()
                HStack(spacing: 10) {
                    VolumeBar(model: model).frame(width: 140)
                    Button { model.controller?.toggleMute() } label: {
                        Image(systemName: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 15, weight: .medium)).frame(width: 24, height: 35).contentShape(.rect)
                    }
                    .buttonStyle(.plain).pointer()
                    .accessibilityLabel(model.isMuted ? "Remettre le son" : "Couper le son")
                }
                .padding(.horizontal, 14)
                .frame(height: 35)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .padding(.horizontal, 9)
            .padding(.top, 40)
            Spacer()
            HStack(spacing: 12) {
                // Les trois boutons à 32 pt d'axe en axe, le premier à 15 pt du bord, comme le système.
                HStack(spacing: 6) {
                    macButton("gobackward.15", "Reculer de 15 secondes") { model.controller?.skip(-15) }
                    macButton(model.isPlaying ? "pause.fill" : "play.fill", model.isPlaying ? "Pause" : "Lecture", size: 18) {
                        model.controller?.togglePlay()
                    }
                    macButton("goforward.15", "Avancer de 15 secondes") { model.controller?.skip(15) }
                }
                .padding(.leading, -12)
                Text(Self.time(model.scrubbing ?? model.elapsed)).padding(.leading, 7)
                Scrubber(model: model)
                Text("−" + Self.time(max(0, model.duration - (model.scrubbing ?? model.elapsed))))
                HStack(spacing: 6) {
                    if !childPlayback { menu("gauge.with.dots.needle.67percent", "Vitesse de lecture", width: 30) { speedPicker } }
                    if !model.subtitleTracks.isEmpty { menu("captions.bubble", "Sous-titres", width: 30) { subtitlePicker } }
                    if model.audioTracks.count > 1 { menu("waveform", "Audio", width: 30) { audioPicker } }
                    if !childPlayback && model.online { menu("slider.horizontal.3", "Qualité", width: 30) { qualityPicker } }
                }
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 9)
            .padding(.bottom, 7)
        }
    }

    private func macButton(_ symbol: String, _ label: String, size: CGFloat = 15, action: @escaping () -> Void) -> some View {
        Button { action(); model.scheduleHide() } label: {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(.white).frame(width: 26, height: 32).contentShape(.rect)
        }
        .buttonStyle(.plain).pointer()
        .accessibilityLabel(label)
    }

    /// iPad (et Mac) : des marges propres, plus serrées en haut qu'en bas.
    private static let pad = UIDevice.current.userInterfaceIdiom != .phone

    /// Les marges du système. iPhone : la zone sûre, au moins 21 pt sur les côtés et 24 en haut et en bas.
    /// iPad : 10 pt sur les côtés en haut, juste sous la barre d'état ; 20 pt en bas.
    private func controls(_ insets: EdgeInsets) -> some View {
        let top = Self.pad ? EdgeInsets(top: insets.top, leading: 10, bottom: 0, trailing: 10)
            : EdgeInsets(top: max(insets.top, 24), leading: max(insets.leading, 21), bottom: 0, trailing: max(insets.trailing, 21))
        let bottom = Self.pad ? EdgeInsets(top: 0, leading: 20, bottom: max(insets.bottom, 20), trailing: 20)
            : EdgeInsets(top: 0, leading: max(insets.leading, 21), bottom: max(insets.bottom, 24), trailing: max(insets.trailing, 21))
        return VStack(spacing: 0) {
            topRow.padding(top)
            Spacer()
            bottomRows.padding(bottom)
        }
    }

    /// Fermer seul ; PiP et AirPlay ensemble dans une pastille (AirPlay seul : un rond) ; le son à droite.
    private var topRow: some View {
        HStack(spacing: 12) {
            circle("xmark", "Fermer", size: 44, font: .system(size: 19, weight: .medium)) { model.controller?.closePlayer() }
            HStack(spacing: 0) {
                if model.canPictureInPicture {
                    Button { model.controller?.togglePictureInPicture() } label: {
                        Image(systemName: "pip.enter").font(.system(size: 19, weight: .medium)).frame(width: 56, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).pointer()
                    .accessibilityLabel("Image dans l'image")
                }
                AirPlayButton()
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: model.canPictureInPicture ? 57 : 44, height: 44)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
            Spacer()
                circle(model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", model.isMuted ? "Remettre le son" : "Couper le son",
                       size: 44, font: .system(size: 17, weight: .medium)) { model.controller?.toggleMute() }
        }
    }

    private var bottomRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Le titre posé sur la même ligne de bas que les réglages, comme le système.
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 1) {
                    if let subtitle = model.subtitle {
                        Text(subtitle).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    Text(model.title).font(.system(size: Self.pad ? 22 : 21, weight: .bold)).lineLimit(1)
                }
                Spacer(minLength: 0)
                // Sur iPad, la pastille des réglages dépasse de 10 pt la barre à droite.
                if !childPlayback || !model.subtitleTracks.isEmpty || model.audioTracks.count > 1 {
                    menus.padding(.trailing, Self.pad ? -10 : 0)
                }
            }
            scrubber
        }
    }

    /// −10 s, lecture, +10 s au centre de l'écran : centres à 104 pt en portrait, 146 en paysage.
    private var centerButtons: some View {
        HStack(spacing: portrait ? 26 : 68) {
                circle("gobackward.10", "Reculer de 10 secondes", size: 64, font: .system(size: 28, weight: .medium)) {
                    model.controller?.skip(-10); model.scheduleHide()
                }
                Button { model.controller?.togglePlay(); model.scheduleHide() } label: {
                    Group {
                        if model.isBuffering {
                            ProgressView().controlSize(.large).tint(.white)
                        } else {
                            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 40, weight: .semibold))
                        }
                    }
                    .frame(width: 92, height: 92)
                    .contentShape(.circle)
                }
                .buttonStyle(.plain).pointer()
                .glassEffect(.regular.interactive(), in: .circle)
                .foregroundStyle(.white)
                .accessibilityLabel(model.isPlaying ? "Pause" : "Lecture")
                circle("goforward.10", "Avancer de 10 secondes", size: 64, font: .system(size: 28, weight: .medium)) {
                    model.controller?.skip(10); model.scheduleHide()
                }
        }
    }

    #if DEBUG
    /// `-debugAwake YES` : tout reste affiché, pour les captures.
    private static let debugAwake = UserDefaults.standard.bool(forKey: "debugAwake")
    #else
    private static let debugAwake = false
    #endif

    #if targetEnvironment(macCatalyst)
    private static let mac = true
    #else
    private static let mac = false
    #endif

    /// Comme le système : en portrait un seul rond « … » ; en paysage une pastille de verre avec une
    /// icône par réglage (vitesse, sous-titres, audio, qualité).
    @ViewBuilder
    private var menus: some View {
        if portrait {
            Menu {
                if !childPlayback { Menu("Vitesse de lecture", systemImage: "gauge.with.dots.needle.67percent") { speedPicker } }
                if !model.subtitleTracks.isEmpty { Menu("Sous-titres", systemImage: "captions.bubble") { subtitlePicker } }
                if model.audioTracks.count > 1 { Menu("Audio", systemImage: "waveform") { audioPicker } }
                if !childPlayback && model.online { Menu("Qualité", systemImage: "slider.horizontal.3") { qualityPicker } }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
            }
            .menuIndicator(.hidden)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Autres commandes")
        } else {
            // Comme le système : des icônes de 45 pt espacées de 10, la pastille au ras.
            HStack(spacing: 10) {
                if !childPlayback { menu("gauge.with.dots.needle.67percent", "Vitesse de lecture") { speedPicker } }
                if !model.subtitleTracks.isEmpty { menu("captions.bubble", "Sous-titres") { subtitlePicker } }
                if model.audioTracks.count > 1 { menu("waveform", "Audio") { audioPicker } }
                if !childPlayback && model.online { menu("slider.horizontal.3", "Qualité") { qualityPicker } }
            }
            .padding(.horizontal, 1)
            .glassEffect(.regular.interactive(), in: .capsule)
            .onTapGesture { model.scheduleHide() }
        }
    }

    private func menu<Content: View>(_ symbol: String, _ label: String, width: CGFloat = 45, @ViewBuilder content: () -> Content) -> some View {
        Menu { content() } label: {
            Image(systemName: symbol).font(.system(size: width < 45 ? 15 : 19, weight: .medium)).foregroundStyle(.white)
                .frame(width: width, height: width < 45 ? 32 : 44).contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain).pointer()
        .menuIndicator(.hidden)
        .accessibilityLabel(label)
    }

    private var speedPicker: some View {
        Picker("Vitesse de lecture", selection: Binding(get: { model.rate }, set: { model.controller?.setRate($0) })) {
            ForEach(PlayerModel.rates, id: \.self) { Text($0.formatted() + " ×").tag($0) }
        }
    }

    private var audioPicker: some View {
        Picker("Audio", selection: Binding(get: { model.audioIndex ?? -1 }, set: { model.controller?.chooseAudio($0) })) {
            ForEach(model.audioTracks, id: \.index) { Text($0.displayTitle ?? "Piste \($0.index)").tag($0.index) }
        }
    }

    private var subtitlePicker: some View {
        Picker("Sous-titres", selection: Binding(get: { model.subtitleIndex }, set: { model.controller?.chooseSubtitle($0) })) {
            Text("Désactivés").tag(-1)
            ForEach(model.subtitleTracks, id: \.index) { Text($0.displayTitle ?? "Piste \($0.index)").tag($0.index) }
        }
    }

    private var qualityPicker: some View {
        Picker("Qualité", selection: Binding(get: { model.quality ?? 0 }, set: { model.controller?.chooseQuality($0 == 0 ? nil : $0) })) {
            ForEach(PlayerModel.qualities, id: \.label) { Text($0.label).tag($0.bitrate ?? 0) }
        }
    }

    /// La barre du système : dans une capsule de verre de 44 pt, l'écoulé à gauche, le restant à droite.
    private var scrubber: some View {
        HStack(spacing: 12) {
            Text(Self.time(model.scrubbing ?? model.elapsed))
            Scrubber(model: model)
            Text("−" + Self.time(max(0, model.duration - (model.scrubbing ?? model.elapsed))))
        }
        .font(.system(size: Self.pad ? 13 : 12, weight: .semibold)).monospacedDigit()
        .foregroundStyle(.white.opacity(0.55))
        .padding(.horizontal, 16)
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
    }

    private func circle(_ symbol: String, _ label: String, size: CGFloat, font: Font, action: @escaping () -> Void) -> some View {
        // Le verre posé sur un bouton nu : `.glass` ajouterait sa marge, le rond serait trop grand.
        Button(action: action) {
            Image(systemName: symbol).font(font).frame(width: size, height: size).contentShape(.circle)
        }
        .buttonStyle(.plain).pointer()
        .glassEffect(.regular.interactive(), in: .circle)
        .foregroundStyle(.white)
        .accessibilityLabel(label)
    }

    /// « 0:19 » ou « 1:02:45 », comme le système.
    static func time(_ seconds: Double) -> String {
        PlaybackProgress.time(seconds)
    }
}

/// La barre de progression : on la touche ou on la glisse n'importe où, elle grossit pendant le geste.
struct Scrubber: View {
    @Bindable var model: PlayerModel
    #if targetEnvironment(macCatalyst)
    private static let mac = true
    #else
    private static let mac = false
    #endif
    @State private var dragging = false
    @State private var width: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let position = model.scrubbing ?? model.elapsed
            let progress = PlaybackProgress.fraction(at: position, duration: model.duration)
            let active = dragging || model.hovering != nil
            let target = model.scrubbing ?? model.hovering
            // Comme la barre de l'Apple TV : fine au repos, plus épaisse sous la souris ; un trait blanc
            // marque l'endroit visé.
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(Color.echoGradient).frame(width: geometry.size.width * progress)
            }
            // 8 pt comme le système, un peu plus épaisse sous le doigt ou la souris ; sur Mac, 5 pt et un bouton rond.
            .frame(height: Self.mac ? 5 : active ? 12 : 8)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                if Self.mac {
                    Circle().fill(.white).frame(width: 19, height: 19)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .offset(x: geometry.size.width * progress - 9.5)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .leading) {
                if let target, model.duration > 0 {
                    Capsule().fill(.white).frame(width: 3, height: 20)
                        .shadow(color: .black.opacity(0.45), radius: 1)
                        .offset(x: geometry.size.width * PlaybackProgress.fraction(at: target, duration: model.duration) - 1.5)
                        .allowsHitTesting(false)
                }
            }
            // L'aperçu au-dessus de l'endroit visé (au doigt ou sous la souris), sans sortir de l'écran.
            .overlay(alignment: .bottomLeading) {
                if let preview = model.preview, let target = model.scrubbing ?? model.hovering, model.duration > 0 {
                    let width = min(240, geometry.size.width)
                    let height = width * preview.size.height / max(preview.size.width, 1)
                    VStack(spacing: 6) {
                        Image(uiImage: preview).resizable()
                            .frame(width: width, height: height)
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.6), lineWidth: 1))
                        Text(Duration.seconds(target).formatted(.time(pattern: target >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                            .font(.caption.weight(.semibold)).monospacedDigit()
                    }
                    .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
                    .offset(x: min(max(geometry.size.width * PlaybackProgress.fraction(at: target, duration: model.duration) - width / 2, 0), geometry.size.width - width),
                            y: -20)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard let target = PlaybackProgress.position(x: drag.location.x, width: geometry.size.width,
                                                                 duration: model.duration) else { return }
                    dragging = true
                    model.scrubbing = target
                    model.controller?.preview(at: target)
                }
                .onEnded { _ in
                    dragging = false
                    if let target = model.scrubbing { model.controller?.seek(to: target) }
                    model.scrubbing = nil
                    model.preview = nil
                    model.scheduleHide()
                })
        }
        .frame(height: 16)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                guard model.scrubbing == nil,
                      let target = PlaybackProgress.position(x: point.x, width: width, duration: model.duration) else { return }
                model.hovering = target
                model.controller?.preview(at: target)
            case .ended:
                model.hovering = nil
                if model.scrubbing == nil { model.preview = nil }
                model.scheduleHide()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.snappy(duration: 0.2), value: dragging)
        .animation(.snappy(duration: 0.2), value: model.hovering == nil)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(Duration.seconds(model.elapsed).formatted(.time(pattern: .hourMinuteSecond)))
        .accessibilityAdjustableAction { direction in
            model.controller?.skip(direction == .increment ? 30 : -10)
        }
    }
}

/// La barre de volume, du même dessin que la barre de progression. Elle règle le volume de
/// l'appareil par le curseur caché de `MPVolumeView`, seul moyen offert par iOS.
struct VolumeBar: View {
    @Bindable var model: PlayerModel

    var body: some View {
        // Le curseur du système, avec son bouton natif ; par UIKit, qui laisse choisir la couleur de la
        // partie remplie (le Slider de SwiftUI restait bleu sur Mac).
        NativeVolumeSlider(value: model.isMuted ? 0 : model.volume) { value, editing in
            model.adjustingVolume = editing
            model.volume = value
            model.controller?.setVolume(value)
            if !editing { model.scheduleHide() }
        }
        .frame(height: 34)
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue(Int(model.volume * 100).formatted() + " %")
        .accessibilityAdjustableAction { direction in
            model.volume = min(max(model.volume + (direction == .increment ? 0.1 : -0.1), 0), 1)
            model.controller?.setVolume(model.volume)
        }
    }
}

/// AirPlay : notre icône bien centrée, et le bouton du système, invisible, par-dessus pour le toucher.
struct AirPlayButton: View {
    var body: some View {
        // Taille et cadre donnés par l'appelant : la même icône que ses voisines.
        Image(systemName: "airplay.video")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { RoutePicker(video: true).opacity(0.02) }
            .accessibilityElement()
            .accessibilityLabel("AirPlay")
            .accessibilityAddTraits(.isButton)
    }
}

/// La vidéo en cours hors du lecteur plein écran (en PiP) : la mini-barre de la navigation la montre.
@Observable
final class NowPlaying {
    static let shared = NowPlaying()
    var title: String?
    var subtitle: String?
    var poster: URL?
    var isPlaying = false
    /// Vrai pendant le PiP : le lecteur plein écran est fermé, la vidéo continue.
    var minimized = false
    @ObservationIgnored weak var controller: PlayerController?

    var showsMiniPlayer: Bool { minimized && title != nil }

    func show(_ item: Item, poster: URL?, controller: PlayerController) {
        title = item.type == "Episode" ? item.seriesName ?? item.title : item.title
        subtitle = item.type == "Episode" ? [item.episodeLabel, item.name].compactMap(\.self).joined(separator: " · ") : nil
        self.poster = poster
        self.controller = controller
    }

    func clear(_ controller: PlayerController) {
        guard self.controller === controller else { return }
        title = nil
        minimized = false
        isPlaying = false
        self.controller = nil
    }
}

/// La mini-barre ne se montre que pendant une vidéo : `isEnabled` demande iOS 26.1.
struct MiniPlayerAccessory: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: NowPlaying.shared.showsMiniPlayer) { VideoMiniPlayer() }
        } else {
            content
        }
    }
}

/// Dans la barre d'onglets pendant le PiP, comme le mini-lecteur de Platine : un toucher rouvre
/// le lecteur, la croix arrête tout.
struct VideoMiniPlayer: View {
    private var now = NowPlaying.shared

    var body: some View {
        MiniPlayerBar(title: now.title ?? "", subtitle: now.subtitle, playing: now.isPlaying,
                      toggle: { now.controller?.togglePlay() }) {
            Artwork(url: now.poster)
                .frame(width: 30, height: 44)
                .clipShape(.rect(cornerRadius: 6))
        } trailing: {
            Button { now.controller?.closeFromMiniPlayer() } label: {
                Image(systemName: "xmark").frame(width: 36, height: 36)
            }
            .accessibilityLabel("Arrêter")
            .pointer()
        }
        .onTapGesture { now.controller?.restoreFromMiniPlayer() }
    }
}
#endif


#if !os(tvOS)
/// `UISlider`, blanc, avec le bouton du système.
struct NativeVolumeSlider: UIViewRepresentable {
    let value: Float
    let changed: (Float, Bool) -> Void

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        #if targetEnvironment(macCatalyst)
        // Sur Mac, choisir la couleur des pistes lève une exception (le lecteur plantait) : seule la
        // teinte est permise, et le Mac la remplace par sa couleur d'accent.
        slider.tintColor = .white
        #else
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        #endif
        slider.addTarget(context.coordinator, action: #selector(Coordinator.moved(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.ended(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.changed = changed
        if !slider.isTracking { slider.value = value }
    }

    func makeCoordinator() -> Coordinator { Coordinator(changed: changed) }

    final class Coordinator: NSObject {
        var changed: (Float, Bool) -> Void
        init(changed: @escaping (Float, Bool) -> Void) { self.changed = changed }
        @objc func moved(_ slider: UISlider) { changed(slider.value, true) }
        @objc func ended(_ slider: UISlider) { changed(slider.value, false) }
    }
}
#endif

