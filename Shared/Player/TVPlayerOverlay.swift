#if os(tvOS)
import AVKit
import SwiftUI
import UIKit

/// Les commandes du lecteur sur Apple TV, copie du lecteur du système (tvOS 27, mesuré dans le
/// simulateur avec `-debugNativePlayer`). En plus : l'aperçu trickplay de Jellyfin au défilement.
///
/// La télécommande, comme le système :
/// - en lecture, gauche/droite : ±10 s, ±30 s sur un double appui ;
/// - en lecture, clic : pause, la barre complète (titre, pastilles, « Infos ») ;
/// - en pause, clic : lecture, tout s'efface ;
/// - en pause, gauche/droite ou glisser : on défile (vignette, aiguille) ; clic pour y aller et
///   reprendre, Menu pour revenir ;
/// - haut : les pastilles ; bas : les actions, les épisodes ou les films, puis la distribution.
final class TVPlayerOverlay: UIView, UIGestureRecognizerDelegate {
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
    private var waiting = true
    private var seekInFlight: (id: UUID, target: Double)?
    private var buffering: Bool { waiting || seekInFlight != nil }
    private var remoteSkip = TVRemoteSkip()
    private let haptics = TVSkipHaptics()
    private var jumpSymbol: String?
    private var clearJump: Task<Void, Never>?
    private var hiding: Task<Void, Never>?
    private var clock: Task<Void, Never>?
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
    private static let controlRow: CGFloat = 247

    private let gradient = CAGradientLayer()
    private let shelfShade = UIView()
    private let shelfGradient = CAGradientLayer()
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
    private let finishLabel = UILabel()
    private let infoHint = TVPill(selected: false)
    private let buttons = UIStackView()
    private let subtitlesButton = TVRoundButton(symbol: "captions.bubble")
    private let audioButton = TVRoundButton(symbol: "waveform")
    private let skipButton = SkipButton()
    private var showSkipInInfo = true
    private var skipBottom: NSLayoutConstraint!
    private var buttonsBeforeSkip: NSLayoutConstraint!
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
    private var timeline: [UIView] { [bar, elapsedLabel, rightHint, remainingLabel, finishLabel] }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Le système assombrit à peine le bas de l'image.
        gradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.45).cgColor]
        gradient.locations = [0.6, 1]
        gradient.opacity = 0
        layer.addSublayer(gradient)
        // Du contraste sous les titres, même sur une image claire. Le haut de la vidéo reste intact.
        shelfGradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.55).cgColor,
                                UIColor.black.withAlphaComponent(0.78).cgColor]
        shelfGradient.locations = [0.38, 0.68, 1]
        shelfShade.layer.addSublayer(shelfGradient)
        shelfShade.isUserInteractionEnabled = false
        shelfShade.alpha = 0
        addSubview(shelfShade)

        titleLabel.font = .systemFont(ofSize: 57, weight: .bold)
        titleLabel.textColor = .white
        subtitleLabel.font = .systemFont(ofSize: 25, weight: .semibold)
        subtitleLabel.textColor = UIColor(white: 1, alpha: 0.7)
        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
            label.textColor = .white
        }
        finishLabel.font = .monospacedDigitSystemFont(ofSize: 22, weight: .medium)
        finishLabel.textColor = UIColor(white: 1, alpha: 0.85)
        rightHint.tintColor = .white
        rightHint.contentMode = .center
        inlineSpinner.color = .white
        inlineSpinner.hidesWhenStopped = true
        inlineSpinner.translatesAutoresizingMaskIntoConstraints = false
        // La roue moyenne de tvOS fait 40 pt. L'aligner sur les symboles de 28 pt.
        inlineSpinner.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        rightHint.addSubview(inlineSpinner)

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

        previewView.contentMode = .scaleAspectFill
        previewView.clipsToBounds = true
        previewView.layer.cornerRadius = 12
        previewView.layer.cornerCurve = .continuous
        previewView.alpha = 0

        info.isHidden = true
        info.alpha = 0
        info.startOver = { [weak self] in
            self?.seek(to: 0)
            self?.controller?.play()
            self?.closeInfo()
        }
        info.select = { [weak self] in self?.controller?.selectTitle($0) }

        for view in top + timeline + [needle, previewView, info, skipButton] {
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
        skipBottom = skipButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -skipInset(for: .hidden))
        // Les menus rejoignent le bord droit dès que le bouton de saut disparaît.
        let buttonsAtEdge = buttons.trailingAnchor.constraint(equalTo: bar.trailingAnchor)
        buttonsAtEdge.priority = UILayoutPriority(999)
        buttonsBeforeSkip = buttons.trailingAnchor.constraint(equalTo: skipButton.leadingAnchor, constant: -buttons.spacing)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 84),
            titleLabel.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -243.5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -40),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: 2),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -40),
            buttonsAtEdge,
            buttons.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -Self.controlRow),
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
            finishLabel.trailingAnchor.constraint(equalTo: remainingLabel.trailingAnchor),
            finishLabel.topAnchor.constraint(equalTo: remainingLabel.bottomAnchor, constant: 5),
            infoHint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: e),
            infoHint.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -94),
            skipButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            skipBottom,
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
        shelfShade.frame = bounds
        shelfGradient.frame = shelfShade.bounds
        layoutBar()
    }

    private func applyBarHeight(_ height: CGFloat) {
        trackHeight.constant = height
        fillHeight.constant = height
        track.layer.cornerRadius = height / 2
        fill.layer.cornerRadius = height / 2
    }

    // MARK: Contenu

    func show(_ item: Item, at seconds: Double, poster: URL?) {
        if state == .scrubbing { go(.bar) }
        streams(audio: [], audioIndex: nil, subtitles: [], subtitleIndex: -1, defaultSubtitle: nil)
        scrubTarget = nil
        preview = nil
        let episode = item.type == "Episode"
        titleLabel.text = episode ? item.seriesName ?? item.title : item.title
        subtitleLabel.text = episode ? [item.episodeLabel, item.name].compactMap(\.self).joined(separator: " — ") : nil
        remoteSkip = TVRemoteSkip()
        clearJump?.cancel()
        clearJump = nil
        jumpSymbol = nil
        seekInFlight = nil
        elapsed = seconds
        duration = item.runtime
        waiting = true
        isPlaying = false
        activityChanged()
        info.show(item, poster: poster)
    }

    func showSequence(_ sequence: PlaybackSequence, jellyfin: Jellyfin) {
        info.showSequence(sequence, jellyfin: jellyfin)
    }

    func showCredits(_ credits: PlaybackCredits) {
        info.showCredits(credits)
    }

    func updateVideoWidth(_ width: Int) {
        info.updateVideoWidth(width)
    }

    func closeInfo() {
        if state == .info || reveal > 0 { go(.hidden) }
    }

    func update(elapsed: Double, duration: Double) {
        self.elapsed = elapsed
        self.duration = duration
        layoutBar()
    }

    func updateStatus(_ status: AVPlayer.TimeControlStatus) {
        isPlaying = status != .paused
        waiting = status == .waitingToPlayAtSpecifiedRate
        activityChanged()
    }

    // Un saut peut suspendre l'image sans faire passer AVPlayer en attente.
    // Seule la fin du dernier saut doit retirer son indicateur.
    func seek(to seconds: Double) {
        guard let player = controller?.player, let item = player.currentItem, seconds.isFinite else { return }
        let length = item.duration.seconds
        let target = max(0, length.isFinite && length > 0 ? min(seconds, length - 1) : seconds)
        let id = UUID()
        seekInFlight = (id, target)
        activityChanged()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekInFlight?.id == id, let player = self.controller?.player else { return }
                self.seekInFlight = nil
                let position = player.currentTime().seconds
                if position.isFinite { self.elapsed = position }
                self.updateStatus(player.timeControlStatus)
            }
        }
    }

    func setSkipAction(_ title: String?, inInfo: Bool = true, run: @escaping () -> Void = {}) {
        guard title != nil || skipButton.isEnabled else { return }
        showSkipInInfo = inInfo
        skipButton.setAction(title, run: run)
        buttonsBeforeSkip.isActive = skipButton.isEnabled
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.skipButton.alpha = self.skipAlpha(infoProgress: self.state == .info ? 1 : self.reveal)
            self.layoutIfNeeded()
        }
        if state == .buttons && firstControl == nil { go(.bar) }
        if state != .info { controller?.setNeedsFocusUpdate() }
    }

    // « Épisode suivant » est déjà dans la carte pendant le générique.
    private func skipAlpha(infoProgress: CGFloat) -> CGFloat {
        guard skipButton.isEnabled else { return 0 }
        return showSkipInInfo ? max(0, 1 - info.expansion) : 1 - infoProgress
    }

    func streams(audio: [MediaStream], audioIndex: Int?, subtitles: [MediaStream], subtitleIndex: Int, defaultSubtitle: Int?) {
        audioTracks = audio
        self.audioIndex = audioIndex
        subtitleTracks = subtitles
        self.defaultSubtitle = subtitles.first { $0.index == defaultSubtitle }?.index
        lastSubtitle = nil
        self.subtitleIndex = subtitleIndex
        if state == .buttons && firstControl == nil { go(.bar) }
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
        subtitlesButton.accessibilityLabel = "Sous-titres"
        subtitlesButton.accessibilityValue = on ? (current ?? "Activés") : "Désactivés"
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
        audioButton.accessibilityLabel = "Piste audio"
        audioButton.accessibilityValue = audioTracks.first { $0.index == audioIndex }.map { name($0).0 } ?? "Automatique"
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
    }

    private func activityChanged() {
        if state == .hidden && reveal == 0 { animateControls() }
        if state == .mini { scheduleHide() }
        refreshHints()
        layoutBar()
    }

    /// La roue occupe la place de l'icône pause tant que la lecture attend.
    private func refreshHints() {
        let visible = presentation != .info && presentation != .hidden
        buffering && visible ? inlineSpinner.startAnimating() : inlineSpinner.stopAnimating()
        let symbol = buffering ? nil : jumpSymbol ?? (isPlaying ? nil : "pause.circle")
        rightHint.image = symbol.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular))
        }
        if jumpSymbol != nil && !buffering && clearJump == nil {
            clearJump = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
                self?.jumpSymbol = nil
                self?.clearJump = nil
                self?.refreshHints()
            }
        }
        updateClock(active: visible && (!isPlaying || buffering))
    }

    // Pendant une pause ou une attente, le temps vidéo ne fait plus avancer l'horloge.
    private func updateClock(active: Bool) {
        guard active else {
            clock?.cancel()
            clock = nil
            return
        }
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                self.updateFinishTime()
            }
        }
    }

    private var shownPosition: Double { scrubTarget ?? seekInFlight?.target ?? elapsed }

    private func updateFinishTime() {
        let player = controller?.player
        let speed = Double(isPlaying && !buffering ? player?.rate ?? 1 : player?.defaultRate ?? 1)
        let end = PlaybackPosition.endTime(at: shownPosition, duration: duration, rate: speed)
        finishLabel.text = end.map { "Se termine à " + $0.formatted(date: .omitted, time: .shortened) }
    }

    private func layoutBar() {
        let width = bar.bounds.width
        guard width > 0 else { return }
        func x(_ seconds: Double) -> CGFloat { width * PlaybackProgress.fraction(at: seconds, duration: duration) }
        let current = x(seekInFlight?.target ?? elapsed)
        fillWidth.constant = current
        markerX.constant = current
        let shown = shownPosition
        needleX.constant = x(shown)
        elapsedLabel.text = Self.time(shown)
        remainingLabel.text = "-" + Self.time(max(0, duration - shown))
        if state != .hidden || buffering { updateFinishTime() }
    }

    private func layoutPreview() {
        previewView.image = preview
        if let preview, preview.size.width > 0 { previewHeight.constant = 400 * preview.size.height / preview.size.width }
        if state == .scrubbing, preview != nil { skipBottom.constant = -skipInset(for: .scrubbing) }
        previewView.alpha = state == .scrubbing && preview != nil ? 1 : 0
        layoutBar()
    }

    /// « 23:11 » ou « 1:02:45 ».
    static func time(_ seconds: Double) -> String {
        PlaybackProgress.time(seconds, paddedMinutes: true)
    }

    // MARK: États

    private var firstControl: UIView? {
        buttons.arrangedSubviews.first { !$0.isHidden } ?? (skipButton.isEnabled ? skipButton : nil)
    }

    /// La commande de saut est prioritaire lorsque la barre est masquée.
    var preferredFocus: UIFocusEnvironment {
        switch state {
        case .hidden where skipButton.isEnabled: skipButton
        case .buttons: firstControl ?? self
        case .info: info
        default: self
        }
    }

    /// Sans vue focalisée, tvOS n'envoie plus les appuis au lecteur.
    override var canBecomeFocused: Bool { preferredFocus === self }

    /// Les appuis arrivent ici, directement ou depuis une pastille focalisée.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Menu passe par `menuPressed` (un geste) : le système l'intercepte avant les appuis.
        guard let press = presses.first, press.type != .menu else { return }
        if !handle(press.type, at: press.timestamp) { super.pressesBegan(presses, with: event) }
    }

    /// Le geste du bouton Menu, posé sur la vue du lecteur : sans lui, tvOS referme le lecteur d'office.
    @objc func menuPressed() { _ = handle(.menu) }

    private func go(_ requested: State) {
        let next: State = requested == .buttons && firstControl == nil ? .bar : requested
        state = next
        reveal = 0
        hiding?.cancel()
        if next != .scrubbing { scrubTarget = nil; preview = nil }
        if next == .info {
            info.isHidden = false
            controller?.loadCredits()
        }
        info.setLevel(0)
        if next == .scrubbing {
            elapsedUnderMarker.isActive = false
            elapsedUnderNeedle.isActive = true
        } else {
            elapsedUnderNeedle.isActive = false
            elapsedUnderMarker.isActive = true
        }
        layoutPreview()
        animateControls()
        refreshHints()
        scheduleHide()
        controller?.setNeedsFocusUpdate()
        controller?.updateFocusIfNeeded()
    }

    /// La fiche et les rangées déjà visibles remontent ensemble.
    private func moveInfo(by delta: Int) {
        let level = info.level + delta
        guard level >= 0 else { return go(.hidden) }
        guard level <= info.lastLevel else { return }
        if delta != 0 { info.setLevel(level) }
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.expandInfo(CGFloat(level))
            self.layoutIfNeeded()
        } completion: { _ in
            self.info.finishExpansion()
        }
        controller?.setNeedsFocusUpdate()
        controller?.updateFocusIfNeeded()
    }

    private func expandInfo(_ progress: CGFloat) {
        info.setExpansion(progress)
        shelfShade.alpha = min(1, progress)
        skipButton.alpha = skipAlpha(infoProgress: 1)
        skipBottom.constant = -(skipInset(for: .info) + info.extraHeight)
    }

    // Au chargement, même si les commandes sont masquées, montrer la barre
    // seule sans modifier le focus ni le délai de fermeture des commandes.
    private var presentation: State { state == .hidden && buffering ? .mini : state }

    private func skipInset(for state: State) -> CGFloat {
        switch state {
        case .hidden: 64
        case .mini, .bar, .buttons: Self.controlRow - SkipButton.height / 2
        case .info: TVInfoPanel.cardHeight + 48 + 23
        case .scrubbing: 224 + previewHeight.constant
        }
    }

    private func animateControls() {
        let next = presentation
        gradient.opacity = next == .hidden ? 0 : 1
        let showsTop = [.bar, .buttons].contains(next)
        let showsTimeline = [.mini, .bar, .scrubbing, .buttons].contains(next)
        // Les infos montent du bas en poussant la barre vers le haut, comme une page qu'on fait défiler.
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.info.setExpansion(0)
            self.shelfShade.alpha = 0
            self.skipBottom.constant = -self.skipInset(for: next)
            self.skipButton.alpha = self.skipAlpha(infoProgress: next == .info ? 1 : 0)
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
            self.info.finishExpansion()
            if self.state != .info { self.info.isHidden = true }
        }
    }

    /// Comme le système : la barre seule s'en va après 2,5 s, la barre complète après 5 s de lecture
    /// (15 s en pause).
    private func scheduleHide() {
        hiding?.cancel()
        let delay: Double
        switch state {
        case .mini:
            guard !buffering else { return }
            delay = 2.5
        case .bar: delay = isPlaying ? 5 : 15
        default: return
        }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.state == .mini || self.state == .bar else { return }
            self.go(.hidden)
        }
    }

    private func scrubTo(_ target: Double) {
        scrubTarget = target
        controller?.preview(at: target)
        layoutBar()
        refreshHints()
    }

    // MARK: Télécommande

    /// Un appui arrivé jusqu'au lecteur. Faux : on le laisse au système.
    func handle(_ press: UIPress.PressType, at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if press != .leftArrow && press != .rightArrow { remoteSkip = TVRemoteSkip() }
        switch (press, state) {
        case (.menu, .hidden): controller?.dismiss(animated: true)
        case (.menu, .scrubbing), (.menu, .buttons): go(.bar)
        case (.menu, .info) where info.level > 0: moveInfo(by: -1)
        case (.menu, _): go(.hidden)
        case (.select, .scrubbing), (.playPause, .scrubbing):
            if let scrubTarget { seek(to: scrubTarget) }
            controller?.play()
            isPlaying = true
            go(.bar)
        case (.select, .hidden), (.select, .mini), (.select, .bar),
             (.playPause, .hidden), (.playPause, .mini), (.playPause, .bar):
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
            let forward = press == .rightArrow
            let current = controller?.player?.currentTime().seconds ?? elapsed
            let position = scrubTarget ?? seekInFlight?.target ?? (current.isFinite ? current : elapsed)
            let jump = remoteSkip.press(forward: forward, at: timestamp, from: position, duration: duration)
            clearJump?.cancel()
            clearJump = nil
            jumpSymbol = jump.isDouble ? (forward ? "goforward.30" : "gobackward.30") : nil
            if jump.isDouble { haptics.play() }
            if isPlaying {
                if state == .hidden { go(.mini) }
                if state == .bar { scheduleHide() }
                seek(to: jump.target)
            } else {
                if state != .scrubbing { go(.scrubbing) }
                scrubTo(jump.target)
            }
        case (.upArrow, .hidden), (.upArrow, .mini), (.upArrow, .bar): go(.buttons)
        case (.downArrow, .buttons): go(.bar)
        case (.downArrow, .hidden), (.downArrow, .mini), (.downArrow, .bar): go(.info)
        case (.downArrow, .info), (.upArrow, .info):
            moveInfo(by: press == .downArrow ? 1 : -1)
        default: return false
        }
        return true
    }

    // Dans Infos, laisser les gestes horizontaux aux rangées de tvOS.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard state == .info, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let velocity = pan.velocity(in: self)
        return abs(velocity.y) > abs(velocity.x)
    }

    /// Le glisser sur la surface tactile.
    @objc func panned(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: self)
        switch pan.state {
        case .began:
            remoteSkip = TVRemoteSkip()
            panStart = scrubTarget ?? elapsed
        case .changed:
            if state == .info, abs(move.y) > abs(move.x) {
                let delta = min(max(move.y / Self.slide, -1), 1)
                expandInfo(min(max(CGFloat(info.level) + delta, 0), CGFloat(info.lastLevel)))
                return
            }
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
            if state == .info, info.expansion != CGFloat(info.level) {
                let delta = info.expansion - CGFloat(info.level)
                moveInfo(by: pan.state == .ended && abs(delta) > 0.33 ? (delta > 0 ? 1 : -1) : 0)
                return
            }
            if reveal > 0 {
                // Tiré au-delà du tiers : le panneau finit de monter ; sinon il redescend.
                go(reveal > 0.33 && pan.state == .ended ? .info : (state == .hidden ? .hidden : .bar))
                return
            }
            guard pan.state == .ended, state != .scrubbing, abs(move.y) > abs(move.x), abs(move.y) > 150 else { return }
            switch (move.y > 0, state) {
            case (true, .buttons): go(.bar)
            case (false, .bar), (false, .hidden), (false, .mini): go(.buttons)
            case (_, .info): moveInfo(by: move.y > 0 ? 1 : -1)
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
        let start = skipInset(for: presentation)
        skipButton.alpha = skipAlpha(infoProgress: progress)
        skipBottom.constant = -(start + (skipInset(for: .info) - start) * progress)
        for view in top + timeline {
            view.alpha = 1 - progress
            view.transform = CGAffineTransform(translationX: 0, y: -progress * Self.slide)
        }
    }

    #if DEBUG
    /// `-debugOverlay bar|buttons|info|titles|scrub|loading` : un état des commandes, pour les captures.
    func debugShow(_ name: String) {
        switch name {
        case "buttons": go(.buttons)
        case "info": go(.info)
        case "titles": go(.info); moveInfo(by: 1)
        case "loading": updateStatus(.waitingToPlayAtSpecifiedRate)
        case "scrub":
            controller?.player?.pause()
            isPlaying = false
            go(.scrubbing)
            scrubTo(min(elapsed + 600, duration))
        default: go(.bar)
        }
    }
    #endif
}

// MARK: Pastilles

extension UIButton.Configuration {
    /// tvOS adapte le verre, le contraste et le zoom au focus. Un fond imposé ou
    /// un changement de style au focus ferait perdre cet effet aux commandes.
    static func player(symbol: String? = nil, weight: UIImage.SymbolWeight = .medium) -> Self {
        var configuration = Self.glass()
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        if let symbol {
            let style = UIImage.SymbolConfiguration(pointSize: 27, weight: weight)
            configuration.image = UIImage(systemName: symbol, withConfiguration: style)
        }
        return configuration
    }
}

/// Une pastille de 66 pt qui ne prend le focus que quand on est monté jusqu'à elle.
final class TVRoundButton: UIButton {
    weak var overlay: TVPlayerOverlay?
    static let size: CGFloat = 66

    init(symbol: String) {
        super.init(frame: .zero)
        configuration = .player(symbol: symbol)
        showsMenuAsPrimaryAction = true
        translatesAutoresizingMaskIntoConstraints = false
        // La pile ramène la largeur à zéro lorsqu'une piste est absente.
        let width = widthAnchor.constraint(equalToConstant: Self.size)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([width, heightAnchor.constraint(equalToConstant: Self.size)])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { overlay?.state == .buttons && !isHidden }
}

/// La pastille « Infos » : 64 pt de haut, le texte à 30 pt des bords ; claire quand son panneau est ouvert.
final class TVPill: UIView {
    init(selected: Bool) {
        super.init(frame: .zero)
        let glass = UIGlassEffect(style: .regular)
        if selected { glass.tintColor = UIColor(white: 1, alpha: 0.35) }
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

extension Item {
    var playbackDuration: String? {
        guard runtime > 0 else { return nil }
        let minutes = Int(runtime / 60)
        if minutes == 0 { return "\(Int(runtime)) s" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// La fiche conserve le même format pendant qu'on parcourt les titres et les crédits.
final class TVInfoPanel: UIView {
    static let cardHeight: CGFloat = 228
    private(set) var level = 0
    private(set) var expansion: CGFloat = 0
    var lastLevel: Int { rows.count }
    var extraHeight: CGFloat { -cardBottom.constant }
    private var rows: [TVInfoShelf] = []
    private let sections = UIStackView()
    private let more = UIImageView(image: UIImage(systemName: "chevron.down",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)))
    private let pill = TVPill(selected: true)
    private var prefersRestart = false
    private var sequence: PlaybackSequence?
    private var creditsTitle: String?
    var startOver: () -> Void = {}
    var select: (Item) -> Void = { _ in }
    private let card = UIVisualEffectView(effect: {
        let glass = UIGlassEffect(style: .regular)
        glass.tintColor = UIColor(white: 0, alpha: 0.38)
        return glass
    }())
    private let poster = UIImageView()
    private let title = UILabel()
    private let overview = UILabel()
    private let details = UILabel()
    /// « HD » ou « 4K », encadré, après la durée.
    private let badge = UILabel()
    private let shelf = TVInfoShelf.titles()
    private let credits = TVInfoShelf.credits()
    private let actions = UIStackView()
    private let restart = UIButton(configuration: .player(symbol: "arrow.counterclockwise"))
    private let nextButton = UIButton(configuration: .player(symbol: "forward.end.fill"))
    private let shelfHint = UILabel()
    private var cardBottom: NSLayoutConstraint!
    private var posterWidth: NSLayoutConstraint!
    private var actionCenter: NSLayoutConstraint!
    private var posterTask: Task<Void, Never>?
    private var textWithPoster: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.layer.cornerRadius = 40
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        poster.layer.cornerRadius = 17
        poster.layer.cornerCurve = .continuous
        poster.layer.borderColor = UIColor.white.withAlphaComponent(0.13).cgColor
        poster.layer.borderWidth = 1
        poster.isHidden = true
        title.font = .systemFont(ofSize: 36, weight: .bold)
        title.textColor = .white
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.82
        overview.font = .systemFont(ofSize: 22, weight: .regular)
        overview.lineBreakStrategy = .pushOut
        overview.textColor = UIColor(white: 1, alpha: 0.85)
        overview.numberOfLines = 3
        details.font = .systemFont(ofSize: 22, weight: .medium)
        details.textColor = .white.withAlphaComponent(0.88)
        badge.font = .systemFont(ofSize: 15, weight: .bold)
        badge.textColor = .black
        badge.backgroundColor = .white
        badge.textAlignment = .center
        badge.layer.cornerRadius = 4
        badge.clipsToBounds = true
        actions.axis = .horizontal
        actions.spacing = 24
        for button in [nextButton, restart] {
            button.configuration?.imagePadding = 13
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
                var attributes = $0
                attributes.font = .systemFont(ofSize: 26, weight: .semibold)
                return attributes
            }
            let size = button.widthAnchor.constraint(equalToConstant: 302)
            size.priority = UILayoutPriority(999)
            size.isActive = true
            actions.addArrangedSubview(button)
        }
        restart.configuration?.title = "Depuis le début"
        restart.addAction(UIAction { [weak self] _ in self?.startOver() }, for: .primaryActionTriggered)
        nextButton.addAction(UIAction { [weak self] _ in
            guard let self, let item = self.sequence?.next else { return }
            self.select(item)
        }, for: .primaryActionTriggered)
        shelf.select = { [weak self] index in
            guard let self, let sequence, sequence.items.indices.contains(index) else { return }
            select(sequence.items[index])
        }

        let content = card.contentView
        let text = UILayoutGuide()
        content.addLayoutGuide(text)
        sections.axis = .vertical
        more.tintColor = .white.withAlphaComponent(0.85)
        more.isAccessibilityElement = false
        more.alpha = 0
        for view in [pill, card, poster, title, overview, details, badge, actions, shelfHint, sections, more] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        addSubview(pill)
        addSubview(sections)
        addSubview(more)
        addSubview(card)
        for view in [poster, title, overview, details, badge, actions, shelfHint] { content.addSubview(view) }
        textWithPoster = title.leadingAnchor.constraint(equalTo: poster.trailingAnchor, constant: 28)
        let textWithoutPoster = title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30)
        textWithoutPoster.priority = UILayoutPriority(999)
        cardBottom = card.bottomAnchor.constraint(equalTo: bottomAnchor)
        posterWidth = poster.widthAnchor.constraint(equalToConstant: 120)
        actionCenter = actions.centerYAnchor.constraint(equalTo: poster.centerYAnchor)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            pill.topAnchor.constraint(equalTo: topAnchor),
            card.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: 31),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardBottom,
            card.heightAnchor.constraint(equalToConstant: Self.cardHeight),
            sections.topAnchor.constraint(equalTo: card.bottomAnchor),
            sections.leadingAnchor.constraint(equalTo: leadingAnchor),
            sections.trailingAnchor.constraint(equalTo: trailingAnchor),
            more.centerXAnchor.constraint(equalTo: centerXAnchor),
            more.centerYAnchor.constraint(equalTo: bottomAnchor, constant: 5),
            poster.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            poster.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            poster.heightAnchor.constraint(equalToConstant: Self.cardHeight - 48),
            posterWidth,
            textWithoutPoster,
            text.topAnchor.constraint(equalTo: title.topAnchor),
            text.bottomAnchor.constraint(equalTo: overview.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            text.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            title.trailingAnchor.constraint(equalTo: actions.leadingAnchor, constant: -42),
            overview.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            overview.topAnchor.constraint(equalTo: details.bottomAnchor, constant: 12),
            overview.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            details.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            details.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            badge.leadingAnchor.constraint(equalTo: details.trailingAnchor, constant: 15),
            badge.centerYAnchor.constraint(equalTo: details.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 38),
            badge.heightAnchor.constraint(equalToConstant: 22),
            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -42),
            actionCenter,
            actions.heightAnchor.constraint(equalToConstant: 70),
            shelfHint.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 19),
            shelfHint.centerXAnchor.constraint(equalTo: actions.centerXAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        if level > 0 { return [rows[level - 1]] }
        return [nextButton.isHidden || prefersRestart ? restart : nextButton]
    }

    func setLevel(_ value: Int) {
        if level == 0 { prefersRestart = value > 0 && restart.isFocused }
        level = value
        actions.isUserInteractionEnabled = value == 0
        shelfHint.accessibilityElementsHidden = value > 0
        for (index, row) in rows.enumerated() {
            if index < value { prepare(row, at: index) }
            row.isUserInteractionEnabled = value == index + 1
            row.accessibilityElementsHidden = index >= value
        }
    }

    /// Les vignettes n'entrent dans l'arbre d'accessibilité et ne demandent
    /// leurs images qu'au moment où leur rangée commence à apparaître.
    private func prepare(_ row: TVInfoShelf, at index: Int) {
        guard row.superview == nil else { return }
        sections.insertArrangedSubview(row, at: index)
        row.start(at: row === shelf ? sequence?.currentIndex ?? 0 : 0)
        layoutIfNeeded()
    }

    func setExpansion(_ progress: CGFloat) {
        expansion = progress
        // Chaque cran révèle la rangée suivante sans masquer la précédente.
        var space: CGFloat = 0
        for (index, row) in rows.enumerated() {
            let visible = min(1, max(0, progress - CGFloat(index)))
            if visible > 0 { prepare(row, at: index) }
            row.alpha = visible
            space += row.height * visible
        }
        cardBottom.constant = -space
        more.alpha = rows.count > 1 ? max(0, 1 - abs(progress - 1)) : 0
        let collapsed = max(0, 1 - progress)
        actionCenter.constant = rows.isEmpty ? 0 : -23 * collapsed
        shelfHint.alpha = collapsed
        pill.alpha = collapsed
    }

    func finishExpansion() {
        for (index, row) in rows.enumerated() where index >= level && CGFloat(index) >= expansion {
            row.removeFromSuperview()
        }
    }

    func showSequence(_ sequence: PlaybackSequence, jellyfin: Jellyfin) {
        self.sequence = sequence
        // Ne pas voler le focus si la collection arrive après l'ouverture des infos.
        if restart.isFocused { prefersRestart = true }
        nextButton.isHidden = sequence.next == nil
        nextButton.accessibilityHint = sequence.next?.title
        shelf.show(sequence, jellyfin: jellyfin)
        updateSections()
    }

    func showCredits(_ data: PlaybackCredits) {
        guard !data.entries.isEmpty else { return }
        creditsTitle = data.title
        credits.show(data)
        updateSections()
    }

    private func updateSections() {
        // La collection peut arriver après la distribution, y compris si elle est déjà ouverte.
        let current = level == 0 ? nil : rows[level - 1]
        rows = []
        var label = creditsTitle
        if let sequence {
            rows.append(shelf)
            label = sequence.items[sequence.currentIndex].type == "Episode" ? "Épisodes" : "Collection"
        }
        if creditsTitle != nil { rows.append(credits) }
        setHint(label)
        if let current, let index = rows.firstIndex(of: current), level != index + 1 {
            setLevel(index + 1)
            setExpansion(CGFloat(level))
        } else {
            setExpansion(expansion)
        }
    }

    private func setHint(_ label: String?) {
        guard let label else { shelfHint.attributedText = nil; return }
        shelfHint.font = .systemFont(ofSize: 22, weight: .medium)
        shelfHint.textColor = UIColor(white: 1, alpha: 0.8)
        let hint = NSMutableAttributedString(string: label + "  ")
        let chevron = NSTextAttachment()
        let symbol = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        chevron.image = UIImage(systemName: "chevron.down", withConfiguration: symbol)?
            .withTintColor(shelfHint.textColor, renderingMode: .alwaysOriginal)
        hint.append(NSAttributedString(attachment: chevron))
        shelfHint.attributedText = hint
    }

    func show(_ item: Item, poster url: URL?) {
        setLevel(0)
        setExpansion(0)
        finishExpansion()
        rows = []
        sequence = nil
        creditsTitle = nil
        shelf.clear()
        credits.clear()
        nextButton.isHidden = true
        nextButton.accessibilityHint = nil
        nextButton.configuration?.title = item.type == "Episode" ? "Épisode suivant" : "Film suivant"
        updateSections()
        posterWidth.constant = item.type == "Episode" && item.has("Primary") ? 320 : 120
        title.text = item.title
        overview.text = item.overview
        details.text = [item.episodeLabel, item.productionYear.map(String.init), item.playbackDuration, item.officialRating]
            .compactMap { $0 }.joined(separator: "   ·   ")
        updateVideoWidth(item.video?.width ?? 0)
        setPoster(nil)
        posterTask?.cancel()
        guard let url else { return }
        posterTask = Task { [weak self] in
            guard let image = await ImageLoader.image(url, pixels: 480), !Task.isCancelled else { return }
            self?.setPoster(image)
        }
    }

    func updateVideoWidth(_ width: Int) {
        badge.text = width >= 3800 ? "4K" : width >= 1200 ? "HD" : nil
        badge.isHidden = badge.text == nil
    }

    /// Avec une affiche, le texte se range à sa droite ; sans, au bord de la carte, comme le système.
    private func setPoster(_ image: UIImage?) {
        poster.image = image
        poster.isHidden = image == nil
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

    func togglePictureInPicture() {
        guard let pictureInPicture else { return }
        pictureInPicture.isPictureInPictureActive ? pictureInPicture.stopPictureInPicture() : pictureInPicture.startPictureInPicture()
    }
}
#endif
