import Coulisse
import SwiftUI

/// La hauteur de la bande au-dessus de la grille, où flotte le bouton Grille/Sections.
enum PosterGridStrip { static let height = TVGridStrip.height }

/// Une grille d'affiches sur Apple TV : la bibliothèque, Tendances, les chaînes, les studios… La
/// grille de Coulisse, à la taille des affiches, avec leurs images préchargées.
struct PosterGridTV<Element: Identifiable & Hashable, Cell: View>: View {
    typealias Toggle = TVGrid<Element, Cell>.Toggle

    /// Une section sans titre : la grille d'un seul tenant.
    let sections: [(title: String?, items: [Element])]
    let size: CGFloat
    var toggle: Toggle? = nil
    /// L'affiche à précharger pour les rangées qui arrivent.
    var prefetch: (Element) -> URL? = { _ in nil }
    /// La dernière case est demandée : la page suivante d'une liste paginée.
    var reachedEnd: (() -> Void)? = nil
    let select: (Element) -> Void
    /// La vignette, et si sa case a le focus.
    @ViewBuilder let cell: (Element, Bool) -> Cell

    @Environment(\.displayScale) private var scale

    var body: some View {
        // Le titre et l'année sous l'affiche, et la place du soulèvement au focus.
        let item = CGSize(width: size, height: size * 1.5 + Metrics.cardLift * 2 + 8 + 80)
        // Décodées d'avance à la taille que `Artwork` demandera.
        let pixels = min(Int((size * 1.5 * scale / 160).rounded(.up)) * 160, 2400)
        TVGrid(sections: sections, itemSize: item, spacing: Metrics.spacing, margin: Metrics.margin,
               titleSize: Metrics.shelfTitle, toggle: toggle,
               prefetch: { elements in
                   let urls = elements.compactMap(prefetch)
                   guard !urls.isEmpty else { return }
                   Task {
                       await withTaskGroup(of: Void.self) { group in
                           var next = 0
                           let limit = min(6, urls.count)
                           while next < limit {
                               let url = urls[next]
                               next += 1
                               group.addTask { _ = await ImageLoader.image(url, pixels: pixels) }
                           }
                           while await group.next() != nil, next < urls.count {
                               let url = urls[next]
                               next += 1
                               group.addTask { _ = await ImageLoader.image(url, pixels: pixels) }
                           }
                       }
                   }
               },
               presentation: { AnyHashable($0) }, reachedEnd: reachedEnd, select: select, cell: cell)
    }
}
