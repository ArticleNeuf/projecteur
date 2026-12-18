import SwiftUI

struct LoginView: View {
    @Environment(Session.self) private var session
    @State private var gate = ProfileGate()
    @State private var username = ""
    @State private var password = ""
    @State private var code: String?
    @State private var busy = false
    @State private var error: String?
    @State private var quickConnect: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    private enum Field { case server, username, password }
    @FocusState private var focus: Field?

    private var name: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasServer: Bool {
        !["", "http://", "https://"].contains(session.server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    var body: some View {
        @Bindable var session = session
        ScrollView {
            LoginForm("Projecteur", brand: .projecteur, subtitle: "Connexion à votre serveur Jellyfin", button: "Se connecter",
                      busy: busy, canSubmit: hasServer && !name.isEmpty, showsProgress: code == nil, error: error, submit: signIn) {
                // En ajoutant un compte, les serveurs sont déjà définis dans les réglages.
                if session.current == nil {
                    LoginField(.server) {
                        TextField("Adresse du serveur", text: $session.server, prompt: prompt("Adresse du serveur"))
                            .focused($focus, equals: .server)
                            .submitLabel(.next).onSubmit { focus = .username }
                            .onChange(of: session.server) { error = nil }
                    }
                }
                LoginField(.username) {
                    TextField("Nom d’utilisateur", text: $username, prompt: prompt("Nom d’utilisateur"))
                        .focused($focus, equals: .username)
                        .submitLabel(.next).onSubmit { focus = .password }
                }
                LoginField(.password) {
                    SecureField("Mot de passe", text: $password, prompt: prompt("Mot de passe"))
                        .focused($focus, equals: .password)
                        .submitLabel(.go).onSubmit(signIn)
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
                    VStack(spacing: 12) {
                        Button {
                            guard hasServer else { return askForServer() }
                            quickConnect = Task { await runAsync { try await session.quickConnect { code = $0 } }; code = nil }
                        } label: {
                            Label("Quick Connect", systemImage: "qrcode").frame(minHeight: 44).contentShape(.rect)
                        }
                        if session.current == nil, !session.accounts.isEmpty {
                            SavedProfileButton(session.accounts) { account in
                                session.select(account, gate: gate)
                            }
                        } else if session.current == nil {
                            Button {
                                focus = nil
                                session.server = "demo"
                                run { try await session.login(username: "demo", password: "") }
                            } label: {
                                Label("Essayer la démo", systemImage: "play.circle").frame(minHeight: 44).contentShape(.rect)
                            }
                            .opacity(hasServer ? 0 : 1)
                            .disabled(hasServer)
                            .accessibilityHidden(hasServer)
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .glassLabel()
                    .disabled(busy)
                }
            }
            #if os(tvOS)
            .frame(maxWidth: 748)
            #else
            .frame(maxWidth: 560)
            #endif
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        #if !os(tvOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .scrollBounceBehavior(.basedOnSize)
        .background { EchoBackdrop(login: true).ignoresSafeArea() }
        .profilePrompts(gate)
        .onAppear {
            if session.current == nil, session.server == "http://" { session.server = "" }
        }
        .onDisappear { quickConnect?.cancel() }
        // Ajouté depuis les réglages : la feuille se ferme une fois connecté.
        .onChange(of: session.current) { dismiss() }
    }

    private func prompt(_ title: String) -> Text? {
        #if os(tvOS)
        // Le fond change au focus, laisser tvOS choisir la couleur.
        nil
        #else
        Text(title).foregroundColor(.white.opacity(0.74))
        #endif
    }

    private func signIn() {
        guard !busy else { return }
        guard hasServer else { return askForServer() }
        guard !name.isEmpty else { focus = .username; return }
        focus = nil
        run { try await session.login(username: name, password: password) }
    }

    private func askForServer() {
        error = "Indiquez l’adresse complète de Jellyfin, par exemple http://192.168.1.10:8096."
        if session.current == nil { focus = .server }
    }

    private func run(_ action: @escaping () async throws -> Void) { Task { await runAsync(action) } }

    private func runAsync(_ action: () async throws -> Void) async {
        busy = true
        error = nil
        do { try await action() }
        catch is CancellationError {}
        catch let failure as URLError where failure.code == .badURL { askForServer() }
        catch { self.error = error.localizedDescription }
        busy = false
    }
}

/// Les réglages d’accès sont propres au profil. Les adresses des serveurs sont communes.
struct SettingsView: View {
    @Environment(Session.self) private var session
    @State private var gate = ProfileGate()
    @State private var adding = false
    @State private var chosen: Account?
    @State private var seerrFor: Account?
    @State private var password = ""
    @State private var error: String?

    var body: some View {
        SettingsPage {
            #if os(tvOS)
            controls
            ServersSection()
            accounts
            EchoWordmark(.projecteur, size: 32)
                .frame(maxWidth: .infinity)
            #else
            cards
            EchoWordmark(.projecteur, size: 20)
                .frame(maxWidth: .infinity)
            #endif
        }
        .profilePrompts(gate)
        .confirmationDialog(chosen?.userName ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                            titleVisibility: .visible, presenting: chosen) { account in
            if account != session.current { Button("Utiliser ce compte") { session.select(account, gate: gate) } }
            // Un compte d'avant les serveurs communs : sa connexion Seerr se rattrape ici.
            if canConnectSeerr(account) {
                Button("Connecter Seerr") { password = ""; seerrFor = account }
            }
            Button("Se déconnecter", role: .destructive) { session.remove(account, gate: gate) }
        }
        .alert("Seerr pour \(seerrFor?.userName ?? "")", isPresented: Binding(get: { seerrFor != nil }, set: { if !$0 { seerrFor = nil } })) {
            SecureField("Mot de passe Jellyfin", text: $password)
            Button("Connecter") {
                guard let account = seerrFor, canConnectSeerr(account) else { return }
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

    @ViewBuilder private var controls: some View {
        if let account = session.current {
            ProfileControls(access: session.access, id: account.id, name: account.userName,
                            multiple: session.accounts.count > 1, lock: session.lock, changed: session.accessChanged)
        }
    }

    private func addAccount() {
        gate.authorize(session.access, parent: true) { adding = true }
    }

    private func canUseSeerr(_ account: Account) -> Bool {
        !session.access.isChild(account.id) && (account == session.current || !session.access.needsPIN(account.id))
    }

    private func canConnectSeerr(_ account: Account) -> Bool {
        canUseSeerr(account) && session.hasSeerrServer && !session.hasSeerr(account)
    }

    #if !os(tvOS)
    // MARK: iPhone, iPad et Mac : des cartes, comme les Réglages du Mac

    @ViewBuilder private var cards: some View {
        if session.accounts.count > 1 { ViewingProfiles() }
        controls
        SettingsCard("Comptes") { accountRows }
        SettingsCard("Serveurs", footer: "Les mêmes pour tous les comptes : un compte ajouté donne une seule fois son identifiant et son mot de passe, valables pour les deux.") {
            servers
        }
    }

    /// Une ligne par compte et son menu ; « Ajouter un compte » au bout.
    private var accountRows: some View {
        VStack(spacing: 0) {
            ForEach(session.accounts) { account in
                AccountRow(account.userName, subtitle: canUseSeerr(account) && session.hasSeerr(account) ? "Jellyfin et Seerr" : "Jellyfin",
                           current: account == session.current ? "Profil en cours" : nil, showsDivider: true) { side in
                    AccountFace(account: account, side: side)
                } actions: {
                    if account != session.current {
                        Button("Utiliser ce compte", systemImage: "person.crop.circle") { session.select(account, gate: gate) }
                    }
                    if canConnectSeerr(account) {
                        Button("Connecter Seerr", systemImage: "link") { password = ""; seerrFor = account }
                    }
                    Button("Se déconnecter", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        session.remove(account, gate: gate)
                    }
                }
            }
            Button { addAccount() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "plus").font(.headline).foregroundStyle(Color.echoButton)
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
                        ProfileBubble(name: account.userName, caption: canUseSeerr(account) && session.hasSeerr(account) ? "Seerr" : nil,
                                      current: account == session.current, side: side) { AccountFace(account: account, side: side) }
                    }
                    .buttonStyle(.bubble)
                }
                Button { addAccount() } label: { ProfileBubble(name: "Ajouter", symbol: "plus", side: side) }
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

struct ViewingProfiles: View {
    @Environment(Session.self) private var session
    @State private var gate = ProfileGate()
    var done: (() -> Void)?

    var body: some View {
        ProfilePage(.watch, access: session.access, accounts: session.accounts, current: session.current, companions: session.companions,
                    select: { lead, others in
            session.select(lead, companions: others, gate: gate, done: done)
        }) { account, side in
            AccountFace(account: account, side: side)
        }
        .profilePrompts(gate)
    }
}

extension Account: @MainActor PlaybackProfile {
    var profileName: String { userName }

    /// La photo Jellyfin du compte.
    var avatar: URL? {
        guard let server = URL(string: server) else { return nil }
        if Demo.isDemo(server) { return userId == "demo2" ? Demo.image("bbb", "Primary") : nil }
        var components = URLComponents(url: server.appending(path: "UserImage"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "userId", value: userId)]
        return components?.url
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
