# Projecteur

Client natif SwiftUI pour [Jellyfin](https://jellyfin.org) (10.9+, testé sur 12.4) et
Seerr / Jellyseerr / Overseerr (testé sur Seerr 3.5). iPhone, iPad, Mac (Catalyst) et Apple TV.
iOS/tvOS 26+, Swift 6, interface partagée avec [Coulisse](../coulisse/README.md).

- `Shared/` : tout le code (API, lecteur, téléchargements, vues), compilé par les deux apps.
- `iOS/` : Info.plist, icône et droits Mac de la target `Projecteur` (iPhone, iPad, Mac).
- `TV/` : Info.plist, icônes, Top Shelf et droits de la target `ProjecteurTV`.
- `TopShelf/` : l'extension `ProjecteurTopShelf` (« Reprendre » et « À suivre » sur l'accueil de l'Apple TV).

## Lecture
`AVPlayerViewController` sur le HLS fMP4 de Jellyfin. Les sous-titres texte arrivent en
pistes WebVTT dans le menu natif, les sous-titres image (PGS) sont incrustés par le serveur.
Jellyfin écrit un décalage de 10 s en dur dans ses WebVTT (`X-TIMESTAMP-MAP=MPEGTS:900000`,
prévu pour du MPEG-TS) : `SubtitleFix` réécrit les manifestes pour le supprimer. Les
téléchargements (`AVAssetDownloadURLSession`) n'en ont pas besoin : AVFoundation corrige
lui-même à l'enregistrement.

## Accès aux profils

Un seul compte connecté s’ouvre directement. Avec plusieurs comptes, ouvrir celui à utiliser
au démarrage puis activer « Profil par défaut » dans les réglages du compte. Désactiver
l’option pour retrouver le choix au lancement.

« Créer un code PIN » protège ce profil avec quatre chiffres, y compris au démarrage
et lors d’un changement de profil. « Verrouiller maintenant » ferme la session de lecture
et conserve le compte sur cet appareil.

Avant d’activer le mode enfant, configurer sur Jellyfin un compte avec les droits souhaités
puis le connecter à l’app. L’espace enfant donne accès aux films, séries et épisodes accessibles sur Jellyfin. Seerr, les téléchargements partagés et la lecture en groupe sont désactivés.
Tout ce que le serveur autorise pour cette bibliothèque peut être affiché. L’app ne change
aucun droit sur le serveur.

Le premier profil enfant permet de créer le code parental. Il ouvre « Espace parents »
et protège les profils adultes sans PIN personnel. Pour désactiver le mode enfant,
ouvrir « Espace parents » depuis la bibliothèque de l’enfant. Ces réglages sont propres
à chaque appareil et à chaque application.

## Regarder ensemble

Dans Réglages, activer « Regarder ensemble » et cocher les autres profils du même serveur.
Sur Apple TV, choisir « Ensemble » dans « Qui regarde ? » puis valider les profils.
Le profil principal ouvre le flux. Si les positions diffèrent, choisir où reprendre.
Jellyfin reçoit le démarrage, la progression et l’arrêt pour chaque profil de la séance.
Le groupe se dissout au changement de profil principal ou à la fermeture de l’app.

Pour essayer, utiliser le serveur `demo` avec les comptes `demo` et `demo2`. Le second
profil a une photo et une reprise à 20 secondes sur les films et épisodes de démonstration.

## Signature
L'Apple TV et son extension partagent le groupe `group.fr.cbrunie.projecteur` (compte courant
et jeton) : il doit exister sur le compte développeur. Les téléchargements en arrière-plan
demandent une app signée par une équipe.

## Interface partagée

Placer le dépôt [coulisse](https://github.com/cbrunie/coulisse) dans `../coulisse` avec une
révision qui fournit `rootPageHeader`, `NavigationAvatar.menu`, `ServerUnavailable` et `SavedProfileButton`
en plus de `CollectionPage` et `ProfilePage`. Xcode utilise le paquet local pour iOS, Mac Catalyst et tvOS. Le projet de cette app s’ouvre seul avec ce voisin. Pour travailler sur les deux apps,
placer `projecteur`, `platine` et `coulisse` côte à côte et ouvrir
`projecteur/Coulisse.xcworkspace`. Les changements du kit s’appliquent à la recompilation.

Depuis `projecteur`, `python3 outils/verifier_coulisse.py --build` vérifie les usages partagés,
exécute les tests de Coulisse sur Mac Catalyst et compile les six variantes des apps.

## Compiler

    xcodebuild -project Projecteur.xcodeproj -scheme Projecteur \
      -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

Arguments de lancement en DEBUG (simulateur sans trousseau) :
`-server http://localhost:8096 -userId <id> -userName <nom> -debugToken <jeton>`, plus
`-openURL projecteur://item/<id>` (ou `play/<id>`), `-debugTab discover`, `-debugLibrary Movie` (ou `Series`), `-debugOpenLatest Movie` (ou `Series`), `-debugOpenTrending YES`, `-debugScroll YES` (défilement automatique, pour mesurer la fluidité), `-debugAdmin YES`, `-debugRequests YES`, `-debugAccount YES`, `-debugOpenPerson YES`, `-debugOpenTMDBPerson 6193`, `-debugQuery dune` (la recherche préremplie),
`-seerr http://localhost:5055 -debugSeerrPassword <mdp>`, `-debugDownload <id>`.
