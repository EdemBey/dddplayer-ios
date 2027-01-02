import Foundation

/// Videos handed over by Lampa: what its `AndroidJS.openPlayer` gets.
/// The `X-DDD-*` headers of the page are a side channel for what Lampa has no field for (docs/ru/intent-api.md of the Android player).
/// Their maps are keyed by the index in Lampa's `playlist`; for a single video that is 0.
struct Playlist {
    struct Quality: Equatable { var name: String, url: String }
    struct Subtitles: Equatable { var name: String, url: String }

    /// The same video with another sound, each in its own stream and with its own qualities.
    struct Voiceover: Equatable {
        var id: String, name: String, url: String
        var selected = false
        var qualities: [Quality] = []
    }

    /// TMDB number for "Find subtitles": a film, or an episode when `season` and `episode` are set.
    struct TMDB: Equatable {
        var id: Int
        var season: Int?
        var episode: Int?
    }

    /// Music over the ending: `segments` is an address that tells where the ending is.
    struct Overlay: Equatable { var music: String, segments: String }

    struct Item {
        var url: String
        var title: String
        /// Lampa's key of the position.
        var hash: String?
        var position: Double
        var duration = 0.0
        var qualities: [Quality]
        var subtitles: [Subtitles]
        /// Of a video whose quality was chosen from its HLS master: the master, the same for all its qualities.
        var link: String { qualities.first { $0.name == HlsVariants.auto }?.url ?? url }
        var poster: String?
        /// The group of a channel in an M3U list.
        var group: String?
        /// Of the episode where the links are signed and change (X-DDD-Item-Keys): the settings are kept by it.
        var key: String?
        /// The app knows it when the player has no record of its own (X-DDD-Positions).
        var knownPosition = 0.0
        /// An address with the qualities of the episode (X-DDD-Quality-Sources).
        var qualitySource: String?
        /// An address with the voiceovers of the episode (X-DDD-Voiceover-Path).
        var voiceoverSource: String?
        var voiceovers: [Voiceover] = []
        var overlay: Overlay?
        var segments: [Player.Segment] = []
        var segmentURLs: [String] = []
        var aniskipURLs: [String] = []
        var audioNames: [String] = []
        var audioPick: Int?
        /// Its own instead of those of the playlist (the channels of an M3U list).
        var headers: [String: String]?
        var isLive = false
        var tmdb: TMDB?

        init(url: String, title: String, subtitles: [Subtitles] = []) {
            (self.url, self.title, position, qualities, self.subtitles) = (url, title, 0, [], subtitles)
        }
    }

    var items: [Item]
    var start: Int
    var headers: [String: String]
    /// Made by the app itself (folder, M3U, SMB, DLNA), not by a page: files are allowed, the positions go to the history.
    var isOwn = false

    init(items: [Item], start: Int = 0, headers: [String: String] = [:]) {
        self.items = items
        self.start = max(0, min(start, items.count - 1))
        self.headers = headers
        isOwn = true
    }

    init?(json: String, link: String) {
        guard let data = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:] else { return nil }
        let link = data["url"] as? String ?? link
        let all = (data["headers"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String ?? ($0 as? NSNumber)?.stringValue }
        // The headers with this prefix are for the player, not for the video's server
        headers = all.filter { !$0.key.lowercased().hasPrefix("x-ddd-") && $0.key.lowercased() != "content-length" }
        func header(_ name: String) -> Any? { all.first { $0.key.lowercased() == name }.flatMap { JSON.parse($0.value) } }
        let side = SideChannel(header)

        // The headers' indexes are those of Lampa's array, with or without the lines that are no videos
        let lines = data["playlist"] as? [[String: Any]] ?? []
        items = lines.enumerated().compactMap { index, line in Item(line).map { side.fill($0, at: index) } }
        if let index = items.firstIndex(where: { $0.url == link }) {
            start = index
        } else {
            // Without a playlist, or the video is not in it
            guard let item = Item(data.merging(["url": link]) { $1 }) else { return nil }
            items = [side.fill(item, at: 0)]
            start = 0
        }
        // Lampa keeps these in the video itself, not in its line of the playlist
        if let own = Item(data.merging(["url": link]) { $1 }) {
            if items[start].qualities.isEmpty { items[start].qualities = own.qualities }
            if items[start].subtitles.isEmpty { items[start].subtitles = own.subtitles }
            if items[start].hash == nil { (items[start].hash, items[start].position) = (own.hash, own.position) }
            if items[start].poster == nil { items[start].poster = own.poster }
        }
        // The film's name instead of the name of a file
        let card = data["card"] as? [String: Any] ?? data["movie"] as? [String: Any]
        if items.count == 1, let name = ["title", "name"].lazy.compactMap({ card?[$0] as? String }).first(where: { !$0.isEmpty }) {
            items[0].title = name
        }
        if items[start].poster == nil {
            items[start].poster = ["poster", "img", "poster_path"].lazy.compactMap { card?[$0] as? String }.first(where: Self.isWeb)
        }
        // The qualities of the playing video may come in a header when the fields have none
        if items[start].qualities.isEmpty {
            items[start].qualities = Self.qualities(header("x-ddd-quality"))
        }
        // The voiceovers' address is one for the whole playlist: it is the playing video's own address with another path
        let path = all.first { $0.key.lowercased() == "x-ddd-voiceover-path" }?.value
        for index in items.indices { items[index].voiceoverSource = Self.voiceoverSource(path, for: items[index].url) }
    }

    /// The page is not trusted with the app's own files.
    static func isWeb(_ link: String) -> Bool { ["http", "https"].contains(URL(string: link)?.scheme?.lowercased()) }

    /// From [{"name":"1080p","url":".."}], {"1080p":".."}, {"1080p":{"url":".."}}, or a string of such JSON.
    /// A JSON object has no order, so its qualities are sorted from the highest.
    static func qualities(_ value: Any?) -> [Quality] {
        var seen = Set<String>()
        return allQualities(value).filter { seen.insert($0.url).inserted }
    }

    private static func allQualities(_ value: Any?) -> [Quality] {
        switch value {
        case let text as String: return allQualities(JSON.parse(text))
        case let array as [Any]:
            return array.compactMap { item in
                if let link = item as? String { return isWeb(link) ? Quality(name: "", url: link) : nil }
                guard let entry = item as? [String: Any], let link = (entry["url"] ?? entry["link"]) as? String, isWeb(link) else { return nil }
                return Quality(name: (entry["name"] ?? entry["label"]) as? String ?? "", url: link)
            }.enumerated().map { Quality(name: $0.element.name.isEmpty ? "Quality \($0.offset + 1)" : $0.element.name, url: $0.element.url) }
        case let map as [String: Any]:
            return map.compactMap { name, value in
                let entry = value as? [String: Any]
                guard let link = value as? String ?? (entry?["url"] ?? entry?["link"]) as? String, isWeb(link) else { return nil }
                return Quality(name: entry?["label"] as? String ?? name, url: link)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        default: return []
        }
    }

    /// `https://site/play.m3u8?q=1080` with the path `/voiceovers` is `https://site/voiceovers?q=1080`.
    static func voiceoverSource(_ path: String?, for link: String) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), path.hasPrefix("/"), !path.hasPrefix("//"), isWeb(link),
              var components = URLComponents(string: link) else { return nil }
        // The path comes as it stands in the address, already encoded
        components.percentEncodedPath = path
        return components.string
    }
}

/// The maps of the `X-DDD-*` headers by the index of the video.
private struct SideChannel {
    var keys: [Int: String] = [:]
    var positions: [Int: Double] = [:]
    var overlays: [Int: Playlist.Overlay] = [:]
    var audio: [Int: (names: [String], pick: Int?)] = [:]
    var ids: [Int: Playlist.TMDB] = [:]
    var sources: [Int: String] = [:]
    var inlineQualities: [Int: [Playlist.Quality]] = [:]
    var segments: [Int: (ready: [Player.Segment], urls: [String], aniskip: [String])] = [:]

    init(_ header: (String) -> Any?) {
        func map(_ name: String) -> [(Int, Any)] {
            (header(name) as? [String: Any] ?? [:]).compactMap { key, value in Int(key).map { ($0, value) } }
        }
        for (index, value) in map("x-ddd-item-keys") {
            if let key = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty { keys[index] = key }
        }
        for (index, value) in map("x-ddd-positions") {
            // Milliseconds
            if let ms = JSON.double(value), ms > 0 { positions[index] = ms / 1000 }
        }
        for (index, value) in map("x-ddd-audio-overlay") {
            let entry = value as? [String: Any]
            let music = entry?["music"] as? String ?? "", segments = entry?["segments"] as? String ?? ""
            if Playlist.isWeb(music), Playlist.isWeb(segments) { overlays[index] = .init(music: music, segments: segments) }
        }
        for (index, value) in map("x-ddd-audio") {
            guard let entry = value as? [String: Any] else { continue }
            let names = (entry["names"] as? [Any] ?? []).map { $0 as? String ?? "" }
            let pick = JSON.int(entry["pick"]).flatMap { $0 >= 0 ? $0 : nil }
            if names.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) || pick != nil { audio[index] = (names, pick) }
        }
        for (index, value) in map("x-ddd-ids") {
            guard let entry = value as? [String: Any], let id = JSON.int(entry["tmdb"]), id > 0 else { continue }
            let season = JSON.int(entry["season"]), episode = JSON.int(entry["episode"])
            // A show without its episode is left to the search by name
            if entry["type"] as? String == "movie" { ids[index] = .init(id: id) } else if let season, let episode, season >= 0, episode > 0 {
                ids[index] = .init(id: id, season: season, episode: episode)
            }
        }
        for (index, value) in map("x-ddd-quality-sources") {
            if let address = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty {
                if Playlist.isWeb(address) { sources[index] = address }
            } else if value is [Any] {
                let list = Playlist.qualities(value)
                if !list.isEmpty { inlineQualities[index] = list }
            }
        }
        for (index, value) in map("x-ddd-segments") {
            let source: (ready: [Player.Segment], urls: [String], aniskip: [String])
            switch value {
            case let array as [Any]: source = (SkipSegments.parseInline(array), [], [])
            case is String: source = ([], JSON.webURLs(value), [])
            case let entry as [String: Any]:
                source = (SkipSegments.parseInline(entry["segments"] as? [Any] ?? []), JSON.webURLs(entry["url"]), JSON.webURLs(entry["aniskip"]))
            default: continue
            }
            if !source.ready.isEmpty || !source.urls.isEmpty || !source.aniskip.isEmpty { segments[index] = source }
        }
    }

    func fill(_ item: Playlist.Item, at index: Int) -> Playlist.Item {
        var item = item
        item.key = keys[index]
        item.knownPosition = positions[index] ?? 0
        item.overlay = overlays[index]
        (item.audioNames, item.audioPick) = audio[index] ?? ([], nil)
        item.tmdb = ids[index]
        item.qualitySource = sources[index]
        if let list = inlineQualities[index] { item.qualities = list }
        (item.segments, item.segmentURLs, item.aniskipURLs) = segments[index] ?? ([], [], [])
        return item
    }
}

private extension Playlist.Item {
    init?(_ data: [String: Any]) {
        guard let url = data["url"] as? String, Playlist.isWeb(url) else { return nil }
        self.url = url
        title = data["title"] as? String ?? ""
        let timeline = data["timeline"] as? [String: Any]
        hash = timeline?["hash"].map { "\($0)" }
        let percent = JSON.double(timeline?["percent"]) ?? 0
        // Watched to the end: from the beginning
        position = percent >= 95 ? 0 : max(0, JSON.double(timeline?["time"]) ?? 0)
        qualities = Playlist.qualities(data["ddd_quality"] ?? data["quality"])
        subtitles = (data["subtitles"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let url = entry["url"] as? String, Playlist.isWeb(url) else { return nil }
            return Playlist.Subtitles(name: entry["label"] as? String ?? "", url: url)
        }
        poster = ["poster", "thumbnail", "img"].lazy.compactMap { data[$0] as? String }.first(where: Playlist.isWeb)
    }
}
