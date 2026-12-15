import AVFoundation

/// Jellyfin écrit `X-TIMESTAMP-MAP=MPEGTS:900000` (10 s) en dur dans ses WebVTT, valeur prévue
/// pour des segments MPEG-TS. Nos segments fMP4 démarrent à 0 : sans correction, AVPlayer
/// affiche chaque sous-titre 10 s trop tard.
///
/// Les manifestes HLS passent donc par ce chargeur, qui demande les WebVTT sans cette
/// correspondance (`AddVttTimeMap=false`) : les horaires des sous-titres sont alors ceux du film.
/// Vidéo et WebVTT restent en HTTP direct — AVFoundation n'accepte pas de WebVTT servi par un
/// chargeur (mesuré : plus aucun sous-titre).
///
/// Le manifeste principal est aussi corrigé : aucun sous-titre « forcé » (AVPlayer les écartait
/// du menu, décalait notre choix par position, et les affichait quand on coupait les sous-titres),
/// et la piste audio porte son nom et sa langue (sans eux, le menu de l'Apple TV dit « Inconnue »).
nonisolated final class SubtitleFix: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    private static let prefix = "projecteur-"
    private static let queue = DispatchQueue(label: "fr.cbrunie.projecteur.subtitles")
    nonisolated(unsafe) private static var retainKey = 0
    /// La piste audio du flux : `NAME` et `LANGUAGE` du manifeste.
    private let audio: (name: String, language: String?)?

    private init(audio: (name: String, language: String?)?) { self.audio = audio }

    /// L'asset à lire : même URL, schéma maison pour passer par le chargeur.
    static func asset(_ url: URL, audio: MediaStream? = nil) -> AVURLAsset {
        let asset = AVURLAsset(url: wrap(url))
        let loader = SubtitleFix(audio: audio.map { ($0.displayTitle ?? $0.language ?? "Audio", $0.language) })
        asset.resourceLoader.setDelegate(loader, queue: queue)
        // Le chargeur ne retient pas son délégué : l'asset le garde.
        objc_setAssociatedObject(asset, &retainKey, loader, .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    private static func wrap(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.scheme = prefix + (components.scheme ?? "http")
        return components.url!
    }

    private static func unwrap(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, scheme.hasPrefix(prefix) else { return nil }
        components.scheme = String(scheme.dropFirst(prefix.count))
        return components.url
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                                    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let wrapped = loadingRequest.request.url, let url = Self.unwrap(wrapped) else { return false }
        URLSession.shared.dataTask(with: url) { data, response, error in
            guard let data, (response as? HTTPURLResponse)?.statusCode ?? 0 < 400 else {
                return loadingRequest.finishLoading(with: error ?? URLError(.badServerResponse))
            }
            let fixed = Self.rewrite(String(decoding: data, as: UTF8.self), base: url, audio: self.audio)
            loadingRequest.contentInformationRequest?.contentType = "public.m3u-playlist"
            loadingRequest.contentInformationRequest?.contentLength = Int64(fixed.utf8.count)
            loadingRequest.contentInformationRequest?.isByteRangeAccessSupported = false
            loadingRequest.dataRequest?.respond(with: Data(fixed.utf8))
            loadingRequest.finishLoading()
        }.resume()
        return true
    }

    /// Rend les URI absolues : manifestes de sous-titres par le chargeur, WebVTT sans décalage,
    /// tout le reste en HTTP direct.
    static func rewrite(_ playlist: String, base: URL, audio: (name: String, language: String?)? = nil) -> String {
        func absolute(_ uri: String) -> String {
            guard let url = URL(string: uri, relativeTo: base)?.absoluteURL else { return uri }
            if url.path.lowercased().hasSuffix(".vtt") {
                return url.absoluteString.replacingOccurrences(of: "AddVttTimeMap=true", with: "AddVttTimeMap=false")
            }
            return (url.path.contains("/Subtitles/") ? wrap(url) : url).absoluteString
        }
        return playlist.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            if raw.isEmpty { return "" }
            if !raw.hasPrefix("#") { return absolute(String(raw)) }
            var line = String(raw)
            if line.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") {
                // Le choix est le nôtre (`selectSubtitle`) : rien de forcé ni d'automatique.
                for flag in ["FORCED", "AUTOSELECT", "DEFAULT"] {
                    line = line.replacingOccurrences(of: flag + "=YES", with: flag + "=NO")
                }
            }
            if line.hasPrefix("#EXT-X-STREAM-INF:"), let audio {
                // Une piste audio sans URI : celle qui est déjà dans la vidéo, mais nommée.
                let code = audio.language.flatMap { Locale(identifier: $0).language.languageCode?.identifier(.alpha2) ?? $0 }
                let media = "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"\(audio.name.replacingOccurrences(of: "\"", with: "'"))\""
                    + (code.map { ",LANGUAGE=\"\($0)\"" } ?? "") + ",DEFAULT=YES,AUTOSELECT=YES"
                return media + "\n" + line + ",AUDIO=\"aud\""
            }
            guard let start = line.range(of: #"URI=""#), let end = line[start.upperBound...].firstIndex(of: "\"") else { return line }
            return line[..<start.upperBound] + absolute(String(line[start.upperBound..<end])) + line[end...]
        }.joined(separator: "\n")
    }
}
