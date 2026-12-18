#if os(tvOS)
import Coulisse
import SwiftUI
import UIKit

/// Une rangée horizontale du panneau Infos. Seule la rangée active reçoit le focus.
final class TVInfoShelf: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    static func titles() -> TVInfoShelf { TVInfoShelf(size: TVSequenceThumbnail.size) }
    static func credits() -> TVInfoShelf { TVInfoShelf(size: TVCreditThumbnail.size) }

    let height: CGFloat
    var select: ((Int) -> Void)?
    private let title = UILabel()
    private let position = UILabel()
    private let layout = UICollectionViewFlowLayout()
    private lazy var row = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var configuration: ((Int, Bool) -> any UIContentConfiguration)?
    private var count = 0
    private var preferredIndex = 0
    private var initialIndex: Int?

    private init(size: CGSize) {
        height = size.height + 100
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 30, weight: .semibold)
        title.textColor = .white
        position.font = .monospacedDigitSystemFont(ofSize: 22, weight: .medium)
        position.textColor = .white.withAlphaComponent(0.8)
        position.setContentCompressionResistancePriority(.required, for: .horizontal)
        for label in [title, position] {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowRadius = 5
            label.layer.shadowOffset = CGSize(width: 0, height: 2)
            label.layer.shadowOpacity = 0.6
        }

        layout.scrollDirection = .horizontal
        layout.itemSize = size
        layout.minimumLineSpacing = 35
        // Réserver la place du zoom sans désaligner les bords de la fiche et des cartes.
        let margin: CGFloat = 24
        layout.sectionInset = UIEdgeInsets(top: 0, left: margin, bottom: 0, right: margin)
        row.contentInsetAdjustmentBehavior = .never
        row.showsHorizontalScrollIndicator = false
        row.clipsToBounds = false
        row.backgroundColor = .clear
        row.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "entry")
        row.dataSource = self
        row.delegate = self
        for view in [title, position, row] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        alpha = 0
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 26),
            position.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 18),
            position.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            position.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -margin),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: margin),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 66),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 2),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [row] }

    func show(_ sequence: PlaybackSequence, jellyfin: Jellyfin) {
        title.text = sequence.title
        count = sequence.items.count
        configuration = { index, focused in
            let item = sequence.items[index]
            return UIHostingConfiguration {
                TVSequenceThumbnail(item: item, url: jellyfin.landscape(item),
                                    current: index == sequence.currentIndex, focused: focused)
            }.margins(.all, 0)
        }
        row.reloadData()
    }

    func show(_ credits: PlaybackCredits) {
        title.text = credits.title
        count = credits.entries.count
        // Pour une grande distribution, six noms tiennent dans la largeur de la fiche.
        layout.itemSize.width = count >= 6 ? 272 : TVCreditThumbnail.size.width
        layout.minimumLineSpacing = count >= 6 ? 25 : 35
        configuration = { index, focused in
            UIHostingConfiguration {
                TVCreditThumbnail(entry: credits.entries[index], focused: focused)
            }.margins(.all, 0)
        }
        row.reloadData()
    }

    func clear() {
        count = 0
        configuration = nil
        row.reloadData()
    }

    /// Une nouvelle ouverture part du titre en cours. Remonter depuis la distribution
    /// conserve en revanche le dernier titre parcouru, même hors du premier écran.
    func start(at index: Int) {
        initialIndex = index
        setPosition(index)
        setNeedsLayout()
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        count > 0 ? IndexPath(item: preferredIndex, section: 0) : nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let index = initialIndex, row.bounds.width > 0 else { return }
        initialIndex = nil
        row.layoutIfNeeded()
        let center = layout.sectionInset.left + CGFloat(index) * (layout.itemSize.width + layout.minimumLineSpacing)
            + layout.itemSize.width / 2
        row.contentOffset.x = max(0, min(center - row.bounds.width / 2, row.contentSize.width - row.bounds.width))
    }

    private func setPosition(_ index: Int) {
        preferredIndex = index
        position.text = select == nil ? nil : "\(index + 1) sur \(count)"
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "entry", for: path)
        cell.configurationUpdateHandler = { [weak self] cell, state in
            guard let self, path.item < self.count else { return }
            cell.contentConfiguration = self.configuration?(path.item, state.isFocused)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        if let index = context.nextFocusedIndexPath?.item {
            setPosition(index)
        } else {
            // Conserver l'index pour le retour, sans compter les titres pendant la lecture des crédits.
            position.text = nil
        }
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt path: IndexPath) -> Bool { select != nil }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) {
        collectionView.deselectItem(at: path, animated: false)
        guard path.item < count else { return }
        select?(path.item)
    }
}

/// Les photos et logos restent ceux de la fiche. En leur absence le symbole
/// indique le métier, sans créer un faux portrait.
private struct TVCreditThumbnail: View {
    static let size = CGSize(width: 324, height: 118)
    let entry: PlaybackCredits.Entry
    let focused: Bool

    private var symbol: String {
        switch entry.kind {
        case .cast: "theatermasks.fill"
        case .director: "video.fill"
        case .writer: "pencil.line"
        case .studio: "building.2.fill"
        case .network: "tv"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let side: CGFloat = entry.image == nil ? 42 : 76
        HStack(spacing: 17) {
            LogoImage(url: entry.image, maxPixels: 300, contentMode: entry.isCompany ? .fit : .fill) {
                Image(systemName: symbol).resizable().scaledToFit()
                    .frame(width: 40, height: 32)
                    .foregroundStyle(.white.opacity(0.82))
            }
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: entry.isCompany || entry.image == nil ? 0 : side / 2))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.system(size: 24, weight: .semibold))
                if let role = entry.role {
                    Text(role).font(.system(size: 21, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                }
            }
            .lineLimit(2)
            .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .glassEffect(.regular, in: shape)
        .overlay { shape.strokeBorder(.white.opacity(focused ? 1 : 0), lineWidth: 3) }
        .focusLift(focused: focused)
        .accessibilityElement(children: .combine)
    }
}

private struct TVSequenceThumbnail: View {
    static let size = CGSize(width: 324, height: 246)
    let item: Item
    let url: URL?
    let current: Bool
    let focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Artwork(url: url, size: Self.size.width)
                .frame(width: Self.size.width, height: 172)
                .overlay(alignment: .topLeading) {
                    if current {
                        Label("En cours", systemImage: "waveform")
                            .font(.system(size: 18, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.black.opacity(0.72), in: Capsule())
                            .padding(12)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 23, weight: .semibold))
                let info = [item.episodeLabel ?? item.productionYear.map(String.init), item.playbackDuration]
                Text(info.compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
            }
            .padding(.horizontal, 18)
            .lineLimit(1)
            .frame(maxHeight: .infinity)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .foregroundStyle(.white)
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
        .overlay { shape.strokeBorder(.white.opacity(focused ? 1 : 0.14), lineWidth: focused ? 3 : 1) }
        .focusLift(focused: focused)
        .accessibilityElement(children: .combine)
    }
}
#endif
