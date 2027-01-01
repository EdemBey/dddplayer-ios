import Foundation

/// A playlist saved on the start screen: name by the user and an M3U/IPTV link.
struct SavedPlaylist: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var url: String
}

enum SavedPlaylists {
    private static let key = "playlists"

    static var list: [SavedPlaylist] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([SavedPlaylist].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func put(_ playlist: SavedPlaylist) {
        var all = list
        if let index = all.firstIndex(where: { $0.id == playlist.id }) {
            all[index] = playlist
        } else {
            all.append(playlist)
        }
        list = all
    }

    static func remove(_ id: String) { list = list.filter { $0.id != id } }
}

enum DlnaServers {
    private static let key = "dlna_servers"

    /// Servers added by address, kept on the start screen even when discovery finds nothing.
    static var saved: [DlnaServer] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([DlnaServer].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func put(_ server: DlnaServer) {
        var all = saved
        if let index = all.firstIndex(where: { $0.controlUrl == server.controlUrl || $0.location == server.location }) {
            all[index] = server
        } else {
            all.append(server)
        }
        saved = all
    }

    static func remove(_ server: DlnaServer) {
        saved = saved.filter { $0.controlUrl != server.controlUrl && $0.location != server.location }
    }
}

/// Continue watching entries from playlists (M3U, DLNA, folder) the Player does not put into `Library.history`.
enum HomeHistory {
    private static let extraKey = "home_extra_history"
    private static let postersKey = "home_posters"
    private static let posterLimit = 300

    static var extra: [HistoryEntry] {
        get { UserDefaults.standard.data(forKey: extraKey).flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(Array(newValue.prefix(50))), forKey: extraKey) }
    }

    private static var posters: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: postersKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(Array(newValue).suffix(posterLimit).reduce(into: [String: String]()) { $0[$1.key] = $1.value }, forKey: postersKey) }
    }

    static func key(_ source: Source) -> String {
        if case .link(let link) = source { return link }
        return (try? JSONEncoder().encode(source)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func rememberPoster(_ poster: String, for url: String) {
        guard !poster.isEmpty else { return }
        var all = posters
        all[url] = poster
        posters = all
    }

    static func poster(for source: Source) -> String? {
        posters[key(source)]
    }

    /// Saves the current position of a playlist item as a Continue watching row.
    static func record(url: String, title: String, position: Double, duration: Double) {
        guard !url.isEmpty, position > 0 || duration > 0 else { return }
        let source = Source.link(url)
        var entry = extra.first { $0.source == source } ?? HistoryEntry(source: source, title: title)
        entry.title = title
        entry.watched(file: 0, title: title, position: position, duration: duration)
        var all = extra.filter { $0.source != source }
        all.insert(entry, at: 0)
        extra = all
    }

    static func remove(_ source: Source) { extra = extra.filter { $0.source != source } }

    static func clear() { extra = [] }
}

extension Playlist {
    /// Playlist built by the start screen (M3U, folder, DLNA).
    init(items: [Playlist.Item], start: Int = 0, headers: [String: String] = [:]) {
        self.items = items
        self.start = max(0, min(start, items.count - 1))
        self.headers = headers
    }

    /// Converts parsed M3U entries; the selected entry's options become the request headers.
    static func fromM3u(_ entries: [M3uItem], start: Int) -> Playlist {
        let items = entries.map { entry in
            Item(
                url: entry.url,
                title: entry.title ?? HomeLogic.defaultStreamTitle(entry.url),
                hash: nil,
                position: 0,
                qualities: [],
                subtitles: []
            )
        }
        let headers = entries.indices.contains(start) ? entries[start].headers : [:]
        return Playlist(items: items, start: start, headers: headers)
    }
}

/// Keeps a picked folder reachable while its videos play (iOS folder playback).
enum FolderScope {
    private static var active: [URL] = []

    @MainActor
    static func keep(_ url: URL) {
        if url.startAccessingSecurityScopedResource() {
            active.append(url)
        }
    }
}
