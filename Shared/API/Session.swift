import Coulisse
import Foundation
import Observation
import Security
import SwiftUI

/// Les comptes connus et celui en cours. Le compte courant est aussi publié dans le groupe
/// d'apps, pour le Top Shelf de l'Apple TV.
@Observable
final class Session {
    static let shared = Session()
    static let group = ShelfAccount.group
    static let groupDefaults = UserDefaults(suiteName: group)

    let access = ProfileAccess()
    private(set) var choosing = false
    private(set) var startID: String?
    var isChild: Bool { current.map { access.isChild($0.id) } ?? false }

    func select(_ account: Account, companions others: [Account] = [], gate: ProfileGate, done: (() -> Void)? = nil) {
        let start = revision
        gate.select(account, companions: others, among: accounts, current: current, active: companions, access: access) { [weak self] group in
            guard let self, revision == start, accounts.contains(account) else { return }
            if current != account { open(account) }
            guard current == account else { showLogin(); return }
            setCompanions(group)
            done?()
        }
    }

    /// Une préférence accélère la sélection, elle n’accorde aucun droit.
    private func start() {
        let connected = accounts.filter { token(for: $0) != nil }
        guard !connected.isEmpty else { return }
        let preferred = access.preferred(among: accounts.map(\.id))
        let id = connected.count == 1 ? connected.first?.id : preferred
        if let account = connected.first(where: { $0.id == id }) {
            use(account)
        } else {
            choosing = true
        }
    }

    private func use(_ account: Account) {
        if access.needsPIN(account.id) {
            lock()
            startID = account.id
        } else {
            open(account)
        }
    }

    func lock() {
        showLogin()
        choosing = !accounts.isEmpty
        if let only = accounts.first, accounts.count == 1, access.needsPIN(only.id) {
            startID = only.id
        }
    }

    func accessChanged() {
        guard let current else { return }
        open(current)
    }

    func showLogin() {
        choosing = false
        startID = nil
        if current != nil {
            PlayerController.stopForProfileChange()
            current = nil
            jellyfin = nil
            seerr = nil
            changeCache(ProfileCache())
            UserDefaults.standard.removeObject(forKey: "currentAccount")
        }
        updateShelf()
    }

    func updateShelf() {
        guard let current, !isChild, !access.needsPIN(current.id) else {
            Self.groupDefaults?.removeObject(forKey: ShelfAccount.key)
            return
        }
        let shelf = ShelfAccount(server: current.server, userId: current.userId, account: current.id)
        Self.groupDefaults?.set(shelf.dictionary, forKey: ShelfAccount.key)
    }

    private(set) var accounts: [Account] = []
    private(set) var revision = UUID()
    private(set) var cache = ProfileCache()
    var searchHistoryKey: String { cache.preferenceKey("searchHistory") }

    private func changeCache(_ profile: ProfileCache) {
        cache.invalidate()
        for other in companionClients { other.jellyfin.cache.invalidate() }
        companionClients = []
        cache = profile
        revision = profile.revision
    }

    private(set) var current: Account?
    private(set) var jellyfin: Jellyfin?
    private(set) var seerr: Seerr? {
        willSet { seerr?.cache.invalidate() }
    }

    /// La sélection reste active le temps de la séance, sans être sauvegardée.
    /// Chaque profil garde son propre client jusqu'à son retrait du groupe.
    private(set) var companionClients: [(account: Account, jellyfin: Jellyfin)] = []
    var companions: [Account] { companionClients.map(\.account) }

    private func setCompanions(_ selection: [Account]) {
        guard let current, let server = jellyfin?.server else { return }
        let next = Account.deduplicated(selection).filter {
            $0.server == current.server && $0 != current && accounts.contains($0)
        }
        let previous = companionClients
        for other in previous where !next.contains(other.account) {
            other.jellyfin.cache.invalidate()
        }
        companionClients = next.compactMap { account in
            if let existing = previous.first(where: { $0.account == account }) { return existing }
            guard let token = token(for: account) else { return nil }
            let cache = ProfileCache(server: server, account: account.id)
            return (account, Jellyfin(server: server, token: token, userId: account.userId,
                                      cache: cache, isCompanion: true))
        }
    }

    /// Les serveurs, les mêmes pour tous les comptes (Comptes › Serveurs).
    var server = UserDefaults.standard.string(forKey: "server") ?? "" {
        didSet { UserDefaults.standard.set(server, forKey: "server") }
    }
    var seerrServer = UserDefaults.standard.string(forKey: "seerr") ?? "http://" {
        didSet {
            UserDefaults.standard.set(seerrServer, forKey: "seerr")
            if seerr?.server != seerrURL { restoreSeerr() }
        }
    }

    var userName: String { current?.userName ?? "" }

    init() {
        // L'ancien historique ne porte aucune identité de compte.
        UserDefaults.standard.removeObject(forKey: "searchHistory")
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "jellyfin"))
        }
        if let data = UserDefaults.standard.data(forKey: "accounts"),
           let saved = try? JSONDecoder().decode([Account].self, from: data) {
            accounts = Account.deduplicated(saved)
            if accounts.count != saved.count { saveAccounts() }
        }
        migrateSeerr()
        #if DEBUG
        // Pour le simulateur (non signé, sans trousseau) : `-debugToken … -userId … -userName … -server …`.
        if let token = UserDefaults.standard.string(forKey: "debugToken"),
           let user = UserDefaults.standard.string(forKey: "userId") {
            let account = Account(server: server, userId: user, userName: UserDefaults.standard.string(forKey: "userName") ?? "")
            if !accounts.contains(account) { accounts.append(account) }
            debugTokens[account.id] = token
            // `-debugCompanion Léa` : « Ensemble » avec un second compte de démo (userId demo2).
            if server == Demo.server.absoluteString, let name = UserDefaults.standard.string(forKey: "debugCompanion") {
                let guest = Account(server: server, userId: "demo2", userName: name)
                if !accounts.contains(guest) { accounts.append(guest) }
                debugTokens[guest.id] = "demo2"
                if !access.needsPIN(account.id), !access.isChild(account.id),
                   !access.needsPIN(guest.id), !access.isChild(guest.id), access.defaultID == nil {
                    open(account)
                    setCompanions([guest])
                }
            }
        }
        #endif
        if current == nil { start() }
        updateShelf()
    }

    #if DEBUG
    private var debugTokens: [String: String] = [:]
    #endif

    private func token(for account: Account) -> String? {
        #if DEBUG
        if let token = debugTokens[account.id] { return token }
        #endif
        return Keychain.token(for: account.id)
    }

    private func open(_ account: Account) {
        guard let url = URL(string: account.server), let token = token(for: account) else { return }
        if current != nil { PlayerController.stopForProfileChange() }
        choosing = false
        startID = nil
        changeCache(ProfileCache(server: url, account: account.id))
        current = account
        jellyfin = Jellyfin(server: url, token: token, userId: account.userId, cache: cache)
        UserDefaults.standard.set(account.id, forKey: "currentAccount")
        updateShelf()
        restoreSeerr()
    }

    private func serverURL() throws -> URL {
        var text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if text.lowercased() == "demo" { return Demo.server }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), !host.isEmpty else { throw URLError(.badURL) }
        return url
    }

    func login(username: String, password: String) async throws {
        let url = try serverURL()
        let start = revision
        let auth = try await Jellyfin(server: url).authenticate(username: username, password: password)
        guard start == revision, !Task.isCancelled else { throw CancellationError() }
        add(url, auth)
        guard current != nil, !isChild, !Demo.isDemo(url) else { return }
        let active = revision
        await seerrFromServer()
        guard active == revision, !Task.isCancelled else { return }
        // Les mêmes identifiants pour Seerr, s'il est renseigné : une seule saisie pour les deux.
        if let current, seerrURL != nil { try? await connectSeerr(current, password: password) }
    }

    /// Affiche le code via `show`, attend que l'utilisateur l'approuve depuis un autre appareil.
    func quickConnect(show: (String) -> Void) async throws {
        let url = try serverURL()
        let initial = revision
        let client = Jellyfin(server: url)
        let start = try await client.quickConnectInitiate()
        guard initial == revision, !Task.isCancelled else { throw CancellationError() }
        show(start.code)
        while try await !client.quickConnectState(start.secret).authenticated {
            guard initial == revision else { throw CancellationError() }
            try await Task.sleep(for: .seconds(2))
        }
        let auth = try await client.quickConnectAuthenticate(start.secret)
        guard initial == revision, !Task.isCancelled else { throw CancellationError() }
        add(url, auth)
        await seerrFromServer()
    }

    /// Sans adresse Seerr saisie, celle que le serveur annonce (plugin JellyTV). Jamais imposée : une
    /// adresse déjà réglée est gardée, et on peut toujours la changer dans Réglages › Serveurs.
    private func seerrFromServer() async {
        let initial = revision
        guard !isChild, seerrURL == nil, let found = await jellyfin?.seerrFromServer(),
              revision == initial, seerrURL == nil, !Task.isCancelled else { return }
        seerrServer = found
    }

    private func add(_ url: URL, _ auth: AuthResult) {
        UserDefaults.standard.set(url.absoluteString, forKey: "server")
        let account = Account(server: url.absoluteString, userId: auth.user.id, userName: auth.user.name)
        Keychain.set(auth.accessToken, for: account.id)
        if let index = accounts.firstIndex(of: account) { accounts[index] = account }
        else { accounts.append(account) }
        saveAccounts()
        #if DEBUG
        debugTokens[account.id] = nil
        #endif
        use(account)
    }

    /// Hors ligne, laisser saisir une autre adresse même si d’autres profils sont enregistrés.
    func logoutToLogin() {
        guard let current else { return }
        forget(current)
    }

    func remove(_ account: Account, gate: ProfileGate) {
        let start = revision
        gate.authorize(access, profiles: [(account.id, account.profileName)], parent: access.isChild(account.id)) { [weak self] in
            guard let self, revision == start, accounts.contains(account) else { return }
            access.forget(account.id)
            forget(account)
            if current == nil { self.start() } else { updateShelf() }
        }
    }

    private func forget(_ account: Account) {
        if account == current {
            // Le cache du profil va être invalidé. La révocation utilise un client éphémère
            // avec l’ancien jeton et sa réponse ne touche jamais à la nouvelle session.
            if let jellyfin {
                let old = Jellyfin(server: jellyfin.server, token: jellyfin.token, userId: jellyfin.userId)
                Task { _ = try? await old.data("POST", "Sessions/Logout") }
            }
            showLogin()
        }
        if companions.contains(account) { setCompanions(companions.filter { $0 != account }) }
        #if DEBUG
        debugTokens[account.id] = nil
        #endif
        if let url = URL(string: account.server) {
            let profile = ProfileCache(server: url, account: account.id)
            UserDefaults.standard.removeObject(forKey: profile.preferenceKey("searchHistory"))
            profile.remove()
        }
        Keychain.set(nil, for: account.id)
        Keychain.set(nil, for: Self.seerrKey(account.id))
        UserDefaults.standard.removeObject(forKey: Self.seerrAddressKey(account.id))
        accounts.removeAll { $0 == account }
        if accounts.isEmpty, account.server == Demo.server.absoluteString,
           let url = try? serverURL(), Demo.isDemo(url) { server = "" }
        saveAccounts()
    }

    private func saveAccounts() {
        UserDefaults.standard.set(try? JSONEncoder().encode(accounts), forKey: "accounts")
    }

    // MARK: Seerr, un compte par utilisateur
    // Le trousseau conserve la connexion au redémarrage. L'adresse permet de ne rétablir
    // cette connexion qu'auprès du serveur qui l'a créée.

    private static func seerrKey(_ id: String) -> String { "seerr:" + id }
    private static func seerrAddressKey(_ id: String) -> String { "seerrAddress." + id }

    private var seerrURL: URL? {
        var text = seerrServer.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host() != nil else { return nil }
        return url
    }

    private func migrateSeerr() {
        let defaults = UserDefaults.standard
        guard let url = seerrURL else { return }
        let legacy = HTTPCookieStorage.shared.cookies(for: url)?.first { $0.name == "connect.sid" }
        if defaults.bool(forKey: "seerrOn"), let id = defaults.string(forKey: "currentAccount"), let legacy {
            Keychain.set(legacy.value, for: Self.seerrKey(id))
            defaults.removeObject(forKey: "seerrOn")
        }
        for account in accounts {
            let key = Self.seerrAddressKey(account.id)
            if defaults.string(forKey: key) == nil, Keychain.token(for: Self.seerrKey(account.id)) != nil {
                defaults.set(url.absoluteString, forKey: key)
            }
        }
        if let legacy { HTTPCookieStorage.shared.deleteCookie(legacy) }
    }

    private func savedSeerr(_ account: Account, at url: URL) -> String? {
        guard UserDefaults.standard.string(forKey: Self.seerrAddressKey(account.id)) == url.absoluteString else { return nil }
        return Keychain.token(for: Self.seerrKey(account.id))
    }

    private func restoreSeerr() {
        guard !isChild, let url = seerrURL, let current, let server = URL(string: current.server),
              let cookie = savedSeerr(current, at: url) else { return seerr = nil }
        // Même répertoire que Jellyfin, invalidation indépendante si l'adresse Seerr change.
        let profile = ProfileCache(server: server, account: current.id)
        seerr = Seerr(server: url, cache: profile, cookie: cookie)
    }

    /// Le trousseau n'est pas observé : ce compteur fait redessiner les vues qui demandent `hasSeerr`.
    private var seerrVersion = 0

    var hasSeerrServer: Bool { seerrURL != nil }

    func hasSeerr(_ account: Account) -> Bool {
        _ = seerrVersion
        guard let url = seerrURL else { return false }
        return savedSeerr(account, at: url) != nil
    }

    /// Connecte Seerr pour un compte sans interrompre celui qui navigue.
    func connectSeerr(_ account: Account, password: String) async throws {
        guard let url = seerrURL else { throw URLError(.badURL) }
        let initial = revision
        let client = Seerr(server: url)
        try await client.login(username: account.userName, password: password)
        guard initial == revision, url == seerrURL, accounts.contains(account), !Task.isCancelled else { throw CancellationError() }
        guard let cookie = client.cookie else { throw URLError(.userAuthenticationRequired) }
        Keychain.set(cookie, for: Self.seerrKey(account.id))
        UserDefaults.standard.set(url.absoluteString, forKey: Self.seerrAddressKey(account.id))
        UserDefaults.standard.set(url.absoluteString, forKey: "seerr")
        seerrVersion += 1
        if account == current { restoreSeerr() }
    }

    func disconnectSeerr(_ account: Account) async {
        if account == current {
            let active = seerr
            await active?.logout()
            guard active === seerr else { return }
        }
        Keychain.set(nil, for: Self.seerrKey(account.id))
        UserDefaults.standard.removeObject(forKey: Self.seerrAddressKey(account.id))
        seerrVersion += 1
        if account == current { seerr = nil }
    }
}

/// Les jetons Jellyfin, un par compte. Sur Apple TV ils sont dans le groupe d'apps,
/// lisibles par l'extension Top Shelf.
enum Keychain {
    private static func query(_ account: String) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "fr.cbrunie.projecteur",
            kSecAttrAccount: account,
        ]
        #if os(tvOS)
        query[kSecAttrAccessGroup] = Session.group
        #endif
        return query
    }

    static func token(for account: String) -> String? {
        var result: AnyObject?
        var lookup = query(account)
        lookup[kSecReturnData] = true
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return fallback[account] }
        return String(decoding: data, as: UTF8.self)
    }

    static func set(_ token: String?, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        fallback[account] = nil
        guard let token else { return }
        var item = query(account)
        item[kSecValueData] = Data(token.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(item as CFDictionary, nil) == errSecMissingEntitlement { fallback[account] = token }
    }

    #if DEBUG && targetEnvironment(macCatalyst)
    /// ponytail: comme Platine, une app Mac signée sans équipe n'a pas droit au trousseau (-34018) :
    /// en debug seulement, les jetons vont dans un fichier 0600. Disparaît dès qu'une équipe signe.
    private static var fallback: [String: String] {
        get { (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:] }
        set {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: try? JSONEncoder().encode(newValue),
                                           attributes: [.posixPermissions: 0o600])
        }
    }

    private static let file = URL.applicationSupportDirectory.appending(path: "Projecteur/tokens")
    #elseif DEBUG && targetEnvironment(simulator)
    /// La séance de test sans signature reste en mémoire jusqu'à la fermeture.
    private static var fallback: [String: String] = [:]
    #else
    private static var fallback: [String: String] { get { [:] } set {} }
    #endif
}

extension EnvironmentValues {
    @Entry var jellyfin = Jellyfin(server: URL(string: "http://localhost")!)
    @Entry var seerr: Seerr?
}
