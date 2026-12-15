import SwiftUI

struct LoginView: View {
    @Environment(Session.self) private var session
    @State private var username = ""
    @State private var password = ""
    @State private var code: String?
    @State private var busy = false
    @State private var error: String?
    @State private var quickConnect: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var session = session
        GeometryReader { geometry in
            // Sur iPad, Mac et Apple TV, le formulaire garde une largeur de téléphone.
            let side = min(geometry.size.width, 560) * 1.25
            ScrollView {
                LoginForm("Projecteur", subtitle: "Ton projecteur pour Jellyfin", button: "Lancer la séance",
                          busy: busy, showsProgress: code == nil, error: error, submit: signIn) {
                    // En ajoutant un compte, les serveurs sont déjà définis dans les réglages.
                    if session.current == nil {
                        LoginField(.server) {
                            TextField("Serveur (http://192.168.1.10:8096)", text: $session.server)
                        }
                    }
                    LoginField(.username) { TextField("Utilisateur", text: $username) }
                    LoginField(.password) {
                        SecureField("Mot de passe", text: $password).onSubmit(signIn)
                    }
                } footer: {
                    if let code {
                        VStack(spacing: 6) {
                            Text("Dans Jellyfin, ouvrez Réglages › Quick Connect et saisissez")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Text(code).font(.display(44, relativeTo: .largeTitle)).tracking(6).foregroundStyle(Color.brand)
                            Button("Annuler") { quickConnect?.cancel() }.font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.top, 6)
                    } else {
                        Button("Quick Connect", systemImage: "qrcode") {
                            quickConnect = Task { await runAsync { try await session.quickConnect { code = $0 } }; code = nil }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .disabled(busy)
                    }
                }
                .frame(maxWidth: 560)
                // Le titre tombe dans le faisceau, comme le triangle de l'icône.
                .padding(.top, side * 0.5)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
            #if !os(tvOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [.base300, .base100], startPoint: .topTrailing, endPoint: .bottomLeading)
                ProjectorBeam().allowsHitTesting(false)
            }
            .ignoresSafeArea()
        }
        .onDisappear { quickConnect?.cancel() }
        // Ajouté depuis les réglages : la feuille se ferme une fois connecté.
        .onChange(of: session.current) { dismiss() }
    }

    private func signIn() {
        guard !username.isEmpty, !busy else { return }
        run { try await session.login(username: username, password: password) }
    }

    private func run(_ action: @escaping () async throws -> Void) { Task { await runAsync(action) } }

    private func runAsync(_ action: () async throws -> Void) async {
        busy = true
        error = nil
        do { try await action() } catch is CancellationError {} catch { self.error = error.localizedDescription }
        busy = false
    }
}

/// Les comptes et les serveurs. Les identifiants d'un compte valent pour Jellyfin et pour Seerr :
/// un compte ne se règle pas, il s'utilise ou se déconnecte. Les adresses, elles, sont communes.
struct SettingsView: View {
    @Environment(Session.self) private var session
    @State private var adding = false
    @State private var chosen: Account?
    @State private var seerrFor: Account?
    @State private var password = ""
    @State private var error: String?
    /// « Regarder ensemble » : cocher les profils qui regardent avec le compte en cours.
    @State private var together = Session.shared.companions.isEmpty == false

    var body: some View {
        SettingsPage {
            #if os(tvOS)
            ServersSection()
            accounts
            #else
            cards
            #endif
        }
        .confirmationDialog(chosen?.userName ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                            titleVisibility: .visible, presenting: chosen) { account in
            if account != session.current { Button("Utiliser ce compte") { session.use(account) } }
            // Un compte d'avant les serveurs communs : sa connexion Seerr se rattrape ici.
            if !session.hasSeerr(account), session.hasSeerrServer {
                Button("Connecter Seerr") { password = ""; seerrFor = account }
            }
            Button("Se déconnecter", role: .destructive) { Task { await session.remove(account) } }
        }
        .alert("Seerr pour \(seerrFor?.userName ?? "")", isPresented: Binding(get: { seerrFor != nil }, set: { if !$0 { seerrFor = nil } })) {
            SecureField("Mot de passe Jellyfin", text: $password)
            Button("Connecter") {
                guard let account = seerrFor else { return }
                Task {
                    do { try await session.connectSeerr(account, password: password) }
                    catch { self.error = error.localizedDescription }
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Son mot de passe Jellyfin, une seule fois.")
        }
        .alert("Seerr", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
        #if os(tvOS)
        // Une feuille de tvOS prend la taille de son contenu : le formulaire, sans taille propre, s'y écrase.
        .fullScreenCover(isPresented: $adding) { LoginView() }
        #else
        .sheet(isPresented: $adding) { LoginView() }
        #endif
        #if DEBUG
        // `-debugAddAccount YES` : la feuille d'ajout de compte, pour les captures.
        .task { if UserDefaults.standard.bool(forKey: "debugAddAccount") { adding = true } }
        #endif
    }

    #if !os(tvOS)
    // MARK: iPhone, iPad et Mac : des cartes, comme les Réglages du Mac

    @ViewBuilder private var cards: some View {
        SettingsCard("Qui regarde ?", footer: together
                ? "Cochez les profils qui regardent avec \(session.current?.userName ?? "vous") : la progression et le « vu » iront à chacun, le temps de la séance."
                : "Un profil, sa bibliothèque et ses demandes.") { profiles }
        SettingsCard("Comptes") { accountRows }
        SettingsCard("Serveurs", footer: "Les mêmes pour tous les comptes : un compte ajouté donne une seule fois son identifiant et son mot de passe, valables pour les deux.") {
            servers
        }
    }

    private func watching(_ account: Account) -> Bool { account == session.current || session.companions.contains(account) }

    /// Les profils en médaillons : un clic change de profil ; ensemble, il coche ou décoche.
    private var profiles: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProfileStrip { side in
                ForEach(session.accounts) { account in
                    Button { pick(account) } label: {
                        ProfileBubble(name: account.userName, current: watching(account), side: side) {
                            AccountFace(account: account, side: side)
                        }
                        .overlay(alignment: .topTrailing) {
                            if together {
                                Image(systemName: watching(account) ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(watching(account) ? Color.brandContent : .white.opacity(0.8), Color.brand)
                                    .background(Circle().fill(Color.base100).padding(2))
                            }
                        }
                    }
                    .buttonStyle(.plain).pointer()
                    .clickDisabled(together && account == session.current)
                }
            }
            Divider().padding(.leading, 16)
            // Toujours là, pour qu'on le trouve ; grisé tant qu'il n'y a qu'un compte avec qui regarder.
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Regarder ensemble", systemImage: "person.2.fill")
                    if session.accounts.count < 2 {
                        Text("Ajoutez le compte de la personne avec qui vous regardez.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                // Un interrupteur au bord droit, aussi sur Mac (Catalyst en ferait une case à cocher à gauche).
                Toggle("Regarder ensemble", isOn: Binding(get: { together }, set: { on in
                    together = on
                    if !on { session.companions = [] }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            .clickDisabled(session.accounts.count < 2)
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private func pick(_ account: Account) {
        if together {
            guard account != session.current else { return }
            if let index = session.companions.firstIndex(of: account) { session.companions.remove(at: index) } else { session.companions.append(account) }
        } else if account != session.current {
            session.use(account)
        }
    }

    /// Une ligne par compte et son menu ; « Ajouter un compte » au bout.
    private var accountRows: some View {
        VStack(spacing: 0) {
            ForEach(session.accounts) { account in
                AccountRow(account.userName, subtitle: session.hasSeerr(account) ? "Jellyfin et Seerr" : "Jellyfin",
                           current: account == session.current ? "Profil en cours" : nil, showsDivider: true) { side in
                    AccountFace(account: account, side: side)
                } actions: {
                    if account != session.current { Button("Utiliser ce compte", systemImage: "person.crop.circle") { session.use(account) } }
                    if !session.hasSeerr(account), session.hasSeerrServer {
                        Button("Connecter Seerr", systemImage: "link") { password = ""; seerrFor = account }
                    }
                    Button("Se déconnecter", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        Task { await session.remove(account) }
                    }
                }
            }
            Button { adding = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus").font(.headline).foregroundStyle(Color.brand)
                        .frame(width: 40, height: 40).background(Color.white.opacity(0.08), in: .circle)
                    Text("Ajouter un compte")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain).pointer()
        }
    }

    private var servers: some View {
        @Bindable var session = session
        return VStack(spacing: 0) {
            ServerField("Jellyfin", prompt: "http://192.168.1.10:8096", text: $session.server)
            Divider().padding(.leading, 16)
            ServerField("Seerr", prompt: "http://192.168.1.10:5055", text: $session.seerrServer)
        }
    }
    #else

    /// Les comptes en médaillons, comme « Qui regarde ? » ; « Seerr » sous ceux qui y sont connectés.
    private var accounts: some View {
        VStack(alignment: .leading, spacing: 10) {
            FilterTitle("Comptes")
            ProfileStrip { side in
                ForEach(session.accounts) { account in
                    Button { chosen = account } label: {
                        ProfileBubble(name: account.userName, caption: session.hasSeerr(account) ? "Seerr" : nil,
                                      current: account == session.current, side: side) { AccountFace(account: account, side: side) }
                    }
                    .buttonStyle(.bubble)
                }
                Button { adding = true } label: { ProfileBubble(name: "Ajouter", symbol: "plus", side: side) }
                    .buttonStyle(.bubble)
                    .accessibilityLabel("Ajouter un compte")
            }
        }
    }
    #endif
}

#if os(tvOS)
/// Les adresses des serveurs, les mêmes pour tous les comptes : chacun nommé, dans sa ligne.
struct ServersSection: View {
    @Environment(Session.self) private var session

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 14) {
            FilterTitle("Serveurs")
            ServerField("Jellyfin", prompt: "http://192.168.1.10:8096", text: $session.server)
            ServerField("Jellyseerr / Overseerr", prompt: "http://192.168.1.10:5055", text: $session.seerrServer)
            Text("Les mêmes pour tous les comptes : un compte ajouté donne une seule fois son identifiant et son mot de passe, valables pour les deux.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
#endif

extension Account {
    /// La photo Jellyfin du compte.
    var avatar: URL? {
        guard let server = URL(string: server) else { return nil }
        var components = URLComponents(url: server.appending(path: "UserImage"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "userId", value: userId)]
        return components?.url
    }
}


/// Le faisceau de l'icône : un halo de lumière chaude qui part du coin haut gauche et traverse
/// l'écran. Il vacille un peu, comme une lampe de projection ; immobile avec « Réduire les animations ».
struct ProjectorBeam: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            // Deux sinus de périodes sans rapport : un vacillement qui ne se répète pas à l'œil.
            let flicker = reduceMotion ? 1 : 0.9 + 0.05 * sin(time * 23) + 0.05 * sin(time * 7.3)
            Canvas { context, size in
                let reach = max(size.width, size.height * 0.7)
                let lens = CGPoint(x: size.width * 0.02, y: size.height * 0.02)
                var cone = Path()
                cone.move(to: lens)
                cone.addLine(to: CGPoint(x: lens.x + reach * 1.1, y: lens.y + reach * 0.35))
                cone.addLine(to: CGPoint(x: lens.x + reach * 0.45, y: lens.y + reach * 1.05))
                cone.closeSubpath()
                context.fill(cone, with: .radialGradient(
                    Gradient(colors: [Color.brand.opacity(0.75), Color.brand.opacity(0.3), Color.brand.opacity(0.06), .clear]),
                    center: lens, startRadius: 0, endRadius: reach * 1.05))
                // La lentille : un point blanc qui bave dans le chaud.
                let glow = reach * 0.14
                context.fill(Path(ellipseIn: CGRect(x: lens.x - glow, y: lens.y - glow, width: glow * 2, height: glow * 2)),
                             with: .radialGradient(Gradient(colors: [.white.opacity(0.9), Color.brand.opacity(0.5), .clear]),
                                                   center: lens, startRadius: 0, endRadius: glow))
            }
            .blur(radius: 10)
            .opacity(flicker)
        }
    }
}

/// La photo d'un compte dans son médaillon de Coulisse, ou son initiale.
struct AccountFace: View {
    let account: Account
    var side: CGFloat = 180

    var body: some View {
        LogoImage(url: account.avatar, maxPixels: 300) {
            ProfileInitials(name: account.userName, side: side)
        }
        .scaledToFill()
    }
}
