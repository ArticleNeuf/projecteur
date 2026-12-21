<h1 align="center">
  <img src="https://raw.githubusercontent.com/Isoloir/.github/main/profile/banners/projecteur.png" width="100%" alt="Projecteur">
</h1>

<p align="center">
  <strong>Projecteur</strong> <samp>/pʁɔ.ʒɛk.tœʁ/</samp> · French for <em>projector</em>
</p>

Watch films and series from your [Jellyfin](https://jellyfin.org/) library on iPhone, iPad, Mac or Apple TV.
Stream over AirPlay, use Picture in Picture or download videos on iPhone, iPad and Mac for offline viewing.

Watch together on one screen and each viewer can pick up where they left off.
Connect Seerr, Jellyseerr or Overseerr to discover titles, request a film or season and track its arrival.
Sign in with Jellyfin 10.9 or later. The app has been tested with Jellyfin 12.4 and Seerr 3.5.

[Try the demo](#try-the-demo) · [Privacy](#where-your-data-goes) · [Build from source](#build-from-source)

## Try the demo

On first launch, leave the server field empty and choose **Essayer la démo**.
The catalog runs on your device. You’ll need an internet connection to load posters and stream
[Blender Studio clips](Demo/CREDITS.md) from GitHub.

You can also enter `demo` as both the server and username and leave the password blank.
To try watching together, add `demo2` on the same server. This profile starts 20 seconds into each clip.
Select both profiles and open a film to choose where to start.

## Watch together

In **Réglages**, turn on **Regarder ensemble** and select other profiles on the same Jellyfin server.
On Apple TV, choose **Ensemble** under **Qui regarde ?** and confirm the group.

The main profile starts the stream. If viewers have different resume points, choose where to begin. Projecteur sends Jellyfin a start event, progress updates and a stop event for each profile. Switching the main profile or closing the app ends the group.

## Profiles and parental controls

- A single account opens automatically. With several accounts, select one and enable **Profil par défaut** in its settings. Turn it off to choose a profile at launch.
- Choose **Créer un code PIN** to require four digits at launch and when switching profiles. **Verrouiller maintenant** ends playback and keeps the account on the device.
- Set the child’s permissions in Jellyfin first, then sign in with that account. The child can see every film, series and episode the server allows. Choosing **Activer le mode enfant** leaves server permissions unchanged and disables Seerr, shared downloads and group viewing.
- Set a parental PIN when creating the first child profile. It protects adult profiles without a personal PIN and opens **Espace parents** from the child’s library, where you can turn off kids mode. These settings are local to each app and device.

## Where your data goes

Jellyfin saves playback progress for each profile in a session. Downloads stay on your device.
You can watch your library without a request service. When you browse titles outside your library,
Projecteur can fetch artwork from TMDB and trailer thumbnails from YouTube.

Read the [privacy policy](AppStore/privacy.md#projecteur--privacy-policy).

## Build from source

Use Xcode 26 or later with Swift 6. The SwiftUI app targets iOS and iPadOS 26+, Mac Catalyst and tvOS 26+.

Clone [Coulisse](https://github.com/Isoloir/coulisse) alongside `projecteur`. Xcode resolves the shared UI package from `../coulisse` on all platforms. Open `Projecteur.xcodeproj` or build for the iOS Simulator from `projecteur`.

```sh
xcodebuild -project Projecteur.xcodeproj -scheme Projecteur \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

### Signing and background downloads

Background downloads require a build signed by a development team. For Apple TV, register the `group.fr.cbrunie.projecteur` App Group on your developer account so the app and its Top Shelf extension can share the active account and session token.

### Shared development

Use a Coulisse revision that includes `CollectionPage`, `ProfilePage`, `rootPageHeader`, `NavigationAvatar.menu`, `ServerUnavailable` and `SavedProfileButton`. Rebuild to pick up local changes.

To work on both apps, clone [Platine](https://github.com/Isoloir/platine) into `../platine` and open `Coulisse.xcworkspace`. From `projecteur`, run `python3 outils/verifier_coulisse.py --build` to check shared UI usage, run offline checks, test Coulisse on Mac Catalyst and build both apps for all three platforms.

### Project layout

| Directory | Contents |
| --- | --- |
| `Shared/` | API clients, player, downloads and views shared by both app targets |
| `iOS/` | `Projecteur` configuration, app icon and Mac entitlements |
| `TV/` | `ProjecteurTV` configuration, icons, Top Shelf assets and entitlements |
| `TopShelf/` | `ProjecteurTopShelf` extension for Continue Watching and Next Up on the Apple TV Home Screen |

### Playback and subtitles

Projecteur uses `AVPlayer` with custom controls to play Jellyfin’s fMP4 HLS streams. Text subtitles appear as selectable WebVTT tracks. Jellyfin burns image subtitles such as PGS into the video.

Jellyfin’s WebVTT timestamp map (`X-TIMESTAMP-MAP=MPEGTS:900000`) assumes a 10-second MPEG-TS offset. fMP4 segments start at zero, so [SubtitleFix](Shared/Player/SubtitleFix.swift) rewrites HLS manifests to request WebVTT with `AddVttTimeMap=false`. For downloads via `AVAssetDownloadURLSession`, AVFoundation corrects the timing as it saves the stream.

### Debug launch arguments

For an unsigned simulator build without Keychain access, add these arguments to the Debug scheme in Xcode. Use test credentials and keep them out of shared schemes.

```text
-server http://localhost:8096 -userId <id> -userName <name> -debugToken <token>
```

| Action | Arguments |
| --- | --- |
| Open a title or play it | `-openURL projecteur://item/<id>` or `-openURL projecteur://play/<id>` |
| Browse a library or open its latest addition | `-debugLibrary Movie` or `-debugOpenLatest Movie` (both also accept `Series`) |
| Open Discover or the first trending title | `-debugTab discover` or `-debugOpenTrending YES` |
| Open a person’s page | `-debugOpenPerson YES` or `-debugOpenTMDBPerson 6193` |
| Prefill search | `-debugQuery dune` |
| Open administration, requests or account settings | `-debugAdmin YES`, `-debugRequests YES` or `-debugAccount YES` |
| Connect to Seerr | `-seerr http://localhost:5055 -debugSeerrPassword <password>` |
| Download a title on iPhone, iPad or Mac | `-debugDownload <id>` |
| Measure scrolling performance | `-debugScroll YES` |
| Compare the demo with Apple’s `AVPlayerViewController` | `-debugNativePlayer YES` |

## License and credits

Projecteur is licensed under the [GNU Affero General Public License, version 3 only](LICENSE) (`AGPL-3.0-only`).

The demo clips and artwork retain their Creative Commons licenses.
See the [film credits and license terms](Demo/CREDITS.md).

---

<p align="center">
  <a href="https://github.com/Isoloir">Isoloir</a> &nbsp;·&nbsp; Cinema &nbsp;·&nbsp;
  <a href="https://github.com/Isoloir/.github#readme">Manifeste</a>
</p>
