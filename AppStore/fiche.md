# projecteur — fiche App Store Connect

Bundle ID : `fr.cbrunie.projecteur` (iOS, iPadOS, Mac Catalyst et tvOS sur la même fiche, achat universel).
L'extension Top Shelf de l'Apple TV (`fr.cbrunie.projecteur.topshelf`) part avec l'app tvOS.

## English (UK) — langue principale de la fiche

- **Name** : `projecteur` (si pris : `projecteur for Jellyfin`)
- **Subtitle** (30 max) : `Your Jellyfin cinema`
- **Copyright** : `2026 cbrunie`
- **Support URL** : `https://github.com/cbrunie/projecteur/issues`
- **Marketing URL** : `https://github.com/cbrunie/projecteur`
- **Privacy Policy URL** : `https://github.com/cbrunie/projecteur/blob/main/AppStore/privacy.md`

**Promotional Text** (170 max)
```
Your own Jellyfin cinema on iPhone, iPad, Mac and Apple TV: films and series in big artwork, a native player, and Seerr requests in one tap.
```

**Description**
```
projecteur is a native client for Jellyfin, the media server you host yourself, and for Jellyseerr / Overseerr. Your films and series, in a clean app made for Apple devices.

YOUR LIBRARY
• Films and series from your Jellyfin server, with big artwork and title logos
• Continue watching, next up, recently added, sorted by letter with a quick index
• Rich detail pages: trailers, cast and crew, similar titles, TMDB rating
• Actor and director pages with their full filmography

THE PLAYER
• A player that looks native, with skip 10 s back and 30 s forward
• Audio language, subtitles, playback speed and streaming quality
• Picture in Picture, AirPlay, skip intro, next episode
• Download films and episodes to watch offline

DISCOVER
• Trending, popular, upcoming and critically acclaimed films and series
• Browse by genre, network and studio
• Request a film or a season through Jellyseerr / Overseerr and follow it

EVERYWHERE
• iPhone and iPad, with a layout designed for each screen
• Mac
• Apple TV, with Continue watching and Next up on the Top Shelf

projecteur requires a Jellyfin server (10.9 or later) and an account on it. Jellyseerr or Overseerr is optional, for requests. The app is currently in French.

projecteur collects no data: it only talks to your servers.
```

**Keywords** (100 max)
```
jellyfin,films,series,player,selfhosted,server,media,overseerr,jellyseerr,offline,airplay,pip
```

**What's New**
```
First release of projecteur.
```

Les notes pour la vérification ci-dessous sont déjà en anglais. Le français plus bas peut être ajouté comme seconde langue (menu de langue en haut à droite de la fiche → Français).

## Informations de l'app (version française)

- **Nom** (30 max) : `projecteur`
  - si déjà pris : `projecteur pour Jellyfin`
- **Sous-titre** (30 max) : `Ton projecteur pour Jellyfin`
- **Catégorie principale** : Divertissement
- **Catégorie secondaire** : Photo et vidéo
- **Copyright** : `2026 cbrunie`
- **Prix** : Gratuit
- **URL d'assistance** : `https://github.com/cbrunie/projecteur/issues`
- **URL de confidentialité** : `https://github.com/cbrunie/projecteur/blob/main/AppStore/privacy.md`

## Texte promotionnel (170 max)

```
Ton propre cinéma Jellyfin sur iPhone, iPad, Mac et Apple TV : films et séries en grand, un lecteur natif, et les demandes Seerr d'un geste.
```

## Description (4000 max)

```
projecteur est le client natif de Jellyfin, le serveur de films et de séries que tu héberges toi-même, et de Jellyseerr / Overseerr. Tes films et tes séries, dans une app pensée pour les appareils Apple.

TA BIBLIOTHÈQUE
• Films et séries de ton serveur Jellyfin, avec les affiches en grand et les logos des titres
• Continuer à regarder, à suivre, fraîchement sortis, rangés par lettre avec une réglette
• Des fiches complètes : bandes-annonces, distribution, derrière la caméra, titres similaires, note TMDB
• Les pages des acteurs et des réalisateurs, avec toute leur filmographie

LE LECTEUR
• Un lecteur à l'allure native, −10 s et +30 s
• Langue audio, sous-titres, vitesse et qualité du flux
• Image dans l'image, AirPlay, passer l'intro, épisode suivant
• Téléchargement des films et des épisodes pour les regarder sans réseau

DÉCOUVRIR
• Tendances, films et séries populaires, à venir et acclamés par la critique
• Par genre, par chaîne et par studio
• Demande un film ou une saison à Jellyseerr / Overseerr et suis son arrivée

PARTOUT
• iPhone et iPad, avec une interface pensée pour chaque écran
• Mac
• Apple TV, avec « Reprendre » et « À suivre » sur l'écran d'accueil

projecteur nécessite un serveur Jellyfin (10.9 ou plus récent) et un compte sur ce serveur. Jellyseerr ou Overseerr est facultatif, pour les demandes. projecteur ne collecte aucune donnée : l'app ne parle qu'à tes serveurs.
```

## Mots-clés (100 max, sans espaces après les virgules)

```
jellyfin,films,séries,lecteur,auto-hébergé,serveur,overseerr,jellyseerr,hors ligne,airplay,cinéma
```

## Nouveautés de cette version

```
Première version de projecteur.
```

## Informations pour la vérification (App Review)

- **Connexion requise** : Oui
- **Identifiant / mot de passe** : `demo` / `demo`
- **Serveur de démonstration** : aucun à héberger. « demo » dans le champ Serveur ouvre le mode démo intégré
  (`Shared/API/Demo.swift`) : un faux Jellyfin répondu par l'app, extraits des films libres du Blender Studio
  servis par Git LFS (`Demo/media`). Le dépôt doit rester public pour que ces fichiers restent joignables.
- **Notes** (en anglais, les vérificateurs lisent l'anglais) :

```
projecteur is a native client for Jellyfin, an open-source self-hosted media server, with optional Jellyseerr / Overseerr support. Each user connects to their own server; there is no account system run by us.

To review the app, use the built-in demo mode (no server needed):
1. On the login screen, type "demo" in the "Serveur" field.
2. Enter username "demo" and password "demo".
3. Tap "Lancer la séance" (Sign in).

The demo library contains short excerpts of the Blender Studio open movies (Tears of Steel, Sintel, Elephants Dream, Big Buck Bunny, CC BY), with English and French subtitles on the films. Downloads for offline viewing work with these excerpts.
Discover tab: requires the user's own Jellyseerr / Overseerr server, so it is not part of the demo mode.
Player: tap Lire (Play) on any film; Picture in Picture, AirPlay, audio, subtitles and quality are in the player controls.
Apple TV: the same "demo" server and credentials work on the tvOS login screen.
Trailers open on YouTube outside the app.

The app does not collect any data. All requests go to the servers the user enters. Artwork for titles not on the server comes from TMDB through Seerr.
```

- **Contact** : ton nom, téléphone, e-mail.

## Confidentialité de l'app (App Privacy)

- « Collectez-vous des données à partir de cette app ? » → **Non, nous ne collectons pas de données**.
  Justification : aucune analytics, aucun SDK tiers ; les requêtes vont aux serveurs Jellyfin et Seerr choisis par
  l'utilisateur, que nous ne contrôlons pas. Les images de TMDB et les vignettes YouTube sont chargées
  sans aucune donnée personnelle.

## Classification par âge

- Thèmes adultes ou suggestifs, violence réaliste, langage grossier : **Rare/modéré** (les affiches et résumés du
  catalogue TMDB montrés par Découvrir peuvent en contenir ; le contenu de la bibliothèque appartient à l'utilisateur).
- Accès web sans restriction : **Non** (les bandes-annonces s'ouvrent dans YouTube ou Safari, hors de l'app).
- Contenu généré par les utilisateurs, chat : **Non**.
- Résultat attendu : 12+.

## Chiffrement (export)

Déjà réglé dans le projet (`ITSAppUsesNonExemptEncryption = NO` pour iOS et tvOS, l'app n'utilise que HTTPS
du système) : App Store Connect ne posera plus la question à chaque build.

## Captures d'écran

Dossier `AppStore/screenshots/` (non versionné, ce sont tes affiches) :
- `iphone-6.3/` : 1206 × 2622 — emplacement « iPhone with Dynamic Island (medium display) »
- iPad 13 pouces (2064 × 2752), Mac (2880 × 1800) et Apple TV (1920 × 1080) : à prendre une fois connecté
  à Jellyfin sur ces simulateurs.

---

# Apple TV Privacy Policy

Champ texte de la page tvOS (l'Apple TV ne peut pas ouvrir de lien, Apple demande le texte lui-même) :

```
projecteur does not collect any personal data.

projecteur has no ads, analytics or third-party SDKs. The app only communicates with the Jellyfin server, and the optional Jellyseerr or Overseerr server, whose addresses you enter. Those servers belong to you or to whoever hosts them; the developer has no access to them. Artwork for titles that are not on your server is loaded from TMDB without any personal data.

Your session token is stored in the Keychain of your Apple TV. Your preferences stay on the device and are erased when you sign out.

No data is sold, shared or sent to the developer.

Contact: github.com/cbrunie/projecteur/issues
```
