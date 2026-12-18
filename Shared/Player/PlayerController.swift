import AVKit
import MediaPlayer
import SwiftUI

extension Notification.Name {
    /// Une lecture s'arrête : les rayons « Reprendre » et les fiches se rechargent.
    static let playbackEnded = Notification.Name("playbackEnded")
}

/// Le lecteur, sur le HLS de Jellyfin : il rend compte de la lecture au serveur, propose de
/// passer l'intro et enchaîne l'épisode suivant. Sous-titres texte en pistes WebVTT, PiP, AirPlay.
/// Nos propres commandes sur une couche vidéo : `PlayerControls` (iPhone, iPad, Mac) et
/// `TVPlayerOverlay` (Apple TV, à l'image du lecteur du système, plus l'aperçu au défilement).
final class PlayerController: UIViewController {
    private static let players = NSHashTable<PlayerController>.weakObjects()
    let childPlayback: Bool
    private let jellyfin: Jellyfin
    private let companions: [Jellyfin]
    private var item: Item
    private var audio: Int?
    /// Le choix de la fiche : nil = défaut du serveur, -1 = aucun.
    private var subtitle: Int?
    /// Le débit maximal choisi (bit/s) ; nil = la meilleure qualité, copiée si possible.
    private var quality: Int?
    private var session: VideoPlayback?
    private var previews: VideoPreviews?
    private var lifetime = PlaybackLifetime()
    private var ending: Task<Void, Never>?
    private var nextEpisode: Task<Void, Never>?
    private var subtitleSelection: Task<Void, Never>?
    /// Les sous-titres texte du flux, dans l'ordre de ses pistes.
    private var texts: [MediaStream] = []
    private var intro: ClosedRange<Double>?
    /// Le générique de fin : « Épisode suivant » s'y propose (sans segment, les 30 dernières secondes).
    private var outro: ClosedRange<Double>?
    private var loading: Task<Void, Never>?
    private var inPictureInPicture = false
    private(set) var player: AVPlayer?
    private let playerView = PlayerLayerView()
    private(set) var pictureInPicture: AVPictureInPictureController?
    /// Fermé depuis la mini-barre : le PiP s'arrête sans rouvrir le lecteur.
    private var closingFromMiniPlayer = false
    #if os(tvOS)
    let overlay = TVPlayerOverlay()
    private var playbackStatus: NSKeyValueObservation?
    private var sequence: PlaybackSequence?
    private var sequenceTask: Task<Void, Never>?
    private var creditsTask: Task<Void, Never>?
    /// Le « À l'écoute » du Centre de contrôle, comme le lecteur du système.
    private var nowPlayingSession: MPNowPlayingSession?
    #else
    /// Le curseur de volume du système, caché : notre barre le pilote, et sa présence retire la bulle de volume d'iOS.
    private let systemVolume = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 10, height: 10))
    let model = PlayerModel()
    #endif

    /// Ferme aussi les lecteurs d'une autre fenêtre et le PiP avant de changer de profil.
    static func stopForProfileChange() {
        for controller in players.allObjects {
            controller.closingFromMiniPlayer = true
            controller.pictureInPicture?.stopPictureInPicture()
            controller.close()
            controller.presentingViewController?.dismiss(animated: false)
        }
    }

    private static func current(_ client: Jellyfin, child: Bool) -> Bool {
        let session = Session.shared
        guard let active = session.jellyfin, session.current != nil else { return false }
        return session.isChild == child && client.cache.isValid && active.cache === client.cache
            && active.server == client.server && active.userId == client.userId && active.token == client.token
    }

    /// Uniquement depuis le catalogue de l'enfant. Aucune séance de groupe ou vidéo locale.
    static func playForChild(_ item: Item, with jellyfin: Jellyfin) {
        guard current(jellyfin, child: true), item.isChildVideo,
              let top = UIApplication.topViewController, !(top is PlayerController) else { return }
        let controller = PlayerController(jellyfin: jellyfin, companions: [], item: item, audio: nil, subtitle: nil)
        top.present(controller, animated: true)
        controller.start(item, at: PlaybackPosition.resume(item.resumeSeconds, duration: item.runtime))
    }

    static func play(_ item: Item, with jellyfin: Jellyfin, fromStart: Bool = false, audio: Int? = nil, subtitle: Int? = nil) {
        // Un double appui, ou un lien reçu pendant la lecture, n'ouvre pas un second lecteur.
        guard current(jellyfin, child: false),
              let top = UIApplication.topViewController, !(top is PlayerController) else { return }
        #if DEBUG
        // `-debugNativePlayer YES` (mode démo) : le lecteur du système, modèle du nôtre, pour comparer.
        if UserDefaults.standard.bool(forKey: "debugNativePlayer") {
            let native = AVPlayerViewController()
            let playerItem = AVPlayerItem(asset: AVURLAsset(url: Demo.video(item.id), options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"]))
            let title = AVMutableMetadataItem()
            title.identifier = .commonIdentifierTitle
            title.value = item.title as NSString
            title.extendedLanguageTag = "und"
            let overview = AVMutableMetadataItem()
            overview.identifier = .commonIdentifierDescription
            overview.value = (item.overview ?? "") as NSString
            overview.extendedLanguageTag = "und"
            playerItem.externalMetadata = [title, overview]
            native.player = AVPlayer(playerItem: playerItem)
            native.player?.isMuted = UserDefaults.standard.bool(forKey: "debugMute")
            native.modalPresentationStyle = .fullScreen
            top.present(native, animated: true) { native.player?.play() }
            return
        }
        #endif
        #if !os(tvOS)
        // Une vidéo en PiP laisse la place à la nouvelle.
        NowPlaying.shared.controller?.closeFromMiniPlayer()
        #endif
        let others = Session.shared.companionClients
        let group = Session.shared.companions
        func present(at seconds: Double) {
            guard current(jellyfin, child: false), group == Session.shared.companions else { return }
            let controller = PlayerController(jellyfin: jellyfin, companions: others.map(\.jellyfin),
                                              item: item, audio: audio, subtitle: subtitle)
            top.present(controller, animated: true)
            controller.start(item, at: PlaybackPosition.resume(seconds, duration: item.runtime))
        }
        guard !fromStart, !others.isEmpty else { return present(at: fromStart ? 0 : item.resumeSeconds) }
        let viewers = [(Session.shared.userName, jellyfin)] + others.map { ($0.account.userName, $0.jellyfin) }
        Task {
            let positions = await orderedMap(viewers) { viewer in
                (viewer.0, try? await viewer.1.resumeSeconds(item.id))
            }
            guard !Task.isCancelled, current(jellyfin, child: false), group == Session.shared.companions,
                  UIApplication.topViewController === top else { return }
            let choices = ResumeOption.choices(positions, duration: item.runtime)
            guard choices.count > 1 else { return present(at: choices.first?.seconds ?? item.resumeSeconds) }
            let alert = UIAlertController(title: "Reprendre où ?", message: item.title, preferredStyle: .alert)
            @MainActor func choose(_ seconds: Double) {
                // La présentation du lecteur doit attendre la fermeture de l'alerte.
                if let transition = top.presentedViewController?.transitionCoordinator,
                   transition.animate(alongsideTransition: nil, completion: { _ in present(at: seconds) }) { return }
                present(at: seconds)
            }
            for option in choices where option.seconds > 0 {
                let seconds = option.seconds
                let time = Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
                let names = option.names.joined(separator: ", ")
                alert.addAction(UIAlertAction(title: "Reprendre à \(time) (\(names))", style: .default) { _ in choose(seconds) })
            }
            let fresh = choices.first { $0.seconds == 0 }?.names ?? []
            let start = fresh.isEmpty ? "Depuis le début" : "Depuis le début (\(fresh.joined(separator: ", ")))"
            alert.addAction(UIAlertAction(title: start, style: .default) { _ in choose(0) })
            alert.addAction(UIAlertAction(title: "Annuler", style: .cancel))
            top.present(alert, animated: true)
        }
    }

    private init(jellyfin: Jellyfin, companions: [Jellyfin], item: Item, audio: Int?, subtitle: Int?) {
        childPlayback = Session.shared.isChild
        self.jellyfin = jellyfin
        self.companions = companions
        self.item = item
        self.audio = audio
        self.subtitle = subtitle
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        let player = AVPlayer()
        player.appliesMediaSelectionCriteriaAutomatically = false
        #if DEBUG
        // `-debugMute YES` : sans le son, pour les essais en simulateur.
        player.isMuted = UserDefaults.standard.bool(forKey: "debugMute")
        #endif
        self.player = player
        Self.players.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    #if os(tvOS)
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // Garder les commandes sur fond sombre, quelle que soit l'apparence de tvOS.
        overrideUserInterfaceStyle = .dark
        playerView.playerLayer.player = player
        playerView.frame = view.bounds
        playerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(playerView)
        if !childPlayback, AVPictureInPictureController.isPictureInPictureSupported() {
            let pip = AVPictureInPictureController(playerLayer: playerView.playerLayer)
            pip?.delegate = self
            pictureInPicture = pip
        }
        overlay.controller = self
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlay)
        // Le glisser sur la surface tactile de la télécommande : défiler, ouvrir les infos.
        let pan = UIPanGestureRecognizer(target: overlay, action: #selector(TVPlayerOverlay.panned(_:)))
        pan.delegate = overlay
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)
        let menu = UITapGestureRecognizer(target: overlay, action: #selector(TVPlayerOverlay.menuPressed))
        menu.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menu)
        if let player {
            let session = MPNowPlayingSession(players: [player])
            session.automaticallyPublishesNowPlayingInfo = true
            session.becomeActiveIfPossible()
            nowPlayingSession = session
        }
    }

    // Sans rien de focalisable, les appuis de la télécommande arrivent ici.
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed, !inPictureInPicture { view.window?.avDisplayManager.preferredDisplayCriteria = nil }
    }

    /// Si le contrôleur reçoit directement l'appui pendant une transition de focus.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first, press.type != .menu else { return }
        if press.responder !== self || !overlay.handle(press.type, at: press.timestamp) {
            super.pressesBegan(presses, with: event)
        }
    }
    #else
    override var prefersStatusBarHidden: Bool { !model.controlsVisible }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // Le verre des commandes en sombre, comme le lecteur natif, quel que soit le réglage du système.
        overrideUserInterfaceStyle = .dark
        playerView.playerLayer.player = player
        playerView.frame = view.bounds
        playerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(playerView)
        systemVolume.alpha = 0.01
        view.addSubview(systemVolume)

        if !childPlayback, AVPictureInPictureController.isPictureInPictureSupported() {
            let pip = AVPictureInPictureController(playerLayer: playerView.playerLayer)
            pip?.canStartPictureInPictureAutomaticallyFromInline = true
            pip?.delegate = self
            pictureInPicture = pip
        }

        // Pincer pour remplir l'écran (l'image est rognée), écarter pour revenir au format d'origine.
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))

        model.controller = self
        model.canPictureInPicture = pictureInPicture != nil
        model.isMuted = player?.isMuted ?? false
        let controls = UIHostingController(rootView: PlayerControls(model: model))
        controls.view.backgroundColor = .clear
        addChild(controls)
        controls.view.frame = view.bounds
        controls.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controls.view)
        controls.didMove(toParent: self)
    }

    /// Comme le système : la vidéo ne passe pas sous l'encoche ni les bords arrondis en paysage.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        #if targetEnvironment(macCatalyst)
        // Sur Mac, la vidéo se centre sous la barre de titre de la fenêtre, comme le lecteur du système.
        playerView.frame = view.bounds.inset(by: UIEdgeInsets(top: safe.top, left: 0, bottom: 0, right: 0))
        #else
        playerView.frame = view.bounds.inset(by: UIEdgeInsets(top: 0, left: safe.left, bottom: 0, right: safe.right))
        #endif
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        guard pinch.state == .ended else { return }
        playerView.playerLayer.videoGravity = pinch.scale > 1 ? .resizeAspectFill : .resizeAspect
    }
    #endif

    func start(_ item: Item, at seconds: Double) {
        guard Self.current(jellyfin, child: childPlayback),
              !childPlayback || (item.id == self.item.id && item.isChildVideo) else { return }
        stop()
        let opening = lifetime.begin()
        loading = Task { await load(item, at: seconds, opening: opening) }
    }

    private func active(_ opening: UUID) -> Bool {
        lifetime.accepts(opening) && !Task.isCancelled && Self.current(jellyfin, child: childPlayback)
    }

    // MARK: Chargement

    private func load(_ next: Item, at seconds: Double, opening: UUID) async {
        guard active(opening), let player else { return }
        item = next
        #if os(tvOS)
        let still = next.type == "Episode" && next.has("Primary")
        overlay.show(next, at: seconds, poster: still ? jellyfin.landscape(next) : jellyfin.poster(next))
        #else
        model.show(next)
        NowPlaying.shared.show(next, poster: jellyfin.poster(next), controller: self)
        #endif
        do {
            if childPlayback {
                // Revalider les droits sur le serveur, y compris si la fiche est restée à l'écran.
                let verified: Item = try await jellyfin.get("Items/\(next.id)", [
                    "userId": jellyfin.userId, "fields": "PlayAccess,MediaSources,MediaStreams"
                ])
                guard active(opening) else { return }
                guard verified.id == next.id, verified.isChildVideo else { throw Jellyfin.Failure.status(403) }
                item = verified
            }
            let source: MediaSource, playSession: String?, playerItem: AVPlayerItem
            if let (saved, file) = download(item.id) {
                // Hors ligne : le fichier enregistré, avec les pistes connues au téléchargement.
                source = saved.mediaSources?.first ?? MediaSource(id: saved.id, mediaStreams: saved.mediaStreams, transcodingUrl: nil,
                                                                  defaultAudioStreamIndex: nil, defaultSubtitleStreamIndex: nil)
                playSession = nil
                texts = saved.textSubtitles
                playerItem = AVPlayerItem(asset: AVURLAsset(url: file))
            } else if Demo.isDemo(jellyfin.server) {
                // Mode démo : l'extrait en MP4 (sous-titres compris), servi par Git LFS.
                source = item.mediaSources?.first ?? MediaSource(id: item.id, mediaStreams: item.streams, transcodingUrl: nil,
                                                                 defaultAudioStreamIndex: nil, defaultSubtitleStreamIndex: nil)
                playSession = nil
                texts = item.textSubtitles
                playerItem = AVPlayerItem(asset: AVURLAsset(url: Demo.video(item.id),
                                                            options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"]))
            } else {
                let info = try await jellyfin.playbackInfo(item, audio: audio, subtitle: subtitle, maxBitrate: quality)
                guard active(opening) else { return }
                guard let first = info.mediaSources.first, let path = first.transcodingUrl else {
                    throw Jellyfin.Failure.status(415)
                }
                source = first
                playSession = info.playSessionId
                texts = (source.mediaStreams ?? []).filter { $0.type == "Subtitle" && $0.isTextSubtitleStream == true }
                guard let url = Self.streamURL(path, texts: texts, jellyfin: jellyfin, keepsBitrate: quality != nil) else {
                    throw URLError(.badURL)
                }
                let audioIndex = audio ?? source.defaultAudioStreamIndex
                let track = source.mediaStreams?.first { $0.type == "Audio" && $0.index == audioIndex }
                playerItem = AVPlayerItem(asset: SubtitleFix.asset(url, audio: track))
            }
            playerItem.externalMetadata = metadata()
            // L'image reste cachée (le chargement tourne) jusqu'à la bonne position : sans quoi une
            // reprise montre le début du film un instant.
            playerView.isHidden = true
            player.replaceCurrentItem(with: playerItem)
            try await Self.waitUntilReady(playerItem)
            guard active(opening) else { return }
            if let error = playerItem.error { throw error }
            // Une relance audio, qualité ou sous-titres garde la position exacte, même au générique.
            var start = seconds.isFinite ? max(0, seconds) : 0
            #if DEBUG
            // `-debugStart 300` : la lecture part de là (vérifier les sous-titres sur Séjour).
            start = max(start, UserDefaults.standard.double(forKey: "debugStart"))
            #endif
            if start > 0 { await player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
            guard active(opening) else { return }
            let shownSubtitle = subtitle ?? source.defaultSubtitleStreamIndex ?? -1
            await selectSubtitle(shownSubtitle, in: playerItem, opening: opening)
            guard active(opening) else { return }
            let playback = VideoPlayback(jellyfin: jellyfin, companions: companions, item: item, playerItem: playerItem, source: source,
                                         playSession: playSession, texts: texts, audio: audio, subtitle: subtitle)
            session = playback
            previews = VideoPreviews(jellyfin: jellyfin, itemID: item.id, playerItem: playerItem) { [weak self] position, image in
                guard let self, self.active(opening), self.previewTarget == position else { return }
                self.showPreview(image)
            }
            playerView.isHidden = false
            player.play()
            #if os(tvOS)
            if !childPlayback { loadSequence(opening: opening) }
            // Une attente peut commencer et finir sans aucun tick de l'horloge vidéo.
            playbackStatus = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                Task { @MainActor in
                    guard let self, self.active(opening) else { return }
                    self.overlay.updateStatus(player.timeControlStatus)
                }
            }
            #endif
            playback.begin(on: player, at: start, after: ending) { [weak self] seconds in
                guard let self, self.active(opening), seconds.isFinite else { return }
                self.tick(seconds)
            } end: { [weak self] in
                guard let self, self.active(opening) else { return }
                self.finished()
            }
            ending = nil
            #if os(tvOS)
            // La démo et certaines réponses Jellyfin fournissent des pistes sans identifiant de session.
            menus(source, subtitle: shownSubtitle)
            // Comme le lecteur du système : la télé passe à la cadence et à la dynamique (HDR) de la vidéo.
            let criteria = try? await playerItem.asset.load(.preferredDisplayCriteria)
            guard active(opening) else { return }
            view.window?.avDisplayManager.preferredDisplayCriteria = criteria
            #else
            menus(playSession == nil ? nil : source, subtitle: shownSubtitle)
            #endif
            async let segmentsTask = jellyfin.segments(item.id)
            async let trickplayTask = jellyfin.trickplay(item.id)
            async let artworkTask: Void = addArtwork(to: playerItem, opening: opening)
            let segments = await segmentsTask
            guard active(opening) else { return }
            (intro, outro) = segments
            let info = await trickplayTask
            guard active(opening) else { return }
            previews?.info = info
            if let target = previewTarget { preview(at: target) }
            #if os(tvOS) && DEBUG
            if let state = UserDefaults.standard.string(forKey: "debugOverlay") {
                try? await Task.sleep(for: .seconds(3))
                guard active(opening) else { return }
                overlay.debugShow(state)
            }
            #endif
            #if !os(tvOS) && DEBUG
            // `-debugScrub 900` : la souris survole la barre à 15 min, pour voir l'aperçu.
            let target = UserDefaults.standard.double(forKey: "debugScrub")
            if target > 0 { model.controlsVisible = true; model.hovering = target; preview(at: target) }
            #endif
            _ = await artworkTask
        } catch {
            guard active(opening), !(error is CancellationError) else { return }
            // Sans quoi le lecteur resterait noir (ou à tourner) : on le dit, et on referme.
            let alert = UIAlertController(title: "Lecture impossible", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.dismiss(animated: true) })
            present(alert, animated: true)
        }
    }

    /// L'URL HLS du serveur, avec le jeton (AVPlayer n'envoie pas d'en-têtes) et la demande de
    /// sous-titres en pistes HLS : Jellyfin les met alors *toutes* dans le manifeste, le menu
    /// les propose, et on choisit la bonne ensuite.
    static func streamURL(_ path: String, texts: [MediaStream], jellyfin: Jellyfin, keepsBitrate: Bool = false) -> URL? {
        guard var components = URLComponents(string: jellyfin.server.absoluteString + path) else { return nil }
        var query = components.queryItems ?? []
        if !query.contains(where: { ["api_key", "apikey"].contains($0.name.lowercased()) }) {
            query.append(URLQueryItem(name: "api_key", value: jellyfin.token))
        }
        // Avec `VideoBitrate`, Jellyfin refuse de copier une vidéo dont il ne connaît pas le
        // débit (MKV sans balise BPS, fréquent) et la réencode. Notre plafond (120 Mb/s) ne
        // limite rien : sans lui, le serveur remuxe ce qu'il peut. Une qualité choisie, elle, le garde.
        if !keepsBitrate { query.removeAll { $0.name == "VideoBitrate" } }
        // Sans sous-titres choisis, le serveur répond `SubtitleMethod=Encode` sans index : on
        // force le HLS. Seul un sous-titre image demandé (incrusté) garde `Encode`.
        let index = query.first { $0.name == "SubtitleStreamIndex" }?.value
        let burning = index != nil && query.contains { $0.name == "SubtitleMethod" && $0.value == "Encode" }
        if let first = texts.first, !burning {
            query.removeAll { $0.name == "SubtitleStreamIndex" || $0.name == "SubtitleMethod" }
            query += [URLQueryItem(name: "SubtitleStreamIndex", value: index ?? "\(first.index)"),
                      URLQueryItem(name: "SubtitleMethod", value: "Hls")]
        }
        components.queryItems = query
        return components.url
    }

    private nonisolated final class ReadyWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, any Error>?
        private var observation: NSKeyValueObservation?

        func install(on item: AVPlayerItem, continuation: CheckedContinuation<Void, any Error>) {
            lock.lock()
            if Task.isCancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            self.observation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                if observed.status != .unknown { self?.finish(.success(())) }
            }
            lock.unlock()
            if item.status != .unknown { finish(.success(())) }
        }

        func finish(_ result: Result<Void, any Error>) {
            lock.lock()
            let cont = continuation
            continuation = nil
            let obs = observation
            observation = nil
            lock.unlock()
            obs?.invalidate()
            cont?.resume(with: result)
        }
    }

    /// Attend la disponibilité du flux par KVO, sans boucle d'attente de 100 ms.
    private static func waitUntilReady(_ item: AVPlayerItem) async throws {
        if item.status != .unknown { return }
        let waiter = ReadyWaiter()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                waiter.install(on: item, continuation: continuation)
            }
        } onCancel: {
            waiter.finish(.failure(CancellationError()))
        }
    }

    private func download(_ id: String) -> (Item, URL)? {
        #if os(tvOS)
        nil
        #else
        childPlayback ? nil : Downloads.shared.local(id, on: jellyfin.server)
        #endif
    }

    /// Les pistes du manifeste suivent l'ordre des sous-titres texte de Jellyfin.
    private func selectSubtitle(_ index: Int, in playerItem: AVPlayerItem, opening: UUID) async {
        guard let group = try? await playerItem.asset.loadMediaSelectionGroup(for: .legible),
              active(opening), player?.currentItem === playerItem else { return }
        let position = texts.firstIndex { $0.index == index }
        // Un MP4 (démo, téléchargement) ajoute une variante « Forced » par langue : on les écarte.
        let options = AVMediaSelectionGroup.mediaSelectionOptions(from: group.options, withoutMediaCharacteristics: [.containsOnlyForcedSubtitles])
        playerItem.select(position.flatMap { options.indices.contains($0) ? options[$0] : nil }, in: group)
    }

    private func metadata() -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: String?) -> AVMetadataItem? {
            guard let value, !value.isEmpty else { return nil }
            let entry = AVMutableMetadataItem()
            entry.identifier = identifier
            entry.value = value as NSString
            entry.extendedLanguageTag = "und"
            return entry
        }
        let episode = item.type == "Episode"
        return [
            entry(.commonIdentifierTitle, episode ? item.seriesName : item.name),
            entry(.iTunesMetadataTrackSubTitle, episode ? [item.episodeLabel, item.name].compactMap(\.self).joined(separator: " — ") : nil),
            entry(.commonIdentifierDescription, item.overview),
        ].compactMap(\.self)
    }

    private func addArtwork(to playerItem: AVPlayerItem, opening: UUID) async {
        guard let url = jellyfin.poster(item), let (data, _) = try? await URLSession.shared.data(from: url),
              active(opening) else { return }
        let artwork = AVMutableMetadataItem()
        artwork.identifier = .commonIdentifierArtwork
        artwork.value = data as NSData
        artwork.dataType = kCMMetadataBaseDataType_JPEG as String
        artwork.extendedLanguageTag = "und"
        playerItem.externalMetadata.append(artwork)
    }

    // MARK: Pendant la lecture

    /// Pendant le générique d'un épisode qui a une suite : « Épisode suivant ».
    private func inCredits(_ seconds: Double) -> Bool {
        guard item.type == "Episode", item.seriesId != nil, item.runtime > 0 else { return false }
        if let outro { return outro.contains(seconds) || seconds >= outro.upperBound }
        return seconds >= item.runtime - 30
    }

    private func tick(_ seconds: Double) {
        let inIntro = intro?.contains(seconds) == true
        let inCredits = !childPlayback && self.inCredits(seconds)
        #if os(tvOS)
        let duration = player?.currentItem?.duration.seconds ?? 0
        overlay.update(elapsed: seconds, duration: duration.isFinite && duration > 0 ? duration : item.runtime)
        // Le bouton en bas à droite du lecteur de l'Apple TV, comme l'app TV.
        let wanted = inIntro ? "intro" : inCredits && sequence?.next != nil ? "next" : nil
        if wanted != shownAction {
            shownAction = wanted
            switch wanted {
            case "intro": overlay.setSkipAction("Passer l'intro") { [weak self] in self?.skipIntro() }
            case "next": overlay.setSkipAction("Épisode suivant", inInfo: false) { [weak self] in
                if let next = self?.sequence?.next { self?.selectTitle(next) }
            }
            default: overlay.setSkipAction(nil)
            }
        }
        #else
        let duration = player?.currentItem?.duration.seconds ?? 0
        model.update(elapsed: seconds, duration: duration.isFinite && duration > 0 ? duration : item.runtime,
                     status: player?.timeControlStatus ?? .paused, inIntro: inIntro, inCredits: inCredits)
        NowPlaying.shared.isPlaying = player?.timeControlStatus != .paused
        #endif
        session?.progress(at: seconds, paused: player?.timeControlStatus == .paused)
    }

    func preview(at seconds: Double) {
        previews?.preview(at: seconds)
    }

    /// L'endroit visé sur la barre, s'il y en a un.
    private var previewTarget: Double? {
        #if os(tvOS)
        overlay.scrubTarget
        #else
        model.scrubbing ?? model.hovering
        #endif
    }

    private func showPreview(_ image: UIImage?) {
        #if os(tvOS)
        overlay.preview = image
        #else
        model.preview = image
        #endif
    }

    func skipIntro() {
        guard let end = intro?.upperBound else { return }
        #if os(tvOS)
        overlay.seek(to: end)
        #else
        player?.seek(to: CMTime(seconds: end, preferredTimescale: 600))
        #endif
    }

    #if os(tvOS)
    private var shownAction: String?

    /// La vidéo démarre sans attendre les autres titres. Une même série se charge
    /// une seule fois, même si on change d'épisode ou de piste audio.
    private func loadSequence(opening: UUID) {
        if let previous = sequence {
            sequence = PlaybackSequence(title: previous.title, items: previous.items, current: item)
            if let sequence {
                overlay.showSequence(sequence, jellyfin: jellyfin)
                return
            }
        }
        let seerr = Session.shared.seerr
        sequenceTask = Task { [weak self, item, jellyfin] in
            guard let sequence = await PlaybackSequence.load(for: item, jellyfin: jellyfin, seerr: seerr),
                  let self, self.active(opening) else { return }
            self.sequence = sequence
            self.overlay.showSequence(sequence, jellyfin: jellyfin)
        }
    }

    /// La distribution n'est demandée qu'à la première ouverture des infos de ce titre.
    func loadCredits() {
        guard !childPlayback, creditsTask == nil, let opening = lifetime.current, active(opening) else { return }
        let seerr = Session.shared.seerr
        creditsTask = Task { [weak self, item, jellyfin] in
            let credits = await PlaybackCredits.load(for: item, jellyfin: jellyfin, seerr: seerr)
            guard let self, self.active(opening) else { return }
            self.overlay.showCredits(credits)
        }
    }

    func selectTitle(_ selected: Item) {
        guard !childPlayback, session != nil, let opening = lifetime.current, active(opening),
              let sequence, sequence.items[sequence.currentIndex].id == item.id,
              sequence.items.contains(where: { $0.id == selected.id }) else { return }
        if selected.id == item.id {
            overlay.closeInfo()
            return play()
        }
        playFollowing(selected)
    }

    /// Le bouton prend le focus dès qu'il paraît : un appui suffit, comme Netflix.
    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [overlay.preferredFocus] }
    #endif

    /// Fin d'un épisode (ou « Épisode suivant ») : le suivant démarre dans le même lecteur.
    func finished() {
        guard let opening = lifetime.current, session != nil, nextEpisode == nil else { return }
        guard !childPlayback, item.type == "Episode", let series = item.seriesId else { return end() }
        #if os(tvOS)
        if let sequence {
            guard let next = sequence.next else { return end() }
            return playFollowing(next)
        }
        #endif
        let current = item.id
        nextEpisode = Task {
            let next = try? await jellyfin.episodes(series, startItem: current, limit: 2).dropFirst().first
            guard active(opening) else { return }
            guard let next else { return end() }
            playFollowing(next)
        }
    }

    private func playFollowing(_ next: Item) {
        #if os(tvOS)
        overlay.closeInfo()
        #endif
        audio = nil
        subtitle = nil
        start(next, at: 0)
    }

    /// Le dernier épisode ou le film fini : on referme, PiP compris.
    private func end() {
        #if !os(tvOS)
        if inPictureInPicture { return closeFromMiniPlayer() }
        #endif
        dismiss(animated: true)
    }

    /// Les menus de pistes. Le HLS de Jellyfin ne porte qu'une piste audio : changer de langue
    /// relance le flux au même point. Hors ligne (`nil`), seules les pistes téléchargées existent.
    private func menus(_ source: MediaSource?, subtitle shown: Int) {
        let tracks = (source?.mediaStreams ?? []).filter { $0.type == "Audio" }
        let current = audio ?? source?.defaultAudioStreamIndex
        let subtitles = source == nil ? texts : (source?.mediaStreams ?? []).filter { $0.type == "Subtitle" }
        #if os(tvOS)
        if let width = source?.mediaStreams?.first(where: { $0.type == "Video" })?.width {
            overlay.updateVideoWidth(width)
        }
        overlay.streams(audio: tracks, audioIndex: current, subtitles: subtitles, subtitleIndex: shown,
                        defaultSubtitle: source?.defaultSubtitleStreamIndex)
        #else
        model.streams(audio: tracks, audioIndex: current, subtitles: subtitles,
                      subtitleIndex: shown, online: source != nil, quality: quality)
        #endif
    }

    func chooseAudio(_ index: Int) {
        guard index != (audio ?? session?.source.defaultAudioStreamIndex) else { return }
        audio = index
        start(item, at: player?.currentTime().seconds ?? 0)
    }

    /// Un sous-titre texte change sur place ; un sous-titre image est incrusté par le serveur, et
    /// en sortir ou y entrer relance le flux.
    func chooseSubtitle(_ index: Int) {
        let streams = session?.source.mediaStreams ?? []
        func burned(_ index: Int?) -> Bool {
            streams.first { $0.index == index }.map { $0.type == "Subtitle" && $0.isTextSubtitleStream != true } ?? false
        }
        let wasBurned = burned(subtitle ?? session?.source.defaultSubtitleStreamIndex)
        subtitle = index
        if wasBurned || burned(index) {
            start(item, at: player?.currentTime().seconds ?? 0)
        } else if let playerItem = player?.currentItem, let opening = lifetime.current {
            session?.subtitle = index
            subtitleSelection?.cancel()
            subtitleSelection = Task { await selectSubtitle(index, in: playerItem, opening: opening) }
        }
        #if os(tvOS)
        overlay.subtitleIndex = index
        #else
        model.subtitleIndex = index
        #endif
    }

    func chooseQuality(_ bitrate: Int?) {
        guard bitrate != quality else { return }
        quality = bitrate
        start(item, at: player?.currentTime().seconds ?? 0)
    }

    // MARK: Fin

    /// L'ouverture est invalidée avant toute suspension, y compris si le même titre revient aussitôt.
    private func stop() {
        lifetime.stop()
        loading?.cancel()
        loading = nil
        nextEpisode?.cancel()
        nextEpisode = nil
        subtitleSelection?.cancel()
        subtitleSelection = nil
        previews?.cancel()
        previews = nil
        intro = nil
        outro = nil
        if let session, let player { ending = session.stop(on: player) }
        session = nil
        player?.pause()
        #if os(tvOS)
        playbackStatus = nil
        sequenceTask?.cancel()
        sequenceTask = nil
        creditsTask?.cancel()
        creditsTask = nil
        shownAction = nil
        overlay.setSkipAction(nil)
        #endif
    }

    private func close() {
        stop()
        Self.players.remove(self)
        #if !os(tvOS)
        NowPlaying.shared.clear(self)
        #endif
        player?.replaceCurrentItem(with: nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed, !inPictureInPicture { close() }
    }
}

#if os(tvOS)
// MARK: Bouton « Passer l'intro » (Apple TV)

/// Le lecteur déplace le bouton avec sa barre. Le focus reste géré par tvOS.
final class SkipButton: UIButton {
    static let height: CGFloat = 80
    private var run: () -> Void = {}

    init() {
        super.init(frame: .zero)
        // Un rectangle aux coins à peine arrondis : le style par défaut de tvOS en ferait une pilule.
        var configuration = UIButton.Configuration.player()
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = 14
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 40, bottom: 0, trailing: 40)
        self.configuration = configuration
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.required, for: .horizontal)
        isEnabled = false
        alpha = 0
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 290),
        ])
        addAction(UIAction { [weak self] _ in self?.run() }, for: .primaryActionTriggered)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setAction(_ title: String?, run: @escaping () -> Void) {
        self.run = run
        isEnabled = title != nil
        guard let title else { return }
        configuration?.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
        ]))
    }
}

#endif

#if !os(tvOS)
// MARK: Commandes (iPhone, iPad, Mac)

extension PlayerController {
    func togglePlay() {
        guard let player else { return }
        player.timeControlStatus == .paused ? player.play() : player.pause()
        model.isPlaying = player.timeControlStatus != .paused
        NowPlaying.shared.isPlaying = model.isPlaying
    }

    func skip(_ seconds: Double) {
        guard let player else { return }
        seek(to: player.currentTime().seconds + seconds)
    }

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, model.duration > 0 ? model.duration - 1 : seconds))
        model.elapsed = target
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setRate(_ rate: Float) {
        guard let player else { return }
        player.defaultRate = rate
        if player.timeControlStatus != .paused { player.rate = rate }
        model.rate = rate
    }

    func setVolume(_ volume: Float) {
        if player?.isMuted == true { toggleMute() }
        #if targetEnvironment(macCatalyst)
        if SystemVolume.setMac(volume) { return }
        #endif
        systemVolume.subviews.compactMap { $0 as? UISlider }.first?.value = volume
    }

    func toggleMute() {
        guard let player else { return }
        player.isMuted.toggle()
        model.isMuted = player.isMuted
    }

    func togglePictureInPicture() {
        guard let pictureInPicture else { return }
        pictureInPicture.isPictureInPictureActive ? pictureInPicture.stopPictureInPicture() : pictureInPicture.startPictureInPicture()
    }

    func closePlayer() { dismiss(animated: true) }

    /// La mini-barre : le lecteur revient en plein écran, le PiP s'arrête.
    func restoreFromMiniPlayer() { pictureInPicture?.stopPictureInPicture() }

    /// La mini-barre : on arrête tout, sans rouvrir le lecteur.
    func closeFromMiniPlayer() {
        guard inPictureInPicture else { return }
        closingFromMiniPlayer = true
        pictureInPicture?.stopPictureInPicture()
    }
}
#endif

// MARK: Picture in Picture

extension PlayerController: AVPictureInPictureControllerDelegate {
    /// Le PiP part : le lecteur plein écran s'efface, on retrouve l'app et la mini-barre.
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        inPictureInPicture = true
        #if !os(tvOS)
        NowPlaying.shared.minimized = true
        #endif
        if presentingViewController != nil { dismiss(animated: true) }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        inPictureInPicture = false
        #if !os(tvOS)
        NowPlaying.shared.minimized = false
        #endif
        if presentingViewController == nil || closingFromMiniPlayer { close() }
        closingFromMiniPlayer = false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard !closingFromMiniPlayer, Self.current(jellyfin, child: false),
              presentingViewController == nil, let top = UIApplication.topViewController else {
            return completionHandler(true)
        }
        // Le lecteur revient : il ne faut pas le fermer à l'arrêt du PiP.
        inPictureInPicture = false
        top.present(self, animated: true) { completionHandler(true) }
    }
}

/// Une vue dont la couche est celle du lecteur : la vidéo suit la taille de l'écran, et le PiP s'y accroche.
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

extension UIApplication {
    static var topViewController: UIViewController? {
        let scenes = shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
