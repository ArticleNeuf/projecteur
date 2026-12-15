import SwiftUI

/// Un acteur ou un réalisateur, comme dans JellyTV : sa photo en grand, son nom, sa biographie
/// (« PLUS » pour tout lire), puis ses films et ses séries dans la bibliothèque.
/// Une personne à ouvrir sans fiche Jellyfin : celle d'un titre du catalogue, par son identifiant TMDB.
struct PersonRoute: Hashable {
    let tmdb: Int
    let name: String
}

struct PersonView: View {
    /// Dans Jellyfin ; nil pour une personne venue du catalogue, qu'on ne connaît que par TMDB.
    let person: Item?
    var tmdb: Int? = nil
    var name = ""
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.seerr) private var seerr
    /// Toute sa filmographie, par Seerr : ce qu'on a porte la coche verte.
    @State private var credits: [SeerrMedia]?
    @State private var full: Item?
    @State private var movies: [Item]?
    @State private var series: [Item]?
    @State private var expanded = false
    /// Sa fiche TMDB : la photo et la biographie quand Jellyfin ne l'a pas.
    @State private var profile: SeerrPerson?

    private var shown: Item? { full ?? person }
    private var title: String { shown?.title ?? profile?.name ?? name }
    private var biography: String? { shown?.overview.flatMap { $0.isEmpty ? nil : $0 } ?? profile?.biography }
    private var tmdbID: Int? { tmdb ?? shown?.tmdbID }
    private var photo: URL? { person.flatMap { jellyfin.image($0.id, width: 1200) } ?? profile?.photo }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacing * 2.5) {
                Artwork(url: photo)
                    .containerRelativeFrame(.vertical) { height, _ in height * 0.55 }
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(title).font(.display(36, relativeTo: .largeTitle)).lineLimit(2)
                                .shadow(color: .black.opacity(0.6), radius: 8)
                            // Ses prochains projets dans Suivis ; il faut son identifiant TMDB, donc Seerr.
                            if seerr != nil, let tmdbID {
                                FollowButton(followed: Followed(kind: .person, tmdb: tmdbID, name: title, imagePath: profile?.profilePath))
                            }
                        }
                        .padding(.horizontal, Metrics.margin)
                    }

                if let bio = biography, !bio.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Biographie").font(.display(Metrics.shelfTitle, relativeTo: .title3))
                        HStack(alignment: .bottom, spacing: 10) {
                            Text(bio).font(.callout).lineLimit(expanded ? nil : 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !expanded {
                                Button("PLUS") { withAnimation { expanded = true } }
                                    .font(.caption.weight(.bold))
                                    .buttonStyle(.glass).pointer()
                                    .glassLabel()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(.horizontal, Metrics.margin)
                }

                if let credits {
                    filmography("Films", credits.filter { $0.kind == "movie" })
                    filmography("Séries", credits.filter { $0.kind == "tv" })
                } else if seerr != nil, tmdbID != nil || (person != nil && full == nil) {
                    SkeletonShelf()
                } else {
                    // Sans Seerr : ce que la bibliothèque connaît.
                    if let movies { ItemShelf(title: "Films", items: movies) } else { SkeletonShelf() }
                    if let series { ItemShelf(title: "Séries", items: series) }
                }
            }
            .padding(.bottom, Metrics.margin)
        }
        .fullBleed()
        #if !os(tvOS)
        .tint(.white)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        #endif
        .diskFirstTask(id: person?.id ?? tmdb.map(String.init)) { await load() }
    }

    @ViewBuilder
    private func filmography(_ title: String, _ media: [SeerrMedia]) -> some View {
        if !media.isEmpty {
            Shelf(title: title, subtitle: "\(media.filter { $0.status >= 4 }.count) sur \(media.count) dans la bibliothèque") {
                ForEach(media, id: \.presentationID) { SeerrCard(media: $0) }
            }
        }
    }

    /// Les plus récents d'abord ; sans date (annoncés), en tête aussi.
    private static func sorted(_ media: [SeerrMedia]) -> [SeerrMedia] {
        media.sorted { ($0.releaseDate ?? $0.firstAirDate ?? "9999") > ($1.releaseDate ?? $1.firstAirDate ?? "9999") }
    }

    private func load() async {
        if let person {
            let id = person.id
            async let full = try? jellyfin.item(id)
            async let movies = try? jellyfin.items(["personIds": id, "includeItemTypes": "Movie",
                                                   "sortBy": "ProductionYear,SortName", "sortOrder": "Descending"])
            async let series = try? jellyfin.items(["personIds": id, "includeItemTypes": "Series",
                                                   "sortBy": "ProductionYear,SortName", "sortOrder": "Descending"])
            if let found = await full { self.full = found }
            if let found = await movies { self.movies = found } else if !Jellyfin.fromDisk { self.movies = self.movies ?? [] }
            if let found = await series { self.series = found }
        }
        guard let seerr, let tmdb = tmdbID else { return }
        // Toujours : sa photo TMDB sert aussi à le montrer dans Suivis ; Jellyfin garde la priorité à l'écran.
        async let profile = try? seerr.person(tmdb)
        async let credits = try? seerr.credits(person: tmdb)
        if let found = await profile { self.profile = found }
        if let found = await credits { self.credits = Self.sorted(found) }
    }
}
