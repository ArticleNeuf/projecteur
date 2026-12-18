import SwiftUI

#if !os(tvOS)

/// iPad et Mac, rangés exactement comme Platine sur Mac (et comme Musique) : la recherche,
/// l'accueil et Découvrir en haut ; la bibliothèque en section ; les demandes, les
/// téléchargements, l'admin et le compte au pied. Les pages n'ont plus de boutons en haut à droite.
struct SidebarRoot: View {
    /// Les mêmes identifiants que les onglets de l'iPhone, pour les liens `projecteur://`.
    @Binding var page: String
    @Binding var homePath: NavigationPath
    @Binding var discoverPath: NavigationPath
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.seerr) private var seerr
    @Environment(Session.self) private var session
    @Environment(\.navigationAvatar) private var avatar
    @State private var isAdmin = false
    // Changer de rubrique recrée le détail. Ces valeurs restent liées à la session.
    @State private var searchText = SearchView.initialQuery
    @State private var paths: [String: NavigationPath] = [:]

    /// La colonne qui disparaît peut encore recevoir une remise à zéro de sa pile.
    private func path(_ section: String) -> Binding<NavigationPath> {
        Binding(get: { paths[section] ?? NavigationPath() }) { value in
            if page == section { paths[section] = value }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { page }, set: { if let new = $0 { page = new } })) {
                row("Rechercher", "magnifyingglass", "search")
                row("Accueil", "house", "home")
                if seerr != nil { row("Découvrir", "sparkles", "discover") }
                Section("Bibliothèque") {
                    row("Films", "film", "movies")
                    row("Séries", "tv", "shows")
                }
            }
            // La barre de Coulisse, celle de Platine : mêmes lignes, même sélection, même pied.
            .sidebarList()
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        } detail: {
            detail.id(page)
        }
        .task { isAdmin = await jellyfin.isAdmin() }
    }

    @ViewBuilder private var detail: some View {
        switch page {
        case "search": Browser(path: path("search")) { SearchView(searchText: $searchText) }
        case "discover": Browser(path: $discoverPath) { DiscoverView() }
        case "movies": Browser(path: path("movies")) { LibraryView(type: "Movie", title: "Films") }
        case "shows": Browser(path: path("shows")) { LibraryView(type: "Series", title: "Séries") }
        case "following": Browser { FollowingView() }
        // L'administration et les réglages ont déjà leur pile de navigation.
        case "admin": AdminView(showsDone: false)
        case "requests": Browser { RequestsView().navigationTitle("Demandes") }
        case "downloads": Browser { DownloadsView() }
        case "account": NavigationStack { SettingsView() }
        default: Browser(path: $homePath) { HomeView() }
        }
    }

    private func row(_ title: String, _ symbol: String, _ tag: String) -> some View {
        SidebarRow(title, systemImage: symbol).tag(tag)
    }

    /// Les suivis, les demandes, les téléchargements et l'admin, puis le compte, comme le pied de Platine.
    private var footer: some View {
        SidebarFooter(following: "following", requests: "requests", downloads: "downloads",
                      admin: isAdmin ? "admin" : nil,
                      account: session.userName.isEmpty ? "Réglages" : ([session.userName] + session.companions.map(\.userName)).joined(separator: " + "),
                      accountID: "account",
                      selected: page, select: { page = $0 }) {
            avatar.button(side: 26, together: !session.companions.isEmpty)
        }
    }
}
#endif

#if os(tvOS)
/// L'Apple TV, rangée comme JellyTV : la barre latérale sur toute la hauteur, le compte en tête
/// (il change d'utilisateur), puis les pages et la bibliothèque, dans l'ordre du Mac et de l'iPad.
struct TVRoot: View {
    @Binding var page: String
    @Binding var homePath: NavigationPath
    @Binding var discoverPath: NavigationPath
    @Environment(\.jellyfin) private var jellyfin
    @Environment(\.seerr) private var seerr
    @Environment(Session.self) private var session
    @Environment(\.navigationAvatar) private var avatar
    /// Une fois par lancement : `RootView` recrée cette vue en changeant de compte.
    @State private var choosing = !TVRoot.chosen && UserDefaults.standard.string(forKey: "debugTab") == nil

    static var chosen = false
    /// La pile de chaque onglet, gardée ici : choisir de nouveau l'onglet en cours la vide et le
    /// ramène à sa première page, comme l'app TV.
    @State private var paths: [String: NavigationPath] = [:]

    /// Qui regarde : « cbrunie », ou « cbrunie + cchouery » ensemble.
    private var header: String {
        let names = ([session.current] + session.companions.map(Optional.some)).compactMap { $0?.userName }
        return names.isEmpty ? "Profils" : names.joined(separator: " + ")
    }

    private var selection: Binding<String> {
        Binding(get: { page }) { new in
            if new == page {
                switch new {
                case "home": homePath = NavigationPath()
                case "discover": discoverPath = NavigationPath()
                default: paths[new] = NavigationPath()
                }
            }
            page = new
        }
    }

    private func path(_ tab: String) -> Binding<NavigationPath> {
        Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })
    }

    var body: some View {
        TabView(selection: selection) {
            // En tête, comme JellyTV : qui regarde. Les réglages du compte sont au pied, derrière l'engrenage.
            Tab(value: "profiles") {
                ViewingProfiles { page = "home" }
            } label: {
                avatar.tabLabel(header, together: !session.companions.isEmpty)
            }
            Tab(value: "search", role: .search) { Browser(path: path("search")) { SearchView() } }
            Tab("Accueil", systemImage: "house", value: "home") { Browser(path: $homePath) { HomeView() } }
            if seerr != nil {
                Tab("Découvrir", systemImage: "sparkles", value: "discover") { Browser(path: $discoverPath) { DiscoverView() } }
            }
            TabSection("Bibliothèque") {
                Tab("Films", systemImage: "film", value: "movies") { Browser(path: path("movies")) { LibraryView(type: "Movie", title: "Films") } }
                Tab("Séries", systemImage: "tv", value: "shows") { Browser(path: path("shows")) { LibraryView(type: "Series", title: "Séries") } }
            }
            // Le pied du Mac et de l'iPad, détaché par une section sans titre (hors d'une section, tvOS le
            // remonterait en haut). Sur tvOS 27, chaque saut de ligne du titre ajoute ~18 pt : le pied
            // descend tout en bas (Découvrir et Demandes prennent deux rangées de plus). tvOS 26 n'en
            // garde qu'une ligne, et ignore tout en-tête qui n'est pas un texte (mesuré sur Séjour).
            TabSection(String(repeating: "\n", count: seerr == nil ? 10 : 6)) {
                Tab("Suivis", systemImage: "heart", value: "following") { Browser(path: path("following")) { FollowingView() } }
                if seerr != nil {
                    Tab("Demandes", systemImage: "tray.and.arrow.down", value: "requests") { Browser(path: path("requests")) { RequestsView().navigationTitle("Demandes") } }
                }
                Tab("Réglages", systemImage: "gearshape", value: "account") { NavigationStack { SettingsView() } }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // Au lancement, comme JellyTV et l'app TV : qui regarde ?
        .fullScreenCover(isPresented: $choosing) { ViewingProfiles { choosing = false } }
    }
}
#endif
