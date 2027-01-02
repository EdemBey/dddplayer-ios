import CryptoKit
import Foundation
import Torrent

/// Where a video comes from; stored in the history to open it again.
enum Source: Codable, Hashable {
    case link(String)            // http(s) or magnet
    case file(bookmark: Data)    // a video picked in Files
    case torrentFile(String)     // a copy of a .torrent file in `Library.torrentFiles`

    /// Links come from other apps too (`ddd://play`), so only protocols the player needs are let through.
    init?(link: String) {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TorrentLogic.isMagnet(link) || ["http", "https"].contains(URL(string: link)?.scheme?.lowercased()) else { return nil }
        self = .link(link)
    }

    /// A torrent has its own section of the history.
    var isTorrent: Bool {
        switch self {
        case .torrentFile: return true
        case .link(let link): return TorrentLogic.isMagnet(link) || URL(string: link).map(TorrentLogic.isTorrentFile) == true
        case .file: return false
        }
    }

    /// Where the picked video is now.
    var fileURL: URL? {
        guard case .file(let bookmark) = self else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
    }

    /// A file from the document picker or another app.
    init(file url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        self = TorrentLogic.isTorrentFile(url)
            ? .torrentFile(try Library.keepTorrentFile(Data(contentsOf: url)))
            : .file(bookmark: try url.bookmarkData())
    }
}

/// `ddd://play?url=<link>&title=<title>`: the counterpart of the Android player's Intent.
struct PlayRequest: Equatable {
    var link: String
    var title: String?

    init?(_ url: URL) {
        if url.scheme?.lowercased() == "magnet" {
            link = url.absoluteString
            return
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard url.scheme?.lowercased() == "ddd", let link = items.first(where: { $0.name == "url" })?.value else { return nil }
        self.link = link
        title = items.first { $0.name == "title" }?.value
    }
}

/// A video of the list that the entry was watched in: enough to build the list again.
struct HistoryItem: Codable, Equatable {
    /// The name of a file of the entry's folder; the link of anything else.
    var url: String
    var title: String
    var poster: String?
    var headers: [String: String]?
    var isLive: Bool?
    var subtitles: [String]?
}

/// "Continue watching".
struct HistoryEntry: Codable, Identifiable, Equatable {
    var source: Source
    var title: String
    /// The last watched file of a torrent, 0 for a single video.
    var file = 0
    var positions: [Int: Double] = [:]
    var duration: Double = 0
    /// Of a channel from a list: it does not open without them.
    var headers: [String: String]?
    var isLive: Bool?
    /// The list of the folder, the network folder, the server or the M3U list: the next videos after the resume.
    /// Only a part of it around the video, the history lives in UserDefaults (1 MB on Apple TV). All are optional: an older history has none.
    var items: [HistoryItem]?
    /// The video in `items`.
    var start: Int?
    /// A folder on the device whose files `items` name.
    var folder: Data?
    var poster: String?
    var id: Source { source }

    var progress: Double { duration > 0 ? min(1, (positions[file] ?? 0) / duration) : 0 }

    mutating func watched(file: Int, title: String, position: Double, duration: Double) {
        self.file = file
        self.title = title
        self.duration = duration
        // The credits count as watched: the next time it starts from the beginning
        positions[file] = position < duration * 0.95 ? position : 0
    }
}

extension HistoryEntry {
    static let itemLimit = 50

    /// Remembers the list around the video number `index`: the history is bounded, a list of channels may have thousands.
    mutating func keep(_ playlist: [Playlist.Item], at index: Int, limit: Int = itemLimit) {
        guard playlist.indices.contains(index) else { return }
        // Not the pictures that are inside the list itself (data:)
        poster = playlist[index].poster.flatMap { Playlist.isWeb($0) ? $0 : nil } ?? poster
        let first = max(0, min(index - limit / 5, playlist.count - limit))
        let part = playlist[first..<min(playlist.count, first + limit)]
        // Files are kept by name, so all of them must lie in one folder
        let folders = Set(part.map { URL(string: $0.url).flatMap { $0.isFileURL ? $0.deletingLastPathComponent().path : nil } })
        guard folders.count == 1 else { return (items, start) = (nil, nil) }
        items = part.map { item in
            let url = URL(string: item.url)
            return HistoryItem(url: url?.isFileURL == true ? url?.lastPathComponent ?? item.url : item.link, title: item.title, poster: item.poster.flatMap { Playlist.isWeb($0) ? $0 : nil },
                               headers: item.headers?.isEmpty == false ? item.headers : nil, isLive: item.isLive ? true : nil,
                               subtitles: item.subtitles.isEmpty ? nil : item.subtitles.prefix(4).map(\.url))
        }
        start = index - first
    }

    /// The list the video was watched in; `folder` is where the files are now.
    func playlist(folder: URL?) -> Playlist? {
        // Names of files mean nothing without their folder
        guard let items, let start, items.indices.contains(start), folder != nil || items[start].url.contains("://") else { return nil }
        let list = items.map { entry -> Playlist.Item in
            let link = folder.map { $0.appending(path: entry.url).absoluteString } ?? entry.url
            let video = URL(string: link)?.lastPathComponent ?? ""
            let base = (video as NSString).deletingPathExtension
            var item = Playlist.Item(url: link, title: entry.title, subtitles: (entry.subtitles ?? []).map { file in
                Playlist.Subtitles(name: SmbLogic.subtitleTag(URL(string: file)?.lastPathComponent ?? file, base: base), url: file)
            })
            item.poster = entry.poster
            (item.headers, item.isLive) = (entry.headers, entry.isLive ?? false)
            return item
        }
        return Playlist(items: list, start: start)
    }
}

enum Library {
    private static let key = "history"
    private static let limit = 50
    static let sizeLimit = 300_000

    static var history: [HistoryEntry] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? [] }
        set {
            UserDefaults.standard.set(encoded(Array(newValue.prefix(limit))), forKey: key)
        }
    }

    /// Apple TV ends an app with over 1 MB in UserDefaults: when the history is big, its oldest entries lose their lists.
    static func encoded(_ entries: [HistoryEntry]) -> Data? {
        var lists = entries.map { $0.items.flatMap { try? JSONEncoder().encode($0).count } ?? 0 }.reduce(into: [Int]()) { $0.append(($0.last ?? 0) + $1) }[...]
        var all = entries
        while let sum = lists.popLast(), sum > sizeLimit { all[lists.count].items = nil }
        return try? JSONEncoder().encode(all)
    }

    /// Apple TV gives apps no permanent storage except for UserDefaults.
    static var torrentFiles: URL {
        #if os(tvOS)
        URL.cachesDirectory.appending(path: "torrent-files")
        #else
        URL.applicationSupportDirectory.appending(path: "torrent-files")
        #endif
    }

    /// Keeps a copy and returns its name.
    static func keepTorrentFile(_ data: Data) throws -> String {
        // Bencode of a dictionary; a tracker that wants a login answers with a page
        guard data.first == UInt8(ascii: "d") else { throw TorrentError(errorDescription: String(localized: "This is not a torrent file. The site may require signing in.")) }
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + ".torrent"
        try FileManager.default.createDirectory(at: torrentFiles, withIntermediateDirectories: true)
        try data.write(to: torrentFiles.appending(path: name), options: .atomic)
        return name
    }
}
