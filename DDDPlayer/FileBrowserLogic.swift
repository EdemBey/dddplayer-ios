import Foundation

/// One row of a folder browser.
struct FileEntry: Equatable, Sendable {
    let name: String
    let path: String
    let isDirectory: Bool
    var size: Int64 = 0

    var isVideo: Bool { !isDirectory && FileBrowserLogic.isVideo(name) }
    var isPlaylist: Bool { !isDirectory && FileBrowserLogic.isPlaylist(name) }
}

/// Which files a folder shows and in what order.
enum FileBrowserLogic {
    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mts", "mpg", "mpeg", "vob",
        "wmv", "flv", "3gp", "3gpp", "ogv", "divx",
    ]
    private static let playlistExtensions: Set<String> = ["m3u", "m3u8"]

    private static func fileExtension(_ name: String) -> String {
        name.split(separator: ".", omittingEmptySubsequences: false).dropFirst().last?.lowercased() ?? ""
    }

    static func isVideo(_ name: String) -> Bool { videoExtensions.contains(fileExtension(name)) }
    static func isPlaylist(_ name: String) -> Bool { playlistExtensions.contains(fileExtension(name)) }

    /// Folders (except hidden), videos and playlists. Folders first, then by name with numbers in order.
    static func visibleEntries(_ entries: [FileEntry]) -> [FileEntry] {
        entries
            .filter { !$0.name.hasPrefix(".") && ($0.isDirectory || $0.isVideo || $0.isPlaylist) }
            .sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return naturalCompare(a.name, b.name) == .orderedAscending
            }
    }

    /// "s1e2" < "s1e10", "Серия 2" < "Серия 10", case-insensitive.
    static func naturalCompare(_ a: String, _ b: String) -> ComparisonResult {
        a.localizedStandardCompare(b)
    }

    /// "734 B", "12.4 MB", "3.1 GB".
    static func formatSize(_ bytes: Int64, units: [String]) -> String {
        guard !units.isEmpty else { return "\(bytes)" }
        if bytes < 1024 { return "\(bytes) \(units[0])" }
        var value = Double(bytes)
        var unit = 0
        while value >= 1024 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return String(format: "%.1f %@", value, units[unit])
    }

    static let sizeUnits = ["B", "KB", "MB", "GB", "TB"]
}
