import Foundation

/// Videos handed over by Lampa: what its `AndroidJS.openPlayer` gets.
struct Playlist {
    struct Quality: Equatable { var name: String, url: String }
    struct Subtitles: Equatable { var name: String, url: String }

    struct Item {
        var url: String
        var title: String
        /// Lampa's key of the position.
        var hash: String?
        var position: Double
        var duration = 0.0
        var qualities: [Quality]
        var subtitles: [Subtitles]
    }

    var items: [Item]
    var start: Int
    var headers: [String: String]

    init?(json: String, link: String) {
        guard let data = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:] else { return nil }
        let link = data["url"] as? String ?? link
        // The rest of the headers with this prefix tells the Android player about voices and openings
        let all = (data["headers"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String ?? ($0 as? NSNumber)?.stringValue }
        headers = all.filter { !$0.key.lowercased().hasPrefix("x-ddd-") && $0.key.lowercased() != "content-length" }

        items = (data["playlist"] as? [[String: Any]] ?? []).compactMap(Item.init)
        if let index = items.firstIndex(where: { $0.url == link }) {
            start = index
        } else {
            // Without a playlist, or the video is not in it
            guard let item = Item(data.merging(["url": link]) { $1 }) else { return nil }
            items = [item]
            start = 0
        }
        // Lampa keeps these in the video itself, not in its line of the playlist
        if let own = Item(data.merging(["url": link]) { $1 }) {
            if items[start].qualities.isEmpty { items[start].qualities = own.qualities }
            if items[start].subtitles.isEmpty { items[start].subtitles = own.subtitles }
            if items[start].hash == nil { (items[start].hash, items[start].position) = (own.hash, own.position) }
        }
        // The film's name instead of the name of a file
        let card = data["card"] as? [String: Any] ?? data["movie"] as? [String: Any]
        if items.count == 1, let name = ["title", "name"].lazy.compactMap({ card?[$0] as? String }).first(where: { !$0.isEmpty }) {
            items[0].title = name
        }
        if items[start].qualities.isEmpty, let header = all.first(where: { $0.key.lowercased() == "x-ddd-quality" })?.value,
           let list = try? JSONSerialization.jsonObject(with: Data(header.utf8)) as? [[String: Any]] {
            items[start].qualities = list.compactMap { entry in
                guard let name = entry["name"] as? String, let url = entry["url"] as? String, Self.isWeb(url) else { return nil }
                return Quality(name: name, url: url)
            }
        }
    }

    /// The page is not trusted with the app's own files.
    static func isWeb(_ link: String) -> Bool { ["http", "https"].contains(URL(string: link)?.scheme?.lowercased()) }
}

private extension Playlist.Item {
    init?(_ data: [String: Any]) {
        guard let url = data["url"] as? String, Playlist.isWeb(url) else { return nil }
        self.url = url
        title = data["title"] as? String ?? ""
        let timeline = data["timeline"] as? [String: Any]
        hash = timeline?["hash"].map { "\($0)" }
        let percent = (timeline?["percent"] as? NSNumber)?.doubleValue ?? 0
        // Watched to the end: from the beginning
        position = percent >= 95 ? 0 : max(0, (timeline?["time"] as? NSNumber)?.doubleValue ?? 0)
        qualities = (data["quality"] as? [String: Any] ?? [:]).compactMap { name, value in
            guard let url = value as? String ?? (value as? [String: Any])?["url"] as? String, Playlist.isWeb(url) else { return nil }
            return Playlist.Quality(name: name, url: url)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        subtitles = (data["subtitles"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let url = entry["url"] as? String, Playlist.isWeb(url) else { return nil }
            return Playlist.Subtitles(name: entry["label"] as? String ?? "", url: url)
        }
    }
}
