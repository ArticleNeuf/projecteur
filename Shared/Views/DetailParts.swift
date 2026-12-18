import SwiftUI
import Synchronization

// Les pièces des fiches de film et de série, communes à Jellyfin et à Seerr.

/// Le logo de TMDB : « TM » et « DB » sur deux lignes, chacun avec sa pastille, aux couleurs de TMDB.
struct TMDBBadge: View {
    var height: CGFloat = 14

    var body: some View {
        let gradient = LinearGradient(colors: [Color(hex: 0x90CEA1), Color(hex: 0x01B4E4)], startPoint: .leading, endPoint: .trailing)
        VStack(alignment: .leading, spacing: height * 0.1) {
            HStack(spacing: height * 0.12) {
                Text("TM").font(.system(size: height * 0.46, weight: .black))
                Capsule().frame(width: height * 1.0, height: height * 0.34)
            }
            HStack(spacing: height * 0.12) {
                Capsule().frame(width: height * 0.8, height: height * 0.34)
                Text("DB").font(.system(size: height * 0.46, weight: .black))
            }
        }
        .foregroundStyle(gradient)
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Note TMDB")
    }
}

/// La couleur d'une note : vert au-dessus de 70 %, orange au-dessus de 50 %, rouge en dessous.
func scoreColor(_ percent: Int) -> Color {
    percent >= 70 ? Color(hex: 0x6BCB77) : percent >= 50 ? Color(hex: 0xF2994A) : Color(hex: 0xEB5757)
}

/// « [TMDB] 72 % »
struct TMDBScore: View {
    let percent: Int

    var body: some View {
        HStack(spacing: 4) {
            TMDBBadge()
            Text("\(percent) %")
        }
    }
}

/// En grand texte, garder le bouton de lecture sur sa propre ligne.
struct HeroActions<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if size >= .xxxLarge {
            Group(subviews: content) { buttons in
                VStack(alignment: Metrics.wide ? .leading : .center, spacing: 12) {
                    buttons.first
                    HStack(spacing: 12) { ForEach(buttons.dropFirst()) { $0 } }
                }
            }
        } else {
            HStack(spacing: 12) { content }
        }
    }
}

private struct SummaryText: View {
    let text: String
    let lines: Int
    @State private var expanded = false
    @State private var truncated = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .lineLimit(expanded ? nil : lines)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if !expanded {
                        GeometryReader { area in
                            let visibleHeight = area.size.height
                            Text(text).fixedSize(horizontal: false, vertical: true).hidden()
                                .onGeometryChange(for: Bool.self) { $0.size.height > visibleHeight + 1 } action: {
                                    truncated = $0
                                }
                        }
                    }
                }
                .font(.callout)
            if truncated || expanded {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) { expanded.toggle() }
                } label: {
                    Label(expanded ? "Réduire" : "Voir plus", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).pointer()
            }
        }
    }
}

/// L'en-tête d'une fiche : l'affiche en grand, le logo ou le titre et les genres posés dessus ;
/// puis les boutons au centre, le résumé et la ligne d'informations.
struct DetailHero<Actions: View>: View {
    let poster: URL?
    let backdrop: URL?
    var logo: URL? = nil
    let title: String
    var genres: [String] = []
    var certification: String? = nil
    var overview: String? = nil
    var facts: [String] = []
    /// La note TMDB, en pourcentage.
    var score: Int? = nil
    /// « Un film de Cristian Mungiu » sous le titre, et ce qu'ouvre un toucher dessus.
    var credit: String? = nil
    var openCredit: (() -> Void)? = nil
    /// La photo du réalisateur, pour la page d'informations de l'Apple TV.
    var creditPhoto: URL? = nil
    /// La part de l'écran que prend l'image. Une série en prend moins, comme dans l'app TV : ses
    /// épisodes se voient dès l'ouverture.
    var heightRatio: CGFloat = 0.82
    @ViewBuilder var actions: Actions

    #if os(tvOS)
    @State private var expanded = false
    #endif

    /// Une scène du film, recadrée : l'affiche porte déjà le titre, qui doublerait le logo posé dessus.
    private var image: URL? { backdrop ?? poster }

    var body: some View {
        if Metrics.wide {
            wide
                #if !os(tvOS)
                // La première section (saisons, bandes-annonces…) plus près des informations, comme l'app TV :
                // l'image s'efface déjà dessous.
                .padding(.bottom, -Metrics.spacing * 1.5)
                #endif
        } else {
            compact
        }
    }

    #if os(tvOS)
    private static var bleed: CGFloat { 0 }
    private static var fade: CGFloat { 160 }
    #else
    /// L'image déborde sous l'en-tête et s'efface lentement derrière les saisons et les rayons :
    /// coupée au ras des informations, son dégradé s'arrêtait trop tôt.
    private static var bleed: CGFloat { 160 }
    private static var fade: CGFloat { 300 }
    #endif

    /// iPad, Mac et Apple TV, comme l'app TV : l'image en grand, et tout l'en-tête aligné en bas à
    /// gauche dessus — titre, genres, boutons, résumé et informations.
    private var wide: some View {
        // La hauteur de l'image est un minimum. Le résumé déplié et le grand texte
        // agrandissent la fiche au lieu de repousser le titre sous la barre de navigation.
        ZStack(alignment: .bottomLeading) {
            Color.clear.containerRelativeFrame(.vertical) { height, _ in height * heightRatio }
            VStack(alignment: .leading, spacing: 14) {
                titleView
                if !genres.isEmpty {
                    Text(genres.prefix(3).joined(separator: " • ")).lineLimit(1)
                        .font(.subheadline.weight(.medium))
                        .shadow(color: .black.opacity(0.6), radius: 6)
                }
                if let credit {
                    #if os(tvOS)
                    // Ouvre la page du réalisateur, avec le voile discret du résumé : pas un bouton.
                    Button { openCredit?() } label: {
                        Text(credit).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                            .shadow(color: .black.opacity(0.6), radius: 6)
                    }
                    .buttonStyle(FocusTextStyle()).pointer()
                    .disabled(openCredit == nil)
                    #else
                    Button { openCredit?() } label: {
                        Text(credit).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                            .shadow(color: .black.opacity(0.6), radius: 6)
                    }
                    .buttonStyle(.plain).pointer()
                    .disabled(openCredit == nil)
                    #endif
                }
                HeroActions { actions }
                    .padding(.vertical, 4)
                if let overview, !overview.isEmpty {
                    #if os(tvOS)
                    // Comme l'app TV : le résumé se sélectionne d'un voile discret et s'ouvre en entier.
                    Button { expanded = true } label: {
                        Text(overview).font(.callout).lineLimit(3).multilineTextAlignment(.leading)
                            .shadow(color: .black.opacity(0.5), radius: 6)
                    }
                    .buttonStyle(FocusTextStyle()).pointer()
                    .fullScreenCover(isPresented: $expanded) { infoPage }
                    #if DEBUG
                    // `-debugInfo YES` : la page d'informations ouverte, pour les captures.
                    .task { if UserDefaults.standard.bool(forKey: "debugInfo") { expanded = true } }
                    #endif
                    #else
                    SummaryText(text: overview, lines: 3)
                        .shadow(color: .black.opacity(0.5), radius: 6)
                    #endif
                }
                factsRow
            }
            .frame(maxWidth: 640, alignment: .leading)
            #if !os(tvOS)
            .padding(.top, 90)
            .padding(.trailing, 16)
            #endif
            .padding(.leading, Metrics.margin)
            .padding(.bottom, Metrics.margin * 0.6)
        }
        .heroBackdrop(bleed: Self.bleed, fade: Self.fade) { Artwork(url: image).overlay { WideHeroShade() } }
    }

    private var compact: some View {
        VStack(spacing: 16) {
            Artwork(url: image)
                .overlay { CompactHeroShade() }
                .containerRelativeFrame(.vertical) { height, _ in height * min(heightRatio, 0.68) }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottom) {
                    VStack(spacing: 10) {
                        titleView
                        if !genres.isEmpty || certification != nil {
                            HStack(spacing: 8) {
                                Text(genres.prefix(3).joined(separator: " • ")).lineLimit(1)
                                if let certification { Badge(text: certification).fixedSize() }
                            }
                            .font(.subheadline.weight(.medium))
                            .shadow(color: .black.opacity(0.6), radius: 6)
                        }
                        if let credit {
                            Button { openCredit?() } label: {
                                Text(credit).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                                    .shadow(color: .black.opacity(0.6), radius: 6)
                            }
                            .buttonStyle(.plain).pointer()
                            .disabled(openCredit == nil)
                        }
                    }
                    .padding(.horizontal, Metrics.margin)
                }

            HeroActions { actions }
                .padding(.horizontal, Metrics.margin)

            VStack(alignment: .leading, spacing: 12) {
                if let overview, !overview.isEmpty {
                    SummaryText(text: overview, lines: 2)
                }
                factsRow
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, Metrics.margin)
        }
    }

    @ViewBuilder private var titleView: some View {
        if let logo {
            LogoImage(url: logo) { titleText }
            .frame(maxWidth: Metrics.wide ? 420 : 300, maxHeight: Metrics.wide ? 140 : 110,
                   alignment: Metrics.wide ? .leading : .center)
        } else {
            titleText
        }
    }

    private var titleText: some View {
        Text(title).font(.display(Metrics.wide ? 46 : 34, relativeTo: .largeTitle))
            .multilineTextAlignment(Metrics.wide ? .leading : .center).lineLimit(3)
            .shadow(color: .black.opacity(0.6), radius: 8)
    }

    #if os(tvOS)
    /// Le résumé complet reste accessible à la télécommande, même au-delà d'une page.
    private var infoPage: some View {
        ScrollView {
            information.padding(90)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .focusable()
        .background {
            ZStack {
                Color.base100
                Artwork(url: image).blur(radius: 70).overlay(Color.black.opacity(0.65))
            }
            .ignoresSafeArea()
        }
    }

    private var information: some View {
        HStack(alignment: .top, spacing: 70) {
            Artwork(url: poster)
                .frame(width: 400, height: 600)
                .clipShape(.rect(cornerRadius: Metrics.corner))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 20)
            VStack(alignment: .leading, spacing: 26) {
                Text(title).font(.display(56, relativeTo: .title)).lineLimit(2)
                if !genres.isEmpty {
                    Text(genres.joined(separator: " • ")).font(.headline)
                }
                facts(.callout.weight(.medium))
                if let credit {
                    HStack(spacing: 18) {
                        Artwork(url: creditPhoto)
                            .frame(width: 84, height: 84)
                            .clipShape(.circle)
                        Text(credit).font(.headline)
                    }
                }
                if let overview, !overview.isEmpty {
                    Text(overview).font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 1050, alignment: .leading)
        }
    }
    #endif

    private var factsRow: some View { facts(.caption.weight(.medium)) }

    private func facts(_ font: Font) -> some View {
        HStack(spacing: 10) {
            if !facts.isEmpty { Text(facts.joined(separator: " • ")) }
            if let certification { Badge(text: certification) }
            if let score { TMDBScore(percent: score) }
        }
        .font(font)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// L'âge conseillé, dans un petit cadre.
struct Badge: View {
    let text: String

    var body: some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary, lineWidth: 1))
    }
}

/// L’action principale d’une fiche Seerr reprend la teinte de « Lire ».
struct DetailButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.headline).lineLimit(1)
                .padding(.horizontal, 14).frame(minWidth: 130, minHeight: 34)
        }
        .echoPrimaryButton().pointer()
        .controlSize(.large)
    }
}

/// Un bouton rond, une icône seule.
struct RoundButton: View {
    let symbol: String
    let label: String
    /// Une couleur d'état (le vert de « vu ») ; sinon le blanc des boutons de verre.
    var color: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.headline).frame(width: 34, height: 34)
                .foregroundStyle(color ?? .white)
        }
        .buttonStyle(.glass).pointer()
        .buttonBorderShape(.circle)
        .glassLabel()
        .controlSize(.large)
        .accessibilityLabel(label)
    }
}

/// Le « ••• » d'un titre Jellyfin : favori, vu et téléchargement en tête, puis les autres actions.
/// « Suivre » en rond, à côté de « Lire », comme le ✓ de l'app TV : le favori Jellyfin, dont Suivis
/// guette les nouveaux épisodes (une série) ou le prochain volet (un film d'une saga).
struct FollowItemButton: View {
    let item: Item
    var saga: String? = nil
    @Environment(\.jellyfin) private var jellyfin
    @State private var on: Bool?

    var body: some View {
        let followed = on ?? (item.userData?.isFavorite == true)
        RoundFollowButton(followed: followed, saga: saga) {
            on = !followed
            Task { try? await jellyfin.setFavorite(item.id, !followed) }
        }
    }
}

/// Le rond « + » / « ✓ » lui-même, pour un titre de la bibliothèque comme du catalogue.
struct RoundFollowButton: View {
    let followed: Bool
    var saga: String? = nil
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: followed ? "heart.fill" : "heart").font(.headline.weight(.semibold))
                #if targetEnvironment(macCatalyst)
                .foregroundStyle(.white).frame(width: 44, height: 44)
                .clickableGlass(in: .circle)
                #else
                .frame(width: 34, height: 34)
                #endif
                .contentTransition(.symbolEffect(.replace))
        }
        #if targetEnvironment(macCatalyst)
        .buttonStyle(.plain).pointer()
        #else
        .buttonStyle(.glass).pointer()
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .glassLabel()
        #endif
        .accessibilityLabel(followed ? "Ne plus suivre" : saga.map { "Suivre la saga \($0)" } ?? "Suivre la série")
        #if !os(tvOS)
        .help(saga.map { followed ? "Saga \($0) suivie : ses prochains volets arrivent dans Suivis" : "Suivre la saga \($0)" }
              ?? (followed ? "Série suivie : ses nouveaux épisodes arrivent dans Suivis" : "Suivre la série"))
        #endif
    }
}

struct ItemMenuButton: View {
    let item: Item
    /// Le nom de la saga d'un film : « Suivre la saga Dune ». Sans saga, rien à suivre pour un film.
    var saga: String? = nil
    @Environment(\.jellyfin) private var jellyfin

    var body: some View {
        Menu {
            // À plat : sur Mac, un groupe n'affichait que des icônes, et « Suivre » ne se voyait pas.
            quickActions
            if !item.isFolder {
                Button("Lire depuis le début", systemImage: "arrow.counterclockwise") {
                    PlayerController.play(item, with: jellyfin, fromStart: true)
                }
            }
            if item.type == "Series" {
                Button(item.played ? "Marquer la série comme non vue" : "Marquer la série comme vue",
                       systemImage: item.played ? "eye.slash" : "eye") {
                    Task { try? await jellyfin.setPlayed(item.id, !item.played); refresh() }
                }
            }
        } label: {
            MoreLabel()
        }
        .menuIndicator(.hidden)
        .moreButtonStyle()
    }

    @ViewBuilder private var quickActions: some View {
        let favorite = item.userData?.isFavorite == true
        // Une série : ses nouveaux épisodes ; un film : le prochain volet de sa saga, dans Suivis.
        if item.type != "Movie" || saga != nil {
            let what = item.type == "Movie" ? "la saga \(saga ?? "")" : item.type == "Series" ? "la série" : ""
            Button(favorite ? "Ne plus suivre \(what)" : "Suivre \(what)", systemImage: favorite ? "heart.slash" : "heart") {
                Task { try? await jellyfin.setFavorite(item.id, !favorite); refresh() }
            }
        }
        Button(item.played ? "Non vu" : "Vu", systemImage: item.played ? "checkmark.circle.fill" : "checkmark.circle") {
            Task { try? await jellyfin.setPlayed(item.id, !item.played); refresh() }
        }
        #if !os(tvOS)
        if !item.isFolder {
            if let entry = Downloads.shared.entry(item.id, on: jellyfin.server) {
                Button("Supprimer", systemImage: "trash") { Downloads.shared.delete(entry.id) }
            } else {
                Button("Télécharger", systemImage: "arrow.down.circle") { Task { await Downloads.shared.start(item, with: jellyfin) } }
            }
        }
        #endif
    }

    /// Les pages se rechargent comme après une lecture.
    private func refresh() { NotificationCenter.default.post(name: .playbackEnded, object: nil) }
}

/// Le rond « ••• » qui ouvre les actions d'une fiche, de la même hauteur que le bouton voisin.
extension View {
    @ViewBuilder func moreButtonStyle() -> some View {
        #if targetEnvironment(macCatalyst)
        // Sur Mac, le style de bouton dessine le cadre d'un menu natif : le rond est dans `MoreLabel`.
        menuStyle(.button).buttonStyle(.plain).pointer().accessibilityLabel("Actions")
        #else
        buttonStyle(.glass).pointer()
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .glassLabel()
            .accessibilityLabel("Actions")
        #endif
    }
}

/// L'icône « ••• ».
struct MoreLabel: View {
    var body: some View {
        #if targetEnvironment(macCatalyst)
        // Sur Mac, un menu ignore le style de bouton : le rond en verre est dessiné ici, à la hauteur de « Lire ».
        Image(systemName: "ellipsis").font(.headline).foregroundStyle(.white).frame(width: 44, height: 44)
            .clickableGlass(in: .circle)
        #else
        Image(systemName: "ellipsis").font(.headline).frame(width: 34, height: 34)
        #endif
    }
}

/// Le « ••• » d'un titre du catalogue : demander (depuis l'en-tête), la bande-annonce et TMDB.
struct SeerrMenuButton: View {
    let media: SeerrMedia
    let trailer: URL?
    /// Demander d'ici (l'en-tête de Découvrir) ; nil sur la fiche, qui a son propre bouton.
    var request: (() -> Void)? = nil
    @Environment(\.openURL) private var openURL

    var body: some View {
        Menu {
            if let request { Button("Demander", systemImage: "plus", action: request) }
            if let trailer {
                Button("Bande-annonce", systemImage: "play.rectangle") { openURL(trailer) }
            }
            if let tmdb = URL(string: "https://www.themoviedb.org/\(media.kind)/\(media.id)") {
                Button("Voir sur TMDB", systemImage: "safari") { openURL(tmdb) }
            }
        } label: {
            MoreLabel()
        }
        .menuIndicator(.hidden)
        .moreButtonStyle()
    }
}

/// Un membre de la distribution : sa photo ronde, son nom, son rôle.
struct CastCard: View {
    let name: String
    let role: String?
    let photo: URL?
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: Metrics.cardLift + 6) {
            Button { action?() } label: {
                Artwork(url: photo, size: Metrics.poster * 0.85)
                    .frame(width: Metrics.poster * 0.85, height: Metrics.poster * 0.85)
                    .clipShape(.circle)
            }
            .cardButton()
            .disabled(action == nil)
            Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
            if let role, !role.isEmpty { Text(role).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(width: Metrics.poster * 1.0)
        .padding(.top, Metrics.cardLift)
    }
}

/// Une bande-annonce YouTube : sa vignette et son nom ; un toucher l'ouvre.
struct TrailerCard: View {
    let name: String
    let thumbnail: URL?
    let url: URL
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button { openURL(url) } label: {
            Artwork(url: thumbnail, size: Metrics.landscape * 1.1)
                .frame(width: Metrics.landscape * 1.1, height: Metrics.landscape * 1.1 * 9 / 16)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(name).font(.headline).lineLimit(1).padding(12)
                }
                .clipShape(.rect(cornerRadius: Metrics.corner))
                .overlay(RoundedRectangle(cornerRadius: Metrics.corner).strokeBorder(.white.opacity(0.1)))
        }
        .cardButton()
    }
}

/// Un épisode : son image, son titre, son résumé et sa durée, et ses actions.
struct EpisodeCard: View {
    let item: Item
    @Environment(\.jellyfin) private var jellyfin

    var body: some View {
        #if os(tvOS)
        tv
        #else
        overlaid
        #endif
    }

    #if !os(tvOS)
    private var overlaid: some View {
        Button { PlayerController.play(item, with: jellyfin) } label: {
            EpisodeTile(image: jellyfin.landscape(item), number: item.indexNumber, title: item.title, overview: item.overview,
                        detail: item.runtime > 0 ? item.runtime.duration : nil, played: item.played, progress: item.progress) {
                Menu { ItemActions(item: item) } label: {
                    Image(systemName: "ellipsis").frame(width: 28, height: 20).contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).pointer().menuIndicator(.hidden)
            }
        }
        .cardButton()
    }
    #endif
}

#if !os(tvOS)
/// Comme l'app TV d'Apple : l'image en entier, et dessus, sur un voile flou en bas, « ÉPISODE 1 »,
/// le titre, le résumé en deux lignes, la durée (ou la date) et un bouton à droite.
struct EpisodeTile<Trailing: View>: View {
    let image: URL?
    let number: Int?
    let title: String
    let overview: String?
    var detail: String? = nil
    var played = false
    var progress: Double? = nil
    @ViewBuilder var trailing: Trailing

    static var width: CGFloat { Metrics.wide ? 250 : 230 }

    var body: some View {
            Artwork(url: image, size: Self.width)
                .frame(width: Self.width, height: Self.width * 0.8)
                .overlay(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(number.map { "ÉPISODE \($0)" } ?? "ÉPISODE").font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                        Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(overview ?? " ").font(.caption).foregroundStyle(.white.opacity(0.8))
                            .lineLimit(2, reservesSpace: true)
                        HStack(spacing: 8) {
                            if let detail { Text(detail) }
                            if played { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            Spacer()
                            trailing
                        }
                        .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                        .frame(minHeight: 20)
                        .padding(.top, 2)
                        if let progress { ProgressBar(value: progress).padding(.top, 2) }
                    }
                    .foregroundStyle(.white)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        // Le bas de l'image flouté et assombri, qui se fond vers le haut.
                        Rectangle().fill(.ultraThinMaterial)
                            .overlay(Color.black.opacity(0.25))
                            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.3)],
                                                 startPoint: .top, endPoint: .bottom))
                    }
                }
                .clipShape(.rect(cornerRadius: Metrics.corner))
                .overlay(RoundedRectangle(cornerRadius: Metrics.corner).strokeBorder(.white.opacity(0.1)))
    }
}
#endif

#if os(tvOS)
/// Sur Apple TV : une carte pleine, sous le focus, l'image en haut et le texte sur le fond.
extension EpisodeCard {
    private var tv: some View {
        Button { PlayerController.play(item, with: jellyfin) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Artwork(url: jellyfin.landscape(item))
                    .frame(height: Metrics.landscape * 1.1 * 9 / 16)
                    .overlay(alignment: .bottom) {
                        if let progress = item.progress {
                            ProgressBar(value: progress).padding(10)
                        }
                    }
                VStack(alignment: .leading, spacing: 6) {
                    Text([item.episodeLabel, item.title].compactMap(\.self).joined(separator: " · "))
                        .font(.headline).lineLimit(1)
                    Text(item.overview ?? " ").font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(3, reservesSpace: true)
                    HStack {
                        if item.runtime > 0 { Label(item.runtime.duration, systemImage: "clock") }
                        if item.played { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        Spacer()
                        Menu { ItemActions(item: item) } label: {
                            Image(systemName: "ellipsis").frame(width: 30, height: 24)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .padding(14)
            }
            .frame(width: Metrics.landscape * 1.1, alignment: .leading)
            .background(Color.base200)
            .clipShape(.rect(cornerRadius: Metrics.corner))
            .overlay(RoundedRectangle(cornerRadius: Metrics.corner).strokeBorder(.white.opacity(0.08)))
        }
        .cardButton()
    }
}
#endif

/// « À propos » : le titre, les genres et le résumé dans une carte, puis la note TMDB.
struct AboutShelf: View {
    let title: String
    let genres: [String]
    let overview: String?
    let score: Int?
    /// Le nombre de votes, quand on le connaît (Seerr).
    var votes: Int? = nil

    var body: some View {
        Shelf(title: "À propos") {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                if !genres.isEmpty { Text(genres.joined(separator: ", ").uppercased()).font(.caption.weight(.medium)) }
                Text(overview ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: Metrics.landscape * 1.1, height: 150, alignment: .topLeading)
            .background(Color.base200, in: .rect(cornerRadius: Metrics.corner))
            // Comme les cartes de notes de JellyTV : le logo, le pourcentage en grand, les votes.
            if let score {
                VStack(spacing: 10) {
                    TMDBBadge(height: 30)
                    Text("\(score) %").font(.display(32, relativeTo: .title)).foregroundStyle(scoreColor(score))
                    Text(votes.map { $0.formatted(.number.notation(.compactName)) + " votes" } ?? "TMDB")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(12)
                .frame(width: 140, height: 150)
                .background(Color.base200, in: .rect(cornerRadius: Metrics.corner))
            }
        }
    }
}

/// Les mots-clés, en pastilles « #… ».
struct TagChips: View {
    let tags: [String]

    var body: some View {
        if !tags.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(tags.prefix(20), id: \.self) { tag in
                        Text("#" + tag.lowercased()).font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .glassEffect(.regular, in: .capsule)
                    }
                }
                .padding(.horizontal, Metrics.margin)
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
    }
}

/// « Informations » : une ligne par fait, le libellé au-dessus de la valeur.
struct InfoList: View {
    let rows: [(label: String, value: String)]

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("Informations").font(.display(Metrics.shelfTitle, relativeTo: .title3))
                ForEach(rows, id: \.label) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.label).font(.subheadline.weight(.semibold))
                        Text(row.value).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.margin)
        }
    }
}

/// « Comment regarder » : les plateformes d'abonnement où le titre est disponible.
struct ProvidersList: View {
    let providers: [SeerrMedia.Provider]

    var body: some View {
        if !providers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Comment regarder").font(.display(Metrics.shelfTitle, relativeTo: .title3))
                ForEach(providers, id: \.id) { provider in
                    HStack(spacing: 14) {
                        Artwork(url: provider.logo, size: 52).frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Disponible sur").font(.caption).foregroundStyle(.secondary)
                            Text(provider.name).font(.headline)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: 420, alignment: .leading)
                    .background(Color.base200, in: .rect(cornerRadius: Metrics.corner))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.margin)
        }
    }
}

private enum LongDateCache {
    static let values = Mutex<[String: String?]>([:])
}

extension String {
    /// « 2024-03-07T00:00:00Z » ou « 2024-03-07 » en « 7 mars 2024 ».
    var longDate: String? {
        let day = String(prefix(10))
        if let hit = LongDateCache.values.withLock({ $0[day] }) { return hit }
        let formatted: String?
        if let date = try? Date(day + "T12:00:00Z", strategy: .iso8601) {
            formatted = date.formatted(date: .long, time: .omitted)
        } else {
            formatted = nil
        }
        LongDateCache.values.withLock { cache in
            if cache.count > 512 { cache.removeAll(keepingCapacity: true) }
            cache[day] = formatted
        }
        return formatted
    }
}
