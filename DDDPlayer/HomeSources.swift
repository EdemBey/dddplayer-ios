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

/// Posters of the videos in "Continue watching": the history itself has none.
enum HomePosters {
    private static let key = "home_posters"
    private static let limit = 300

    static func remember(_ posters: [String: String]) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        all.merge(posters) { $1 }
        // shortcut: over the limit any old ones go, not the oldest; keep dates if posters vanish too early
        for old in all.keys.filter({ posters[$0] == nil }).prefix(max(0, all.count - limit)) { all[old] = nil }
        UserDefaults.standard.set(all, forKey: key)
    }

    /// The poster in the JSON of a card of Lampa: a link, or the path of a picture of TMDB.
    static func poster(in json: [String: Any]?) -> String? {
        let card = json?["movie"] as? [String: Any] ?? json?["card"] as? [String: Any]
        for object in [json, card] {
            for key in ["poster", "img", "poster_path"] {
                guard let value = object?[key] as? String else { continue }
                if Playlist.isWeb(value) { return value }
                if key == "poster_path", value.hasPrefix("/") { return "https://image.tmdb.org/t/p/w342" + value }
            }
        }
        return nil
    }

    static func poster(for source: Source) -> String? {
        guard case .link(let link) = source else { return nil }
        return (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[link]
    }
}

extension Playlist {
    /// Converts parsed M3U entries, each with its own headers.
    static func fromM3u(_ entries: [M3uItem], start: Int) -> Playlist {
        let items = entries.map { entry -> Item in
            var item = Item(url: entry.url, title: entry.title ?? HomeLogic.defaultStreamTitle(entry.url))
            (item.poster, item.group) = (entry.poster?.absoluteString, entry.group)
            (item.headers, item.isLive) = (entry.headers, entry.isLive)
            return item
        }
        return Playlist(items: items, start: start)
    }
}

/// Keeps a picked folder reachable while its videos play (iOS folder playback).
/// shortcut: until the app quits; release it with the player's session if many folders are opened in one run
enum FolderScope {
    private static var active: [URL] = []

    @MainActor
    static func keep(_ url: URL) {
        if !active.contains(url), url.startAccessingSecurityScopedResource() {
            active.append(url)
        }
    }
}
