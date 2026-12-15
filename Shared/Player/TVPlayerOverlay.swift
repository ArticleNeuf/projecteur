#if os(tvOS)
import AVKit
import SwiftUI
import UIKit

/// Les commandes du lecteur sur Apple TV, copie du lecteur du système (tvOS 27, mesuré dans le
/// simulateur avec `-debugNativePlayer`). En plus : l'aperçu trickplay de Jellyfin au défilement.
///
/// La télécommande, comme le système :
/// - en lecture, gauche/droite : ±10 s, la barre seule paraît 2,5 s avec l'icône du saut ;
/// - en lecture, clic : pause, la barre complète (titre, pastilles, « Infos ») ;
/// - en pause, clic : lecture, tout s'efface ;
/// - en pause, gauche/droite ou glisser : on défile (vignette, aiguille) ; clic pour y aller et
///   reprendre, Menu pour revenir ;
/// - haut : les pastilles ; bas : les infos ; Menu : ferme ce qui est ouvert, puis le lecteur.
final class TVPlayerOverlay: UIView {
    enum State { case hidden, mini, bar, scrubbing, buttons, info }

    weak var controller: PlayerController?
    private(set) var state = State.hidden
    /// La position visée pendant le défilement.
    private(set) var scrubTarget: Double?
    var preview: UIImage? { didSet { layoutPreview() } }
    var subtitleIndex = -1 { didSet { rebuildMenus() } }

    private var elapsed: Double = 0
    private var duration: Double = 0
    private var isPlaying = false
    private var buffering = true
    private var hiding: Task<Void, Never>?
    private var audioTracks: [MediaStream] = []
    private var audioIndex: Int?
    private var subtitleTracks: [MediaStream] = []
    private var defaultSubtitle: Int?
    /// Le dernier sous-titre montré : « Activés » y revient.
    private var lastSubtitle: Int?
    /// Le panneau Infos à moitié tiré par le doigt (0 à 1).
    private var reveal: CGFloat = 0
    private var panStart: Double = 0

    private static let edge: CGFloat = 80

    private let gradient = CAGradientLayer()
    private let bar = UIView()
    private let track = UIVisualEffectView(effect: UIGlassEffect(style: .clear))
    private let fill = UIView()
    /// La position de lecture : un trait sur la barre.
    private let marker = UIView()
    /// La position visée au défilement : l'aiguille qui traverse la barre sous la vignette.
    private let needle = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let elapsedLabel = UILabel()
    private let rightHint = UIImageView()
    private let inlineSpinner = UIActivityIndicatorView(style: .medium)
    private let remainingLabel = UILabel()
    private let infoHint = TVPill(selected: false)
    private let buttons = UIStackView()
    private let subtitlesButton = TVRoundButton(symbol: "captions.bubble")
    private let audioButton = TVRoundButton(symbol: "waveform")
    private let spinner = UIActivityIndicatorView(style: .large)
    private let previewView = UIImageView()
    private let info = TVInfoPanel()
    private var fillWidth: NSLayoutConstraint!
    private var trackHeight: NSLayoutConstraint!
    private var fillHeight: NSLayoutConstraint!
    private var markerX: NSLayoutConstraint!
    private var needleX: NSLayoutConstraint!
    private var elapsedUnderNeedle: NSLayoutConstraint!
    private var elapsedUnderMarker: NSLayoutConstraint!
    private var previewHeight: NSLayoutConstraint!

    /// Le titre et ce qui l'accompagne : absents de la barre seule et du défilement.
    private var top: [UIView] { [titleLabel, subtitleLabel, buttons, infoHint] }
    private var timeline: [UIView] { [bar, elapsedLabel, rightHint, inlineSpinner, remainingLabel] }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Le lecteur du système est toujours en sombre : son verre aussi.
        overrideUserInterfaceStyle = .dark
        // Le système assombrit à peine le bas de l'image.
        gradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.45).cgColor]
        gradient.locations = [0.6, 1]
        gradient.opacity = 0
        layer.addSublayer(gradient)

        titleLabel.font = .systemFont(ofSize: 57, weight: .bold)
        titleLabel.textColor = .white
        subtitleLabel.font = .systemFont(ofSize: 25, weight: .semibold)
        subtitleLabel.textColor = UIColor(white: 1, alpha: 0.7)
        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
            label.textColor = .white
        }
        rightHint.tintColor = .white
        rightHint.contentMode = .center
        rightHint.image = UIImage(systemName: "pause.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .regular))
        inlineSpinner.color = .white
        inlineSpinner.hidesWhenStopped = true

        // La partie écoulée est pêche, la tête de lecture reste blanche.
        track.clipsToBounds = true
        fill.backgroundColor = UIColor(Color.brand).withAlphaComponent(0.9)
        fill.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        marker.backgroundColor = .white
        needle.backgroundColor = .white
        needle.layer.cornerRadius = 1
        needle.alpha = 0
        bar.addSubview(track)
        bar.addSubview(fill)
        bar.addSubview(marker)

        buttons.axis = .horizontal
        buttons.spacing = 24
        for button in [subtitlesButton, audioButton] {
            button.overlay = self
            buttons.addArrangedSubview(button)
        }

        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.startAnimating()

        previewView.contentMode = .scaleAspectFill
        previewView.clipsToBounds = true
        previewView.layer.cornerRadius = 12
        previewView.layer.cornerCurve = .continuous
        previewView.alpha = 0

        info.isHidden = true
        info.alpha = 0
        info.startOver = { [weak self] in
            self?.controller?.seek(to: 0)
            self?.go(.hidden)
        }

        for view in top + timeline + [needle, spinner, previewView, info] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for view in [track, fill, marker] { view.translatesAutoresizingMaskIntoConstraints = false }
        for view in top + timeline { view.alpha = 0 }

        fillWidth = fill.widthAnchor.constraint(equalToConstant: 0)
        trackHeight = track.heightAnchor.constraint(equalToConstant: 14)
        fillHeight = fill.heightAnchor.constraint(equalToConstant: 14)
        markerX = marker.centerXAnchor.constraint(equalTo: bar.leadingAnchor)
        needleX = needle.centerXAnchor.constraint(equalTo: bar.leadingAnchor)
        // Le temps écoulé suit la tête de lecture (ou l'aiguille), sans sortir de la barre.
        elapsedUnderMarker = elapsedLabel.centerXAnchor.constraint(equalTo: marker.centerXAnchor)
        elapsedUnderNeedle = elapsedLabel.centerXAnchor.constraint(equalTo: needle.centerXAnchor)
        elapsedUnderMarker.priority = .defaultHigh
        elapsedUnderNeedle.priority = .defaultHigh
        let previewX = previewView.centerXAnchor.constraint(equalTo: needle.centerXAnchor)
        previewX.priority = .defaultHigh
        previewHeight = previewView.heightAnchor.constraint(equalToConstant: 167)
        let e = Self.edge
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 84),
            titleLabel.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -243.5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -40),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: 2),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -40),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -e),
            buttons.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -247),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: e),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -e),
            bar.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -170),
            bar.heightAnchor.constraint(equalToConstant: 20),
            track.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            track.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            track.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            trackHeight,
            fill.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            fill.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            fillHeight,
            fillWidth,
            marker.widthAnchor.constraint(equalToConstant: 2),
            marker.heightAnchor.constraint(equalTo: track.heightAnchor, constant: 3),
            marker.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            markerX,
            needle.widthAnchor.constraint(equalToConstant: 2),
            needle.heightAnchor.constraint(equalToConstant: 44),
            needle.bottomAnchor.constraint(equalTo: bar.centerYAnchor, constant: 12),
            needleX,
            elapsedUnderMarker,
            elapsedLabel.leadingAnchor.constraint(greaterThanOrEqualTo: bar.leadingAnchor),
            elapsedLabel.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -141),
            rightHint.leadingAnchor.constraint(equalTo: elapsedLabel.trailingAnchor, constant: 10),
            rightHint.centerYAnchor.constraint(equalTo: elapsedLabel.centerYAnchor, constant: 1),
            rightHint.widthAnchor.constraint(equalToConstant: 36),
            rightHint.heightAnchor.constraint(equalToConstant: 39),
            rightHint.trailingAnchor.constraint(lessThanOrEqualTo: remainingLabel.leadingAnchor, constant: -20),
            inlineSpinner.centerXAnchor.constraint(equalTo: rightHint.centerXAnchor),
            inlineSpinner.centerYAnchor.constraint(equalTo: rightHint.centerYAnchor),
            remainingLabel.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -3),
            remainingLabel.centerYAnchor.constraint(equalTo: elapsedLabel.centerYAnchor),
            infoHint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: e),
            infoHint.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -94),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            // La vignette : 400 pt de large, 22 pt au-dessus de la barre, centrée sur l'aiguille.
            previewView.widthAnchor.constraint(equalToConstant: 400),
            previewHeight,
            previewView.bottomAnchor.constraint(equalTo: needle.topAnchor),
            previewX,
            previewView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: e),
            previewView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -e),
            info.leadingAnchor.constraint(equalTo: leadingAnchor, constant: e),
            info.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -e),
            info.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -48),
        ])
        applyBarHeight(14)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
        layoutBar()
    }

    private func applyBarHeight(_ height: CGFloat) {
        trackHeight.constant = height
        fillHeight.constant = height
        track.layer.cornerRadius = height / 2
        fill.layer.cornerRadius = height / 2
    }

    // MARK: Contenu

    func show(_ item: Item, poster: URL?) {
        if state == .scrubbing { go(.bar) }
        scrubTarget = nil
        preview = nil
        let episode = item.type == "Episode"
        titleLabel.text = episode ? item.seriesName ?? item.title : item.title
        subtitleLabel.text = episode ? [item.episodeLabel, item.name].compactMap(\.self).joined(separator: " — ") : nil
        elapsed = item.resumeSeconds
        duration = item.runtime
        buffering = true
        refreshHints()
        info.show(item, poster: poster)
        layoutBar()
    }

    func update(elapsed: Double, duration: Double, status: AVPlayer.TimeControlStatus) {
        self.elapsed = elapsed
        self.duration = duration
        isPlaying = status != .paused
        buffering = status == .waitingToPlayAtSpecifiedRate
        refreshHints()
        layoutBar()
    }

    func streams(audio: [MediaStream], audioIndex: Int?, subtitles: [MediaStream], subtitleIndex: Int, defaultSubtitle: Int?) {
        audioTracks = audio
        self.audioIndex = audioIndex
        subtitleTracks = subtitles
        self.defaultSubtitle = defaultSubtitle
        self.subtitleIndex = subtitleIndex
    }

    /// Les menus du système : une liste à coche, la langue en titre et le détail dessous.
    private func rebuildMenus() {
        if subtitleIndex >= 0 { lastSubtitle = subtitleIndex }
        func name(_ stream: MediaStream) -> (String, String?) {
            let language = stream.language.flatMap { Locale.current.localizedString(forLanguageCode: $0)?.capitalized }
            return (language ?? stream.displayTitle ?? "Piste \(stream.index)", language == nil ? nil : stream.displayTitle)
        }
        let on = subtitleIndex >= 0
        let fallback = lastSubtitle ?? defaultSubtitle ?? subtitleTracks.first?.index
        let languages = subtitleTracks.map { stream in
            let (title, detail) = name(stream)
            let action = UIAction(title: title, state: stream.index == subtitleIndex ? .on : .off) { [weak self] _ in
                self?.controller?.chooseSubtitle(stream.index)
            }
            action.subtitle = detail
            return action
        }
        let current = subtitleTracks.first { $0.index == (on ? subtitleIndex : fallback) }.map { name($0).0 }
        let language = UIMenu(title: "Langue", subtitle: current, children: languages)
        subtitlesButton.menu = UIMenu(title: "", children: [
            UIMenu(title: "Sous-titres", options: .displayInline, children: [
                UIAction(title: "Activés", state: on ? .on : .off) { [weak self] _ in
                    if let fallback { self?.controller?.chooseSubtitle(fallback) }
                },
                UIAction(title: "Désactivés", state: on ? .off : .on) { [weak self] _ in self?.controller?.chooseSubtitle(-1) },
            ]),
            UIMenu(options: .displayInline, children: [language]),
        ])
        subtitlesButton.isHidden = subtitleTracks.isEmpty
        audioButton.menu = UIMenu(title: "", children: [
            UIMenu(title: "Piste audio", options: .displayInline, children: audioTracks.map { stream in
                let (title, detail) = name(stream)
                let action = UIAction(title: title, state: stream.index == audioIndex ? .on : .off) { [weak self] _ in
                    self?.controller?.chooseAudio(stream.index)
                }
                action.subtitle = detail
                return action
            }),
        ])
        audioButton.isHidden = audioTracks.isEmpty
        // Le menu remplacé, le bouton se redessine : on lui redonne l'aspect de son focus.
        for button in [subtitlesButton, audioButton] { button.setNeedsUpdateConfiguration() }
    }

    /// À côté du temps, comme le système : l'icône pause en pause, le petit rond au chargement.
    private func refreshHints() {
        let barShown = state != .hidden && state != .info
        buffering && !barShown ? spinner.startAnimating() : spinner.stopAnimating()
        buffering ? inlineSpinner.startAnimating() : inlineSpinner.stopAnimating()
        rightHint.isHidden = buffering || isPlaying
    }

    private func layoutBar() {
        let width = bar.bounds.width
        guard width > 0 else { return }
        func x(_ seconds: Double) -> CGFloat { width * PlaybackProgress.fraction(at: seconds, duration: duration) }
        fillWidth.constant = x(elapsed)
        markerX.constant = x(elapsed)
        needleX.constant = x(scrubTarget ?? elapsed)
        let shown = scrubTarget ?? elapsed
        elapsedLabel.text = Self.time(shown)
        remainingLabel.text = "-" + Self.time(max(0, duration - shown))
    }

    private func layoutPreview() {
        previewView.image = preview
        if let preview, preview.size.width > 0 { previewHeight.constant = 400 * preview.size.height / preview.size.width }
        previewView.alpha = state == .scrubbing && preview != nil ? 1 : 0
        layoutBar()
    }

    /// « 23:11 » ou « 1:02:45 ».
    static func time(_ seconds: Double) -> String {
        PlaybackProgress.time(seconds, paddedMinutes: true)
    }

    // MARK: États

    /// Ce qui doit avoir le focus : la première pastille, le bouton des infos, sinon la vue elle-même.
    var preferredFocus: UIFocusEnvironment? {
        switch state {
        case .buttons: buttons.arrangedSubviews.first { !$0.isHidden }
        case .info: info
        default: self
        }
    }

    /// Hors des pastilles et des infos, c'est la vue elle-même qui a le focus : sans rien de focalisé,
    /// tvOS n'envoie plus les appuis au lecteur.
    override var canBecomeFocused: Bool { ![.buttons, .info].contains(state) }

    /// Les appuis arrivent ici, directement ou depuis une pastille focalisée.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Menu passe par `menuPressed` (un geste) : le système l'intercepte avant les appuis.
        guard let press = presses.first, press.type != .menu else { return }
        if !handle(press.type) { super.pressesBegan(presses, with: event) }
    }

    /// Le geste du bouton Menu, posé sur la vue du lecteur : sans lui, tvOS referme le lecteur d'office.
    @objc func menuPressed() { _ = handle(.menu) }

    private func go(_ next: State) {
        state = next
        reveal = 0
        hiding?.cancel()
        if next != .scrubbing { scrubTarget = nil; preview = nil }
        if next == .info { info.isHidden = false }
        gradient.opacity = next == .hidden ? 0 : 1
        let showsTop = [.bar, .buttons].contains(next)
        let showsTimeline = [.mini, .bar, .scrubbing, .buttons].contains(next)
        if next == .scrubbing {
            elapsedUnderMarker.isActive = false
            elapsedUnderNeedle.isActive = true
        } else {
            elapsedUnderNeedle.isActive = false
            elapsedUnderMarker.isActive = true
        }
        layoutBar()
        // Les infos montent du bas en poussant la barre vers le haut, comme une page qu'on fait défiler.
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
            self.applyBarHeight(next == .scrubbing ? 20 : 14)
            for view in self.top {
                view.alpha = showsTop ? 1 : 0
                view.transform = next == .info ? CGAffineTransform(translationX: 0, y: -Self.slide) : .identity
            }
            for view in self.timeline {
                // Les pastilles focalisées, le système estompe la barre et les temps.
                view.alpha = showsTimeline ? (next == .buttons ? 0.5 : 1) : 0
                view.transform = next == .info ? CGAffineTransform(translationX: 0, y: -Self.slide) : .identity
            }
            self.fill.alpha = next == .buttons ? 0 : 1
            self.needle.alpha = next == .scrubbing ? 1 : 0
            self.info.alpha = next == .info ? 1 : 0
            self.info.transform = next == .info ? .identity : CGAffineTransform(translationX: 0, y: Self.slide)
            self.layoutIfNeeded()
        } completion: { _ in
            if self.state != .info { self.info.isHidden = true }
        }
        layoutPreview()
        refreshHints()
        scheduleHide()
        controller?.setNeedsFocusUpdate()
        controller?.updateFocusIfNeeded()
    }

    /// Comme le système : la barre seule s'en va après 2,5 s, la barre complète après 5 s de lecture
    /// (15 s en pause).
    private func scheduleHide() {
        hiding?.cancel()
        let delay: Double
        switch state {
        case .mini: delay = 2.5
        case .bar: delay = isPlaying ? 5 : 15
        default: return
        }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.state == .mini || self.state == .bar else { return }
            self.go(.hidden)
        }
    }

    /// En pause, un pas de défilement (±10 s) depuis la position visée.
    private func scrub(by seconds: Double) {
        let target = min(max((scrubTarget ?? elapsed) + seconds, 0), duration)
        if state != .scrubbing { go(.scrubbing) }
        scrubTo(target)
    }

    private func scrubTo(_ target: Double) {
        scrubTarget = target
        controller?.preview(at: target)
        layoutBar()
        refreshHints()
    }

    // MARK: Télécommande

    /// Un appui arrivé jusqu'au lecteur. Faux : on le laisse au système.
    func handle(_ press: UIPress.PressType) -> Bool {
        switch (press, state) {
        case (.menu, .hidden): controller?.dismiss(animated: true)
        case (.menu, .scrubbing), (.menu, .buttons): go(.bar)
        case (.menu, _): go(.hidden)
        case (.select, .scrubbing):
            if let scrubTarget { controller?.seek(to: scrubTarget) }
            controller?.play()
            isPlaying = true
            go(.bar)
        case (.select, .hidden), (.select, .mini), (.select, .bar),
             (.playPause, .hidden), (.playPause, .mini), (.playPause, .bar), (.playPause, .scrubbing):
            if isPlaying {
                controller?.togglePlay()
                isPlaying = false
                go(.bar)
            } else {
                // La lecture reprend : tout s'efface, comme le système.
                controller?.togglePlay()
                isPlaying = true
                go(.hidden)
            }
        case (.leftArrow, .hidden), (.leftArrow, .mini), (.leftArrow, .bar), (.leftArrow, .scrubbing),
             (.rightArrow, .hidden), (.rightArrow, .mini), (.rightArrow, .bar), (.rightArrow, .scrubbing):
            let step: Double = press == .leftArrow ? -10 : 10
            if isPlaying {
                controller?.skip(step)
                if state == .bar { scheduleHide() } else { go(.mini) }
            } else {
                scrub(by: step)
            }
        case (.upArrow, .hidden), (.upArrow, .mini), (.upArrow, .bar): go(.buttons)
        case (.downArrow, .buttons): go(.bar)
        case (.downArrow, .hidden), (.downArrow, .mini), (.downArrow, .bar): go(.info)
        case (.upArrow, .info): go(.hidden)
        default: return false
        }
        return true
    }

    /// Le glisser sur la surface tactile.
    @objc func panned(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: self)
        switch pan.state {
        case .began:
            panStart = scrubTarget ?? elapsed
        case .changed:
            // Vers le bas : les infos suivent le doigt.
            if [.bar, .hidden, .mini].contains(state), move.y > 0, move.y > abs(move.x) {
                follow(min(move.y / Self.slide, 1))
                return
            }
            guard [.bar, .hidden, .mini, .scrubbing].contains(state), duration > 0, abs(move.x) > abs(move.y) else { return }
            if isPlaying {
                // En lecture, le glisser montre la barre, sans défiler, comme le système.
                if state == .hidden { go(.bar) }
                return
            }
            if state != .scrubbing { go(.scrubbing) }
            // ponytail: une largeur d'écran de glisser parcourt un quart du film ; à régler sur Séjour.
            scrubTo(min(max(panStart + move.x / max(bounds.width, 1) * duration * Self.scrubSpeed, 0), duration))
        case .ended, .cancelled:
            if reveal > 0 {
                // Tiré au-delà du tiers : le panneau finit de monter ; sinon il redescend.
                go(reveal > 0.33 && pan.state == .ended ? .info : (state == .hidden ? .hidden : .bar))
                return
            }
            guard state != .scrubbing, abs(move.y) > abs(move.x), abs(move.y) > 150 else { return }
            switch (move.y > 0, state) {
            case (true, .buttons): go(.bar)
            case (false, .bar), (false, .hidden), (false, .mini): go(.buttons)
            case (false, .info): go(.hidden)
            default: break
            }
        default: break
        }
    }

    static let scrubSpeed = 0.25
    /// La course du panneau Infos quand il monte, en points.
    static let slide: CGFloat = 260

    /// Le panneau Infos à `progress` de sa course, sous le doigt.
    private func follow(_ progress: CGFloat) {
        reveal = progress
        hiding?.cancel()
        info.isHidden = false
        info.alpha = progress
        info.transform = CGAffineTransform(translationX: 0, y: (1 - progress) * Self.slide)
        gradient.opacity = 1
        for view in top + timeline {
            view.alpha = 1 - progress
            view.transform = CGAffineTransform(translationX: 0, y: -progress * Self.slide)
        }
    }

    #if DEBUG
    /// `-debugOverlay bar|buttons|info|scrub` : un état des commandes, pour les captures.
    func debugShow(_ name: String) {
        switch name {
        case "buttons": go(.buttons)
        case "info": go(.info)
        case "scrub":
            controller?.player?.pause()
            isPlaying = false
            scrub(by: 600)
        default: go(.bar)
        }
    }
    #endif
}

// MARK: Pastilles

/// Une pastille ronde du lecteur, comme celles du système : 66 pt de verre sombre, l'icône blanche ;
/// au focus, blanche pleine et un peu plus grande, l'icône foncée. Elle ne prend le focus que quand
/// on est monté jusqu'à elle.
final class TVRoundButton: UIButton {
    weak var overlay: TVPlayerOverlay?
    static let size: CGFloat = 66

    init(symbol: String) {
        super.init(frame: .zero)
        // Le bouton de verre du système (Liquid Glass), rond.
        var configuration = UIButton.Configuration.glass()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 27, weight: .medium))
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        self.configuration = configuration
        showsMenuAsPrimaryAction = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: Self.size), heightAnchor.constraint(equalToConstant: Self.size)])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { overlay?.state == .buttons && !isHidden }

    /// Au focus, blanc plein et l'icône foncée, comme le système ; le reste du temps, le verre.
    override func updateConfiguration() {
        super.updateConfiguration()
        var configuration: UIButton.Configuration = isFocused ? .filled() : .glass()
        configuration.image = self.configuration?.image
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        configuration.baseBackgroundColor = .white
        configuration.baseForegroundColor = isFocused ? UIColor(white: 0.1, alpha: 1) : .white
        self.configuration = configuration
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        setNeedsUpdateConfiguration()
        coordinator.addCoordinatedAnimations {
            // 66 → 74 pt, comme le système.
            self.transform = self.isFocused ? CGAffineTransform(scaleX: 74 / 66, y: 74 / 66) : .identity
        }
    }
}

/// La pastille « Infos » : 64 pt de haut, le texte à 30 pt des bords ; claire quand son panneau est ouvert.
final class TVPill: UIView {
    init(selected: Bool) {
        super.init(frame: .zero)
        let glass = UIGlassEffect(style: .regular)
        glass.tintColor = selected ? UIColor(white: 1, alpha: 0.35) : UIColor(white: 0, alpha: 0.35)
        let background = UIVisualEffectView(effect: glass)
        background.layer.cornerRadius = 32
        background.clipsToBounds = true
        let label = UILabel()
        label.text = "Infos"
        label.font = .systemFont(ofSize: 29, weight: .medium)
        label.textColor = .white
        for view in [background, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 64),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 30),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -30),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

// MARK: Infos

/// Le panneau « Infos » du système : sa pastille, puis une carte de verre de 230 pt (l'affiche s'il y en
/// a une, le titre, le résumé, la durée) et « Depuis le début » à droite.
final class TVInfoPanel: UIView {
    var startOver: () -> Void = {}
    private let card = UIVisualEffectView(effect: {
        let glass = UIGlassEffect(style: .regular)
        glass.tintColor = UIColor(white: 0, alpha: 0.45)
        return glass
    }())
    private let poster = UIImageView()
    private let title = UILabel()
    private let overview = UILabel()
    private let details = UILabel()
    /// « HD » ou « 4K », encadré, après la durée.
    private let badge = UILabel()
    private let button = UIButton(configuration: .filled())
    private var posterTask: Task<Void, Never>?
    private var textWithPoster: NSLayoutConstraint!
    private var textWithoutPoster: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        let pill = TVPill(selected: true)
        card.layer.cornerRadius = 40
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        poster.layer.cornerRadius = 10
        poster.isHidden = true
        title.font = .systemFont(ofSize: 31, weight: .semibold)
        title.textColor = .white
        overview.font = .systemFont(ofSize: 23, weight: .regular)
        overview.textColor = UIColor(white: 1, alpha: 0.65)
        overview.numberOfLines = 2
        details.font = .systemFont(ofSize: 23, weight: .medium)
        details.textColor = .white
        badge.font = .systemFont(ofSize: 15, weight: .bold)
        badge.textColor = .black
        badge.backgroundColor = .white
        badge.textAlignment = .center
        badge.layer.cornerRadius = 4
        badge.clipsToBounds = true
        var configuration = UIButton.Configuration.filled()
        configuration.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 27, weight: .semibold))
        configuration.imagePadding = 14
        configuration.attributedTitle = AttributedString("Depuis le début", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 29, weight: .medium)]))
        configuration.baseBackgroundColor = .white
        configuration.baseForegroundColor = UIColor(white: 0.05, alpha: 1)
        configuration.cornerStyle = .capsule
        button.configuration = configuration
        button.addAction(UIAction { [weak self] _ in self?.startOver() }, for: .primaryActionTriggered)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let content = card.contentView
        for view in [pill, card, poster, title, overview, details, badge, button] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        addSubview(pill)
        addSubview(card)
        for view in [poster, title, overview, details, badge, button] { content.addSubview(view) }
        textWithPoster = title.leadingAnchor.constraint(equalTo: poster.trailingAnchor, constant: 30)
        textWithoutPoster = title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 23)
        NSLayoutConstraint.activate([
            // La pastille au bord de la carte, 44 pt au-dessus.
            pill.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            pill.topAnchor.constraint(equalTo: topAnchor),
            card.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: 31),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.heightAnchor.constraint(equalToConstant: 244),
            poster.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 23),
            poster.topAnchor.constraint(equalTo: content.topAnchor, constant: 23),
            poster.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -23),
            poster.widthAnchor.constraint(equalTo: poster.heightAnchor, multiplier: 2 / 3),
            textWithoutPoster,
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 23),
            title.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -60),
            overview.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            overview.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            overview.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -80),
            details.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            details.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -23),
            badge.leadingAnchor.constraint(equalTo: details.trailingAnchor, constant: 15),
            badge.centerYAnchor.constraint(equalTo: details.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 38),
            badge.heightAnchor.constraint(equalToConstant: 22),
            button.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -46),
            button.topAnchor.constraint(equalTo: content.topAnchor, constant: 40),
            button.heightAnchor.constraint(equalToConstant: 67.5),
            button.widthAnchor.constraint(equalToConstant: 368),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [button] }

    func show(_ item: Item, poster url: URL?) {
        title.text = item.type == "Episode" ? [item.episodeLabel, item.name].compactMap(\.self).joined(separator: " — ") : item.title
        overview.text = item.overview
        let minutes = Int(item.runtime / 60)
        details.text = minutes >= 60 ? "\(minutes / 60)h et \(minutes % 60) min" : minutes > 0 ? "\(minutes) min" : nil
        let width = item.streams.first { $0.type == "Video" }?.width ?? 0
        badge.text = width >= 3800 ? "4K" : width >= 1200 ? "HD" : nil
        badge.isHidden = badge.text == nil
        setPoster(nil)
        posterTask?.cancel()
        guard let url else { return }
        posterTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled else { return }
            self?.setPoster(UIImage(data: data))
        }
    }

    /// Avec une affiche, le texte se range à sa droite ; sans, au bord de la carte, comme le système.
    private func setPoster(_ image: UIImage?) {
        poster.image = image
        poster.isHidden = image == nil
        textWithoutPoster.isActive = image == nil
        textWithPoster.isActive = image != nil
    }
}

// MARK: Commandes

extension PlayerController {
    func togglePlay() {
        guard let player else { return }
        player.timeControlStatus == .paused ? player.play() : player.pause()
    }

    func play() { player?.play() }

    func skip(_ seconds: Double) {
        guard let player else { return }
        seek(to: player.currentTime().seconds + seconds)
    }

    func seek(to seconds: Double) {
        let duration = player?.currentItem?.duration.seconds ?? 0
        let target = max(0, duration.isFinite && duration > 0 ? min(seconds, duration - 1) : seconds)
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePictureInPicture() {
        guard let pictureInPicture else { return }
        pictureInPicture.isPictureInPictureActive ? pictureInPicture.stopPictureInPicture() : pictureInPicture.startPictureInPicture()
    }
}
#endif
