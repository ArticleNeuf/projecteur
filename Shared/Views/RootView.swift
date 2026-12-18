import SwiftUI

extension EnvironmentValues {
    @Entry var navigationAvatar = NavigationAvatar()
}

/// Les onglets, communs à toutes les plateformes : barre latérale sur iPad et Mac,
/// barre latérale sur toute la hauteur sur Apple TV, comme JellyTV.
struct RootView: View {
    @State private var session = Session.shared

    var body: some View {
        Group {
            if session.choosing {
                ProfileStart(.watch, access: session.access, accounts: session.accounts, preferred: session.startID,
                             select: { account, gate in session.select(account, gate: gate) },
                             login: session.showLogin) { account, side in
                    AccountFace(account: account, side: side)
                }
            } else if let account = session.current, let jellyfin = session.jellyfin {
                if session.isChild {
                    ChildSpace(access: session.access, id: account.id, name: account.userName,
                               multiple: session.accounts.count > 1, switchProfile: session.lock,
                               changed: session.accessChanged) { switchProfile, manage in
                        ChildLibrary(switchProfile: switchProfile, manage: manage)
                    }
                    .environment(\.jellyfin, jellyfin)
                } else {
                    AccountNavigation(jellyfin: jellyfin, revision: session.revision)
                        .environment(\.jellyfin, jellyfin)
                        .environment(\.seerr, session.seerr)
                }
            } else {
                LoginView()
            }
        }
        .id(session.revision)
        .environment(session)
        .onChange(of: session.current.map { session.access.hasPIN($0.id) }) { session.updateShelf() }
        #if !os(tvOS)
        // Sur Apple TV, la teinte colorerait le texte des lignes, illisible sur le blanc du focus :
        // la marque y est posée là où elle sert, pas partout.
        .tint(.echoButton)
        #endif
        .preferredColorScheme(.dark)
    }
}

/// Toutes les piles, y compris les liens en attente, vivent sous l’identité de la session.
private struct AccountNavigation: View {
    let jellyfin: Jellyfin
    let revision: UUID
    @Environment(Session.self) private var session
    @State private var avatar = NavigationAvatar()
    @State private var linkTask: Task<Void, Never>?
    /// `-debugTab discover` : l'onglet de départ, pour les captures.
    @State private var tab = UserDefaults.standard.string(forKey: "debugTab") ?? "home"
    @State private var homePath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var discoverPath = NavigationPath()

    var body: some View {
        navigation
            .environment(\.navigationAvatar, avatar)
            .task(id: revision) {
                guard let url = session.current?.avatar, let image = await ImageLoader.image(url, pixels: 128),
                      !Task.isCancelled, session.revision == revision else { return }
                avatar = NavigationAvatar(image)
            }
            .onOpenURL { open($0) }
            .onDisappear { linkTask?.cancel() }
            #if !os(tvOS)
            // Ne quitter l’accueil et ses actions de dépannage que si une vidéo est disponible.
            .task {
                let server = DownloadID.serverKey(jellyfin.server)
                guard Downloads.shared.entries.contains(where: {
                    ($0.server == nil || $0.server == server) && $0.done && $0.hasFile
                }), await !jellyfin.isReachable(), !Task.isCancelled, session.revision == revision,
                    tab == "home", homePath.isEmpty else { return }
                if Metrics.wide { tab = "downloads"; return }
                homePath = NavigationPath([DownloadsRoute()])
            }
            #endif
            #if DEBUG
            #if !os(tvOS)
            .task { await DebugScroll.run() }
            #if targetEnvironment(macCatalyst)
            // `-windowSize 1440x900` : la fenêtre à la taille des captures du Mac App Store.
            .task {
                let parts = UserDefaults.standard.string(forKey: "windowSize")?.split(separator: "x").compactMap { Double($0) } ?? []
                guard parts.count == 2 else { return }
                // Au premier plan, une fois la fenêtre ouverte : une fenêtre inactive grise ses boutons sur la capture.
                try? await Task.sleep(for: .seconds(4))
                let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject
                app?.perform(NSSelectorFromString("activateIgnoringOtherApps:"), with: true)
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                    scene.sizeRestrictions?.minimumSize = CGSize(width: parts[0], height: parts[1])
                    scene.sizeRestrictions?.maximumSize = CGSize(width: parts[0], height: parts[1])
                }
            }
            #endif
            // `-debugLibrary Movie` (ou `Series`) : la page Films ou Séries de la bibliothèque.
            .task {
                if let type = UserDefaults.standard.string(forKey: "debugLibrary") {
                    if Metrics.wide { tab = type == "Movie" ? "movies" : "shows"; return }
                    tab = "library"
                    libraryPath = NavigationPath([LibraryRoute(type: type)])
                }
            }
            #endif
            // `-debugOpenLatest Movie` (ou `Series`) : la fiche du dernier ajouté ;
            // `-debugOpenTrending YES` : celle de la première tendance de Seerr.
            .task {
                if let type = UserDefaults.standard.string(forKey: "debugOpenLatest"),
                   let latest = try? await jellyfin.items(["includeItemTypes": type, "sortBy": "DateCreated",
                                                           "sortOrder": "Descending", "limit": "1"]).first {
                    tab = "home"
                    homePath.append(latest)
                }
                // `-debugOpenItem <id>` : la fiche d'un élément donné.
                if let id = UserDefaults.standard.string(forKey: "debugOpenItem"), let item = try? await jellyfin.item(id) {
                    tab = "home"
                    homePath.append(item)
                    // `-debugPlay YES` : et la lecture tout de suite.
                    if UserDefaults.standard.bool(forKey: "debugPlay") {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled, session.revision == revision else { return }
                        PlayerController.play(item, with: jellyfin, fromStart: true)
                    }
                }
                // `-debugOpenPerson YES` : le premier acteur du dernier film ajouté.
                if UserDefaults.standard.bool(forKey: "debugOpenPerson"),
                   let latest = try? await jellyfin.items(["includeItemTypes": "Movie", "sortBy": "DateCreated",
                                                           "sortOrder": "Descending", "limit": "1"]).first,
                   let actor = try? await jellyfin.item(latest.id).people?.first(where: { $0.type == "Actor" }) {
                    tab = "home"
                    homePath.append(Item(id: actor.id, name: actor.name, type: "Person"))
                }
                // `-debugOpenTMDB tv/90228` : la fiche d'un titre du catalogue.
                if let path = UserDefaults.standard.string(forKey: "debugOpenTMDB")?.split(separator: "/"), path.count == 2,
                   let id = Int(path[1]), let media = Seerr.media(kind: String(path[0]), id: id) {
                    tab = "discover"
                    discoverPath.append(media)
                }
                // `-debugOpenStudio 41077` : la fiche d'un studio, par son identifiant TMDB.
                let studio = UserDefaults.standard.integer(forKey: "debugOpenStudio")
                if studio > 0 {
                    tab = "discover"
                    discoverPath.append(StudioRoute(id: studio, name: ""))
                }
                // `-debugOpenTMDBPerson 6193` : une personne du catalogue, par son identifiant TMDB.
                let tmdbPerson = UserDefaults.standard.integer(forKey: "debugOpenTMDBPerson")
                if tmdbPerson > 0 {
                    tab = "discover"
                    discoverPath.append(PersonRoute(tmdb: tmdbPerson, name: ""))
                }
                // `-debugRequests YES` : mes demandes Seerr.
                if UserDefaults.standard.bool(forKey: "debugRequests") {
                    tab = "discover"
                    discoverPath.append(RequestsRoute())
                }
                if UserDefaults.standard.bool(forKey: "debugOpenTrending"),
                   let first = try? await session.seerr?.discover("trending").media.first {
                    tab = "discover"
                    discoverPath.append(first)
                }
            }
            // `-openURL projecteur://…` : un lien au lancement, sans la confirmation du simulateur.
            .task { if let link = UserDefaults.standard.string(forKey: "openURL").flatMap(URL.init(string:)) { open(link) } }
            .task {
                if let password = UserDefaults.standard.string(forKey: "debugSeerrPassword") {
                    if let current = session.current { try? await session.connectSeerr(current, password: password) }
                }
            }
            #if !os(tvOS)
            .task {
                if let id = UserDefaults.standard.string(forKey: "debugDownload"), let item = try? await jellyfin.item(id) {
                    await Downloads.shared.start(item, with: jellyfin)
                }
            }
            #endif
            #endif
    }

    /// Les onglets sur iPhone ; la barre latérale sur iPad, Mac et Apple TV.
    @ViewBuilder private var navigation: some View {
        #if !os(tvOS)
        if Metrics.wide {
            SidebarRoot(page: $tab, homePath: $homePath, discoverPath: $discoverPath)
        } else {
            tabs
        }
        #else
        TVRoot(page: $tab, homePath: $homePath, discoverPath: $discoverPath)
        #endif
    }

    #if !os(tvOS)
    /// L'iPhone.
    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Accueil", systemImage: "house", value: "home") { Browser(path: $homePath) { HomeView() } }
            if session.seerr != nil {
                Tab("Découvrir", systemImage: "sparkles", value: "discover") { Browser(path: $discoverPath) { DiscoverView() } }
            }
            // Les téléchargements sont dans la bibliothèque : cinq onglets au plus sur iPhone.
            Tab("Bibliothèque", systemImage: "square.stack", value: "library") { Browser(path: $libraryPath) { LibraryHome() } }
            Tab(value: "search", role: .search) { Browser { SearchView() } }
        }
        .tabViewStyle(.sidebarAdaptable)
        // Une vidéo en PiP : la mini-barre dans la navigation, comme le mini-lecteur de Platine.
        .modifier(MiniPlayerAccessory())
    }
    #endif

    private func open(_ url: URL) {
        guard let destination = ShelfDestination(url: url) else { return }
        linkTask?.cancel()
        linkTask = Task {
            guard let item = try? await jellyfin.item(destination.id),
                  !Task.isCancelled, session.revision == revision else { return }
            switch destination.action {
            case .play:
                PlayerController.play(item, with: jellyfin)
            case .item:
                tab = "home"
                homePath.append(item)
            }
        }
    }
}
