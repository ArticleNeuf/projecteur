import AVFoundation
import UIKit

/// Une source d'aperçus par ouverture. Dans une même planche, le geste continue
/// de déplacer la cible sans relancer son chargement.
@MainActor
final class VideoPreviews {
    private let jellyfin: Jellyfin
    private let itemID: String
    private let playerItem: AVPlayerItem
    private let display: (Double, UIImage?) -> Void
    private let tiles = NSCache<NSNumber, UIImage>()
    private var loading: Task<Void, Never>?
    private var loadingTile: Int?
    private var target: Double?
    private var requestedCell: (tile: Int, cell: Int)?
    private var frames: AVAssetImageGenerator?
    var info: Trickplay?

    init(jellyfin: Jellyfin, itemID: String, playerItem: AVPlayerItem, display: @escaping (Double, UIImage?) -> Void) {
        self.jellyfin = jellyfin
        self.itemID = itemID
        self.playerItem = playerItem
        self.display = display
        tiles.countLimit = 4
        tiles.totalCostLimit = 32 * 1024 * 1024
    }

    func cancel() {
        target = nil
        loading?.cancel()
        loading = nil
        frames?.cancelAllCGImageGeneration()
        tiles.removeAllObjects()
    }

    func preview(at seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        target = seconds
        requestedCell = nil
        guard let info, info.interval > 0, info.thumbnailCount > 0,
              info.tileWidth > 0, info.tileHeight > 0, info.tileWidth <= Int.max / info.tileHeight,
              info.width > 0, info.height > 0 else { return frame(at: seconds) }
        let perTile = info.tileWidth * info.tileHeight
        let position = seconds * 1000 / Double(info.interval)
        guard position < Double(Int.max) else { return }
        let index = min(Int(position), info.thumbnailCount - 1)
        let tile = index / perTile
        let cell = index % perTile
        requestedCell = (tile, cell)
        if let sheet = tiles.object(forKey: NSNumber(value: tile)) {
            display(seconds, thumbnail(sheet, cell: cell, info: info))
            return
        }
        guard loadingTile != tile else { return }
        loading?.cancel()
        loadingTile = tile
        loading = Task { [weak self, jellyfin, itemID] in
            let sheet = await jellyfin.trickplayTile(itemID, width: info.width, index: tile)
            guard let self, !Task.isCancelled, jellyfin.cache.isValid else { return }
            self.loadingTile = nil
            guard let sheet, let target = self.target else { return }
            self.tiles.setObject(sheet, forKey: NSNumber(value: tile),
                                 cost: sheet.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
            // Le cache peut évincer une grande planche dès son insertion.
            guard let requested = self.requestedCell, requested.tile == tile else { return }
            self.display(target, self.thumbnail(sheet, cell: requested.cell, info: info))
        }
    }

    private func thumbnail(_ sheet: UIImage, cell: Int, info: Trickplay) -> UIImage? {
        let width = sheet.size.width / CGFloat(info.tileWidth)
        let height = width * CGFloat(info.height) / CGFloat(info.width)
        let rect = CGRect(x: CGFloat(cell % info.tileWidth) * width, y: CGFloat(cell / info.tileWidth) * height,
                          width: width, height: height)
        return sheet.cgImage?.cropping(to: rect.integral).map { UIImage(cgImage: $0) }
    }

    /// Sans planches Jellyfin, demander une image proche à AVFoundation pour les fichiers locaux et la démo.
    private func frame(at seconds: Double) {
        guard let asset = playerItem.asset as? AVURLAsset,
              asset.url.isFileURL || asset.url.pathExtension.lowercased() == "mp4" else { return }
        let generator = frames ?? {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 800, height: 800)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
            frames = generator
            return generator
        }()
        generator.cancelAllCGImageGeneration()
        generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] image, _, _ in
            guard let image else { return }
            Task { @MainActor in
                guard let self, self.target == seconds, self.requestedCell == nil else { return }
                self.display(seconds, UIImage(cgImage: image))
            }
        }
    }
}
