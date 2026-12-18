"""Contrôle du partage de l'interface. Option --build pour les tests et les six compilations."""
import argparse
import hashlib
import tempfile
from pathlib import Path
import re
import subprocess
import sys

projecteur = Path(__file__).resolve().parents[1]
platine = projecteur.parent / "platine"
coulisse = projecteur.parent / "coulisse"
apps = {"Projecteur": projecteur / "Shared/Views", "Platine": platine / "iOS/Views"}


def check():
    errors = []

    def require(path, pattern, message, source=None):
        if not path.is_file():
            errors.append(f"{path} introuvable")
        elif not re.search(pattern, source if source is not None else path.read_text()):
            errors.append(f"{path} — {message}")

    for app, views in apps.items():
        project = views.parents[1] / f"{app}.xcodeproj/project.pbxproj"
        require(project, r'relativePath\s*=\s*"?\.\./coulisse"?\s*;', "vérifier le lien vers ../coulisse")
        for screen in ["RequestsView", "DownloadsView"]:
            path = views / f"{screen}.swift"
            if not path.is_file():
                errors.append(f"{path} introuvable")
                continue
            view = path.read_text().split(f"struct {screen}: View", 1)[-1].split("\n}", 1)[0]
            require(path, r"\bCollectionPage\s*\(", "la page doit utiliser CollectionPage", view)
            for match in re.finditer(r"\.(?:listRowInsets|macRowSpacing|keepsTitlebar|collectionHeader)"
                                     r"\s*\(|\b(?:SortMenu|LazyVStack|LazyVGrid)\s*[(\{]"
                                     r"|targetEnvironment\(macCatalyst\)|\.cardButton\(\)\.pointer\(\)", view):
                errors.append(f"{path} — vérifier le retour du réglage local {match.group()}")
        home = views / "HomeView.swift"
        discover = views / "SeerrViews.swift" if app == "Projecteur" else home
        library = views / ("Browse.swift" if app == "Projecteur" else "LibraryView.swift")
        for path in {home, discover, library}:
            require(path, r"\.rootPageHeader\(", "placer les actions dans la barre native de Coulisse")
        require(home, r"\bavatar\.menu\(", "utiliser le menu de compte commun")
        require(home, r"session\.logoutToLogin\b", "permettre la déconnexion depuis l’accueil hors ligne")
        failure = home if app == "Projecteur" else views / "Components.swift"
        require(failure, r"\bServerUnavailable\(", "vérifier les actions communes en cas de panne")
        profiles = (views / "Account.swift" if app == "Projecteur"
                    else platine / "Shared/Views/ListeningProfiles.swift")
        require(profiles, r"\bProfilePage\s*\(", "vérifier la page commune des profils")
        search = "SearchView.swift"
        require(views / search, r"\bSearchPage\s*\(", "vérifier la recherche commune")
        for component in ("LetterGrid", "TVFilterPage"):
            require(library, rf"\b{component}\b", f"vérifier {component} dans la bibliothèque")
    # Une configuration en verre à l'initialisation ne suffit pas si le focus
    # ou la mise à jour des menus lui substitue ensuite un fond plein.
    player = projecteur / "Shared/Player"
    overlay = player / "TVPlayerOverlay.swift"
    for path, declaration, style in [
        (overlay, "static func player(", r"\.glass\("),
        (overlay, "class TVPlayerOverlay:", r"TVRoundButton\("),
        (overlay, "class TVRoundButton:", r"\.player\("),
        (overlay, "class TVInfoPanel:", r"\.player\("),
        (player / "TVSequenceShelf.swift", "struct TVSequenceThumbnail:", r"\.glassEffect\("),
        (player / "PlayerController.swift", "class SkipButton:", r"\.player\("),
    ]:
        source = path.read_text().partition(declaration)[2].partition("\n}")[0] if path.is_file() else ""
        require(path, style, f"vérifier le style Liquid Glass de {declaration}", source)
        if re.search(r"\.filled\s*\(|\.baseBackgroundColor\s*=", source):
            errors.append(f"{path} — {declaration} doit garder le verre même au focus")
    if not (coulisse / "Package.swift").is_file():
        errors.append("Placer le paquet coulisse à côté de projecteur et platine.")
    if errors:
        sys.exit("\n".join(errors))
    print("Les accueils, collections, profils, recherches et bibliothèques utilisent Coulisse.", flush=True)


def revisions():
    for repo in [projecteur, platine, coulisse]:
        if not (repo / ".git").exists():
            print(f"{repo.name} — copie de travail sans Git")
            continue
        def git(*args):
            return subprocess.check_output(["git", *args], cwd=repo, text=True).strip()
        head = git("rev-parse", "HEAD")
        dirty = "modifié" if git("status", "--porcelain") else "propre"
        digest = hashlib.sha256()
        for path in sorted(git("ls-files", "-co", "--exclude-standard", "-z").split("\0")):
            file = repo / path
            if file.suffix in {".swift", ".pbxproj", ".xcworkspacedata", ".xcscheme", ".xcconfig",
                               ".entitlements", ".plist", ".resolved"} and file.is_file():
                digest.update(path.encode() + b"\0" + hashlib.sha256(file.read_bytes()).digest())
        print(f"{repo.name} — {head} ({dirty}) · sources et configuration {digest.hexdigest()}", flush=True)


def tests():
    with tempfile.TemporaryDirectory(prefix="coulisse-tests-") as directory:
        folder = Path(directory)

        def run(name, files):
            binary = folder / name
            subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6",
                            "-module-cache-path", str(folder / "module-cache"),
                            *map(str, files), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True, timeout=60)

        run("refactor", [
            projecteur / "Shared/API/AccountIdentity.swift",
            projecteur / "Shared/API/OrderedMap.swift",
            projecteur / "Shared/ShelfDestination.swift",
            projecteur / "Shared/Player/DownloadLocation.swift",
            platine / "Shared/Player/DownloadStatus.swift",
            platine / "Shared/Views/CursorLoader.swift",
            projecteur / "Tests/RefactorChecks.swift",
        ])
        api = platine / "Shared/API"
        run("modeles", [
            *sorted(api.glob("*Models.swift")),
            *(api / (name + ".swift") for name in
              ["AccountIdentity", "Discography", "LibraryDetails", "LibraryPath", "Playlists", "JSON"]),
            platine / "iOS/Settings/LibraryOperation.swift",
            platine / "Tests/LibraryChecks.swift",
            platine / "Tests/ModelChecks.swift",
        ])
        subprocess.run([sys.executable, str(projecteur / "outils/auditer_performances.py")], check=True)


def build():
    mac = "platform=macOS,variant=Mac Catalyst"
    subprocess.run(["xcodebuild", "-scheme", "Coulisse", "-destination", mac, "test"],
                   cwd=coulisse, check=True)
    for app in apps:
        for scheme, destination in [(app, mac), (app, "generic/platform=iOS Simulator"),
                                    (app + "TV", "generic/platform=tvOS Simulator")]:
            print(f"{scheme} — {destination}", flush=True)
            subprocess.run(["xcodebuild", "-workspace", "Coulisse.xcworkspace", "-scheme", scheme,
                            "-destination", destination, "CODE_SIGNING_ALLOWED=NO", "-quiet", "build"],
                           cwd=projecteur, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tests", action="store_true", help="Exécuter les contrôles Swift hors ligne des apps")
    parser.add_argument("--build", action="store_true", help="Ajouter les tests de Coulisse et les six compilations")
    args = parser.parse_args()
    check()
    if args.tests or args.build:
        revisions()
        tests()
    if args.build:
        build()
