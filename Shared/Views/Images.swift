import Coulisse
import SwiftUI

/// Le serveur et TMDB fournissent des URL d'images publiques. URLCache suit leurs en-têtes HTTP.
enum ImageLoader {
    private static let thumbnails = ThumbnailLoader()
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 12
        config.urlCache = .shared
        return URLSession(configuration: config)
    }()

    static func cached(_ url: URL, pixels: Int) -> UIImage? {
        thumbnails.cached(url.absoluteString, pixels: pixels, profile: Session.shared.cache)
    }

    static func image(_ url: URL, pixels: Int) async -> UIImage? {
        await thumbnails.image(url.absoluteString, pixels: pixels, profile: Session.shared.cache) {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true
            else { return nil }
            return await ThumbnailLoader.decode(data, pixels: pixels)
        }
    }
}

private struct ImageKey: Equatable {
    let url: URL?
    let pixels: Int
    let revision: UUID

    var cached: UIImage? {
        guard let url, pixels > 0 else { return nil }
        return ImageLoader.cached(url, pixels: pixels)
    }
}

/// Une image chargée à la taille de son cadre, qu'elle remplit.
struct Artwork: View {
    let url: URL?
    /// Plus grande dimension en points quand le cadre est connu d'avance : évite la double passe de mesure.
    var size: CGFloat? = nil
    @State private var loaded: (key: ImageKey, image: UIImage)?
    @State private var measuredPixels = 0
    @Environment(\.displayScale) private var scale

    private static func bucket(points: CGFloat, scale: CGFloat) -> Int {
        min(Int((points * scale / 160).rounded(.up)) * 160, 2400)
    }

    var body: some View {
        let displayScale = scale
        let pixels = size.map { Self.bucket(points: $0, scale: displayScale) } ?? measuredPixels
        let key = ImageKey(url: url, pixels: pixels, revision: Session.shared.revision)
        let current = loaded?.key == key ? loaded?.image : nil
        let cached = current == nil ? key.cached : nil
        Rectangle().fill(Color.base300)
            .overlay {
                if let shown = current ?? cached {
                    Image(uiImage: shown).resizable().scaledToFill()
                }
            }
            .clipped()
            .modifier(GeometryPixels(enabled: size == nil, scale: displayScale, pixels: $measuredPixels))
            .task(id: key) {
                guard !Task.isCancelled, key.revision == Session.shared.revision else { return }
                if current != nil { return }
                if let image = cached ?? key.cached {
                    loaded = (key, image)
                    return
                }
                loaded = nil
                guard let url, key.pixels > 0 else { return }
                let start = ContinuousClock.now
                guard let image = await ImageLoader.image(url, pixels: key.pixels),
                      !Task.isCancelled, key.revision == Session.shared.revision else { return }
                // Seule une image qui s'est fait attendre apparaît en fondu.
                if ContinuousClock.now - start > .milliseconds(150) {
                    withAnimation(.easeOut(duration: 0.2)) { loaded = (key, image) }
                } else {
                    loaded = (key, image)
                }
            }
    }
}

private struct GeometryPixels: ViewModifier {
    let enabled: Bool
    let scale: CGFloat
    @Binding var pixels: Int

    func body(content: Content) -> some View {
        if enabled {
            // La plus grande dimension du cadre, arrondie pour partager les tailles voisines.
            content.onGeometryChange(for: Int.self) { proxy in
                Int((max(proxy.size.width, proxy.size.height) * scale / 160).rounded(.up)) * 160
            } action: { pixels = min($0, 2400) }
        } else {
            content
        }
    }
}

/// Un logo en entier dans son cadre. Le contenu de remplacement prend le relais en cas d'échec.
struct LogoImage<Fallback: View>: View {
    let url: URL?
    var maxPixels = 900
    var contentMode: ContentMode = .fit
    @ViewBuilder var fallback: Fallback
    @State private var loaded: (key: ImageKey, image: UIImage?)?

    var body: some View {
        let key = ImageKey(url: url, pixels: maxPixels, revision: Session.shared.revision)
        let current = loaded?.key == key ? loaded?.image : nil
        let cached = current == nil ? key.cached : nil
        Group {
            if let shown = current ?? cached {
                Image(uiImage: shown).resizable().aspectRatio(contentMode: contentMode)
            } else if url == nil || loaded?.key == key {
                fallback
            } else {
                Color.clear
            }
        }
        .task(id: key) {
            guard !Task.isCancelled, key.revision == Session.shared.revision else { return }
            if current != nil { return }
            if let image = cached ?? key.cached {
                loaded = (key, image)
                return
            }
            loaded = nil
            guard let url else { return }
            let image = await ImageLoader.image(url, pixels: key.pixels)
            guard !Task.isCancelled, key.revision == Session.shared.revision else { return }
            loaded = (key, image)
        }
    }
}
