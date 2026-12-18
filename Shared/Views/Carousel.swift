import SwiftUI

/// L'en-tête de l'accueil et de Découvrir : un carrousel de pages qui défile seul, avec des
/// points dont celui en cours se remplit. Sur Apple TV, la première page seule.
struct Carousel<Element: Identifiable, Page: View>: View {
    let items: [Element]
    /// La page, et le retrait à gauche (l'encoche en paysage) pour son texte.
    @ViewBuilder let page: (Element, CGFloat) -> Page
    @State private var current: Element.ID?
    /// Où en est le défilement automatique de la page en cours, de 0 à 1.
    @State private var progress: Double = 0
    @State private var leading: CGFloat = 0
    private let interval = 8.0
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrolling = false

    private struct Cycle: Equatable {
        let ids: [Element.ID]
        let current: Element.ID?
        let active: Bool
    }

    var body: some View {
        #if os(tvOS)
        // Tout l'écran, comme JellyTV : le premier rayon passe sur le bas, déjà fondu.
        if let first = items.first {
            page(first, 0)
                .containerRelativeFrame(.vertical)
                .padding(.bottom, -Metrics.heroPeek)
        }
        #else
        let ids = items.map(\.id)
        let cycle = Cycle(ids: ids, current: current,
                          active: ids.count > 1 && scene == .active && !scrolling && !reduceMotion)
        VStack(spacing: 18) {
            ScrollView(.horizontal) {
                // Pas `Lazy` : une dizaine de pages, toutes gardées. Paresseuse, la page qui s'en va était
                // retirée avant la fin du glissement, et son image disparaissait trop tôt.
                HStack(spacing: 0) {
                    ForEach(items) { page($0, leading).containerRelativeFrame(.horizontal) }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.never)
            .scrollPosition(id: $current)
            // L'image de chaque page déborde vers le bas, sous les points et le premier rayon.
            .scrollClipDisabled()
            // Moins haut sur iPad et Mac, comme JellyTV : le haut du premier rayon reste à l'écran.
            .containerRelativeFrame(.vertical) { height, _ in Metrics.wide ? min(height * 0.82, 960) : min(height * 0.8, 860) }
            .overlay(alignment: .bottom) {
                // Centrés dans la page, pas sous la barre latérale où l'image déborde.
                if Metrics.wide { dots.padding(.bottom, 18).padding(.leading, leading) }
            }
            .ignoresSafeArea(edges: .horizontal)
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { leading = $0 }
            .onScrollPhaseChange { _, phase in scrolling = phase != .idle }
            .onChange(of: ids, initial: true) { _, ids in
                if let current, ids.contains(current) { return }
                current = ids.first
            }
            .task(id: cycle) {
                progress = reduceMotion || ids.count < 2 ? 1 : 0
                guard cycle.active else { return }
                withAnimation(.linear(duration: interval)) { progress = 1 }
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, !scrolling, scene == .active, !reduceMotion,
                      current == cycle.current else { return }
                let index = current.flatMap { ids.firstIndex(of: $0) } ?? 0
                withAnimation(.smooth(duration: 1.1)) { current = ids[(index + 1) % ids.count] }
            }

            if !Metrics.wide { dots }
        }
        #endif
    }

    private var dots: some View {
        PageDots(ids: items.map(\.id), current: current ?? items.first?.id, progress: progress)
    }
}

/// Une page d'en-tête : l'image qui se fond dans la page, le titre (logo ou texte) et une ligne
/// d'infos posés dessus, puis les boutons au centre.
struct HeroLayout<Title: View, Actions: View>: View {
    let image: URL?
    let info: [String]
    var certification: String? = nil
    var score: Int? = nil
    /// Sur iPad, Mac et Apple TV seulement, sous les infos, comme JellyTV.
    var overview: String? = nil
    var inset: CGFloat = 0
    let open: () -> Void
    @ViewBuilder var title: Title
    @ViewBuilder var actions: Actions

    var body: some View {
        if Metrics.wide { wide } else { compact }
    }

    #if os(tvOS)
    private static var contentBottom: CGFloat { Metrics.margin * 1.2 + Metrics.heroPeek }
    private static var bleed: CGFloat { 0 }
    private static var fade: CGFloat { 200 }
    #else
    private static var contentBottom: CGFloat { 44 }
    /// L'image déborde sous l'en-tête et s'efface sur `fade` points : le milieu du fondu tombe entre les
    /// points du carrousel et le titre du premier rayon.
    private static var bleed: CGFloat { 65 }
    private static var fade: CGFloat { 100 }
    #endif

    /// Le groupe hérite de l'alignement et de l'espacement de chaque présentation.
    @ViewBuilder private var heading: some View {
        title
        HStack(spacing: 8) {
            Text(info.joined(separator: " • ")).lineLimit(1)
            if let certification { Badge(text: certification).fixedSize() }
            if let score { TMDBScore(percent: score).fixedSize() }
        }
        .font(.subheadline.weight(.medium))
        .shadow(color: .black.opacity(0.6), radius: 6)
    }

    /// iPad, Mac et Apple TV, comme l'app TV : l'image sur toute la largeur, assombrie à gauche, et
    /// titre, infos et boutons alignés en bas à gauche, posés dessus.
    private var wide: some View {
        Color.clear
            .frame(maxHeight: .infinity)
            .heroBackdrop(bleed: Self.bleed, fade: Self.fade) { Artwork(url: image).overlay { WideHeroShade() } }
            .contentShape(.rect)
            #if !os(tvOS)
            .onTapGesture(perform: open)
            #endif
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 14) {
                    heading
                    if let overview, !overview.isEmpty {
                        Text(overview).font(.callout).lineLimit(2)
                            .shadow(color: .black.opacity(0.6), radius: 6)
                    }
                    HeroActions { actions }
                        .padding(.top, 4)
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.leading, Metrics.margin + inset)
                // Sur iPad et Mac, plus bas, juste au-dessus des points : le dégradé, long, s'étend derrière.
                .padding(.bottom, Self.contentBottom)
            }
    }

    private var compact: some View {
        VStack(spacing: 16) {
            Artwork(url: image)
                .overlay { CompactHeroShade() }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.65), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 10) {
                        heading
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Metrics.margin)
                }
                .contentShape(.rect)
                #if !os(tvOS)
                .onTapGesture(perform: open)
                #endif

            HeroActions { actions }
        }
        .padding(.leading, inset)
    }
}

/// Garde les titres lisibles sur les scènes claires, y compris en grand texte.
struct CompactHeroShade: View {
    var body: some View {
        LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .init(x: 0.5, y: 0.25), endPoint: .bottom)
            .allowsHitTesting(false)
    }
}

/// Le voile des en-têtes larges : sombre à gauche, sous le texte, et en bas, vers la page.
struct WideHeroShade: View {
    var body: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.75), location: 0), .init(color: .clear, location: 0.6)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.55), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
    }
}

/// Les points sous un carrousel : celui de la page en cours s'allonge et se remplit.
struct PageDots<ID: Hashable>: View {
    let ids: [ID]
    let current: ID?
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ids, id: \.self) { id in
                if id == current {
                    Capsule().fill(.white.opacity(0.3)).frame(width: 52, height: 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.echoGradient).frame(width: max(8, 52 * progress), height: 8)
                        }
                } else {
                    Circle().fill(.white.opacity(0.4)).frame(width: 8, height: 8)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: current)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}
