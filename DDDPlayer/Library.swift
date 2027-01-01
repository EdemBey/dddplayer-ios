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

enum Library {
    private static let key = "history"
    private static let limit = 50

    static var history: [HistoryEntry] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(Array(newValue.prefix(limit))), forKey: key) }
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
