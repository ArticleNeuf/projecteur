import SwiftUI

// Au cinéma : les films des personnes, studios et sagas suivis, en salle dans le pays choisi.

/// Le pays où chercher les sorties en salle. Le libellé est dessiné à part : sur Mac, un menu ignore
/// le style de bouton et prendrait toute la largeur, en gris.
struct CountryMenu<Label: View>: View {
    @ViewBuilder let label: Label
    @AppStorage("cinemaRegion") private var region = Cinema.defaultRegion

    var body: some View {
        Menu {
            Picker("Pays", selection: $region) {
                ForEach(Cinema.regions, id: \.code) { Text($0.name).tag($0.code) }
            }
        } label: { label }
        .menuStyle(.button)
        .pillButton()
        .fixedSize()
        .accessibilityLabel("Pays : \(Cinema.name(region))")
    }
}

struct CinemaRoute: Hashable {}

/// Les pays, et celui de l'appareil par défaut.
enum Cinema {
    static var defaultRegion: String { Locale.current.region?.identifier ?? "FR" }

    static func name(_ code: String) -> String { Locale.current.localizedString(forRegionCode: code) ?? code }

    /// Tous les pays, par nom.
    static let regions: [(code: String, name: String)] = Locale.Region.isoRegions
        .filter { $0.identifier.count == 2 && $0.identifier.allSatisfy(\.isLetter) }
        .map { ($0.identifier, name($0.identifier)) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

/// Les films des personnes, studios et sagas suivis qui sont à l'affiche ou vont sortir en salle
/// dans le pays choisi, à leur date de sortie de ce pays.
struct CinemaView: View {
    @Environment(\.seerr) private var seerr
    @State private var follows = Follows.shared
    @AppStorage("cinemaRegion") private var region = Cinema.defaultRegion
    @State private var now: [(media: SeerrMedia, date: String)]?
    @State private var soon: [(media: SeerrMedia, date: String)] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing * 2) {
                VStack(alignment: .leading, spacing: 10) {
                    #if !os(tvOS)
                    Text("Au cinéma").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        // Sous le retour flottant du Mac.
                        .padding(.top, Metrics.wide ? 56 : 0)
                    #endif
                    CountryMenu { GlassPill("En salle en \(Cinema.name(region))", systemImage: "mappin.and.ellipse", menu: true) }
                }
                .padding(.horizontal, Metrics.margin)

                if let now {
                    shelf("À l'affiche", now, subtitle: "Sortis ces six dernières semaines")
                    shelf("Bientôt en salle", soon, subtitle: "Les prochaines sorties")
                    if now.isEmpty, soon.isEmpty {
                        EmptyState("Rien en salle pour l'instant", systemImage: "ticket",
                                   description: Text("Aucun film de ceux que vous suivez n'est à l'affiche ou annoncé en \(Cinema.name(region))."))
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                } else {
                    SkeletonShelf()
                    SkeletonShelf()
                }
            }
            .padding(.vertical)
        }
        .navigationTitle("Au cinéma")
        #if !os(tvOS)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .scrollEdgeEffectHidden(true, for: .top)
        .ignoresSafeArea(.container, edges: Metrics.wide ? .top : [])
        #endif
        .task(id: region + follows.all.map(\.id).joined()) { await load() }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ entries: [(media: SeerrMedia, date: String)], subtitle: String) -> some View {
        if !entries.isEmpty {
            Shelf(title: title, subtitle: subtitle) {
                ForEach(entries, id: \.media.id) { ReleaseCard(media: $0.media, date: $0.date) }
            }
        }
    }

    /// Les films suivis sortis depuis deux mois ou à venir, puis la fiche de chacun pour ses dates
    /// par pays : la sortie en salle là, pas la première sortie mondiale.
    // ponytail: une fiche Seerr par film, plafonné à 60 ; mettre en cache si la page devient lente.
    private func load() async {
        guard let seerr else { return now = [] }
        let followed = follows.all, region = region, after = Releases.daysAgo(60)
        // La sélection retient les 60 premiers films dans l'ordre des suivis.
        let batches = await orderedMap(followed) { one in
            (try? await Releases.of(one, in: seerr, after: after)) ?? []
        }
        guard !Task.isCancelled else { return }
        let movies = batches.joined().filter { $0.kind == "movie" }
        var seen = Set<Int>()
        let unique = movies.filter { seen.insert($0.id).inserted }.prefix(60)
        let results = await orderedMap(Array(unique)) { movie -> (SeerrMedia, String)? in
            guard let details = try? await seerr.details(kind: "movie", id: movie.id),
                  let date = details.theatrical(in: region) else { return nil }
            return (movie, date)
        }
        guard !Task.isCancelled, self.region == region else { return }
        let dated = results.compactMap { $0 }
        let today = Releases.today, weeks = Releases.daysAgo(42)
        now = dated.filter { $0.1 <= today && $0.1 >= weeks }.sorted { $0.1 > $1.1 }.map { (media: $0.0, date: $0.1) }
        soon = dated.filter { $0.1 > today }.sorted { $0.1 < $1.1 }.map { (media: $0.0, date: $0.1) }
    }
}
