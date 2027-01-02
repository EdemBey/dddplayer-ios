import Foundation

/// Port of the parts of the Android player's TorrentLogic that iOS needs.
public enum TorrentLogic {
    /// Added to every public torrent (TorrServer's list, without the .local one: iOS asks for the local network).
    static let defaultTrackers = [
        "http://bt4.t-ru.org/ann?magnet",
        "http://retracker.mgts.by:80/announce",
        "http://tracker.city9x.com:2710/announce",
        "http://tracker.electro-torrent.pl:80/announce",
        "http://tracker.internetwarriors.net:1337/announce",
        "http://tracker2.itzmx.com:6961/announce",
        "udp://opentor.org:2710",
        "udp://public.popcorn-tracker.org:6969/announce",
        "udp://tracker.opentrackr.org:1337/announce",
        "http://bt.svao-ix.ru/announce",
        "udp://explodie.org:6969/announce",
    ]

    public static let defaultMaxPeers = 60
    /// 0 is "Auto" (`TorrentPeerTuner`).
    public static let maxPeersOptions = [0, 30, defaultMaxPeers, 100, 200]

    static let trackerListURL = URL(string: "https://cdn.jsdelivr.net/gh/ngosang/trackerslist@master/trackers_best_ip.txt")!

    static func parseTrackerList(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("udp://") || $0.hasPrefix("http://") || $0.hasPrefix("https://") }
    }

    /// The folder with the torrent's files on the server that answered for `path`, nil if the seed has not redirected.
    static func webSeedRoot(_ answered: URL, path: String, seed: URL) -> String? {
        guard answered.absoluteString != seed.appending(path: path).absoluteString else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard answered.query == nil, answered.pathComponents.suffix(parts.count) == parts[...] else { return nil }
        return parts.reduce(answered) { url, _ in url.deletingLastPathComponent() }.absoluteString
    }

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mts", "mpg", "mpeg", "vob", "wmv", "flv", "3gp",
        "3gpp", "ogv", "divx",
    ]

    public static func isVideo(_ path: String) -> Bool {
        videoExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    public static func isMagnet(_ link: String) -> Bool { link.lowercased().hasPrefix("magnet:") }

    public static func isTorrentFile(_ url: URL) -> Bool { url.pathExtension.lowercased() == "torrent" }

    /// Name of a file without its folders and extension.
    public static func title(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The videos of a torrent in natural order (episode 2 before episode 10).
    static func videos(_ files: [TorrentFile]) -> [TorrentFile] {
        files.filter { isVideo($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

public struct TorrentFile: Identifiable, Hashable, Sendable {
    public let id: Int
    public let path: String
    public let size: Int64
    public var title: String { TorrentLogic.title(path) }
}
