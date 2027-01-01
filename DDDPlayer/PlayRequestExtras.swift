import Foundation

/// The rest of the keys of the Android player's Intent API in a `ddd://play` link: `url` and `title` are in `PlayRequest`.
///
/// - `position`: milliseconds, applied at once, like Lampa's
/// - `poster` or `thumbnail`: a picture for the system's card
/// - `headers`: a JSON object, the headers for the video's server (the `X-DDD-*` ones too)
/// - `subs` and `subs.name`: a subtitle file and its name, as many times as there are files
/// - `quality` or `ddd_quality`: JSON, `[{"name":"1080p","url":"..."}]` or `{"1080p":"..."}`
extension PlayRequest {
    /// A one-video playlist with the keys that are there; nil if the link has none of them or is no video to play (a magnet, a .torrent).
    /// It goes the way of Lampa's videos: through `Playlist`, so the headers of the page and all their side channel are read in one place.
    static func playlist(_ url: URL, link: String, title: String?) -> Playlist? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ names: String...) -> String? { names.lazy.compactMap { name in items.first { $0.name == name }?.value }.first { !$0.isEmpty } }
        guard Playlist.isWeb(link), !link.lowercased().contains(".torrent") else { return nil }
        var json: [String: Any] = ["url": link]
        if let title { json["title"] = title }
        if let ms = value("position").flatMap(Double.init), ms.isFinite, ms > 0 { json["timeline"] = ["time": ms / 1000, "percent": 0] }
        if let poster = value("poster", "thumbnail") { json["poster"] = poster }
        if let headers = value("headers").flatMap(JSON.parse) as? [String: Any] { json["headers"] = headers }
        if let quality = value("quality", "ddd_quality").flatMap(JSON.parse) { json["quality"] = quality }
        let links = items.filter { $0.name == "subs" }.compactMap(\.value), names = items.filter { $0.name == "subs.name" }.compactMap(\.value)
        if !links.isEmpty { json["subtitles"] = links.enumerated().map { ["url": $0.element, "label": names.indices.contains($0.offset) ? names[$0.offset] : ""] } }
        guard json.count > (title == nil ? 1 : 2), let text = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return Playlist(json: String(decoding: text, as: UTF8.self), link: link)
    }
}
