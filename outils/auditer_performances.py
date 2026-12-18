"""Rejoue localement les sondes Swift de l'audit du 15 décembre 2026.

Les dépendances de plateforme sont remplacées par des doublures dans un répertoire
temporaire. Le code des apps et de Coulisse n'est jamais réécrit.
Une violation des invariants vérifiés échoue aussi dans verifier_coulisse.py.
"""
from pathlib import Path
import subprocess
import tempfile

projecteur = Path(__file__).resolve().parents[1]
platine = projecteur.parent / "platine"
kit = projecteur.parent / "coulisse/Sources/Coulisse"
api = platine / "Shared/API"


def block(source, start, end):
    """Sélectionner un bloc nommé. Échouer explicitement si la source a changé."""
    try:
        i = source.index(start)
        return source[i:source.index(end, i + len(start))]
    except ValueError as error:
        raise SystemExit(f"Sonde à adapter, bloc introuvable — {start!r} … {end!r}") from error


def method(source, signature):
    return block(source, "    " + signature, "\n    }") + "\n    }"


def excerpts():
    directory = (api / "ArtistDirectory.swift").read_text()
    session = (api / "Session.swift").read_text()
    library = (platine / "iOS/Views/LibraryView.swift").read_text()
    coordinator = (kit / "Refresh.swift").read_text()
    return {
        "CREDIT": method(directory, "nonisolated static func main(of credit:"),
        "DIRECTORY": method(directory, "nonisolated static func key(_ name:") + "\n" +
                     method(directory, "private static func index(_ artists:"),
        "LOGOUT": "\n".join(method(session, name) for name in
                            ["func logoutAll(using", "func logout(ifCurrent", "func logout()", "func logoutToLogin()"]),
        "REFRESH": block(coordinator, "@MainActor public final class RefreshCoordinator", "public extension View"),
        "GENRE": method(library, "private func choose(genre name:"),
    }


def main():
    code = Path(__file__).with_name("sondes-performances.swift.in").read_text()
    for name, value in excerpts().items():
        code = code.replace(f"/*{name}*/", value)
    files = [
        projecteur / "Shared/API/Seerr.swift",
        projecteur / "Shared/API/OrderedMap.swift",
        projecteur / "Shared/API/SeriesSelection.swift",
        projecteur / "Shared/Player/DownloadLocation.swift",
        projecteur / "Shared/Player/PlaybackPosition.swift",
        *sorted(api.glob("*Models.swift")),
        *(api / (name + ".swift") for name in
          ["Discography", "LibraryDetails", "LibraryPath", "Playlists", "JSON"]),
    ]
    with tempfile.TemporaryDirectory(prefix="sondes-perf-") as directory:
        folder = Path(directory)
        probe = folder / "Sondes.swift"
        binary = folder / "sondes"
        probe.write_text(code)
        # Instrumenter uniquement la copie temporaire pour compter les réindexations.
        catalog = folder / "DownloadCatalog.swift"
        source = (projecteur / "Shared/Player/DownloadCatalog.swift").read_text()
        hook = "    private func reindex() {"
        if source.count(hook) != 1:
            raise SystemExit("Sonde à adapter, méthode de réindexation introuvable")
        catalog.write_text(source.replace(hook, "    @ObservationIgnored private(set) var rebuilds = 0\n" +
                                          hook + "\n        rebuilds += 1"))
        compiler = ["swiftc", "-swift-version", "6", "-parse-as-library",
                    "-module-cache-path", str(folder / "cache")]
        playback = folder / "lecture-platine"
        subprocess.run([*compiler, str(api / "LibraryPath.swift"), str(api / "ProfilePreferences.swift"),
                        str(platine / "Shared/Player/PlaybackState.swift"),
                        str(platine / "Tests/PlaybackChecks.swift"), "-o", str(playback)], check=True)
        subprocess.run([str(playback)], cwd=folder, check=True, timeout=30)
        kit_object = folder / "Coulisse.o"
        subprocess.run([*compiler, "-module-name", "Coulisse", "-emit-module",
                        "-emit-module-path", str(folder / "Coulisse.swiftmodule"),
                        "-whole-module-optimization", "-emit-object", "-o", str(kit_object),
                        str(kit / "ProfileCache.swift"), str(kit / "LibraryDisplayStore.swift")], check=True)
        # La seule dépendance UIKit du client Jellyfin est le décodeur des vignettes vidéo.
        jellyfin = folder / "Jellyfin.swift"
        source = (projecteur / "Shared/API/Jellyfin.swift").read_text()
        jellyfin.write_text(source.replace("import UIKit", "import AppKit\ntypealias UIImage = NSImage"))
        viewing = folder / "lecture-projecteur"
        subprocess.run([*compiler, "-I", str(folder), str(kit_object), str(jellyfin),
                        str(projecteur / "Shared/API/Demo.swift"),
                        str(projecteur / "Shared/API/Seerr.swift"),
                        str(projecteur / "Shared/API/OrderedMap.swift"),
                        str(projecteur / "Shared/Player/PlaybackPosition.swift"),
                        str(projecteur / "Shared/Player/PlaybackReport.swift"),
                        str(projecteur / "Shared/Player/PlaybackCredits.swift"),
                        str(projecteur / "Shared/Player/PlaybackSequence.swift"),
                        str(projecteur / "Tests/ViewingChecks.swift"), "-o", str(viewing)], check=True)
        subprocess.run([str(viewing)], cwd=folder, check=True, timeout=30)
        subprocess.run([*compiler, "-I", str(folder), str(kit_object), *map(str, files),
                        str(catalog), str(probe), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], cwd=folder, check=True, timeout=30)


if __name__ == "__main__":
    main()
