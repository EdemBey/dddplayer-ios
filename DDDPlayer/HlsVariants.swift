import Foundation

/// The variants of an HLS master playlist as the qualities of a video that Lampa gave none for.
/// The engine plays the variant of the highest bandwidth and has no call to choose another (its ingest readers take
/// `max(by: bandwidth)`), so a chosen variant is opened by its own playlist.
enum HlsVariants {
    static let auto = "Auto"

    /// A link to a playlist is worth a request; a link to a video is not.
    static func mayBeMaster(_ link: String) -> Bool {
        Playlist.isWeb(link) && URL(string: link)?.path.lowercased().hasSuffix(".m3u8") == true
    }

    /// "Auto" (the master itself) and the variants, one for each height, the fastest of its height.
    /// Empty: not a master, fewer than two variants, or the sound or the subtitles are files of their own
    /// (EXT-X-MEDIA with a URI): a variant alone would lose them.
    static func qualities(_ text: String, master: URL) -> [Playlist.Quality] {
        let lines = text.drop { $0 == "\u{FEFF}" }.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first?.hasPrefix("#EXTM3U") == true else { return [] }
        var variants: [(bandwidth: Int, height: Int?, name: String, url: String)] = []
        var pending: [String: String]?
        for line in lines {
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attributes = attributes(of: line)
                if ["AUDIO", "SUBTITLES"].contains(attributes["TYPE"]?.uppercased()), attributes["URI"] != nil { return [] }
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pending = attributes(of: line)
            } else if !line.hasPrefix("#"), !line.isEmpty, let attributes = pending {
                pending = nil
                guard let url = URL(string: line, relativeTo: master)?.absoluteURL, Playlist.isWeb(url.absoluteString) else { continue }
                let bandwidth = Int(attributes["BANDWIDTH"] ?? "") ?? 0
                let size = (attributes["RESOLUTION"] ?? "").split(separator: "x").compactMap { Int($0) }
                let height = size.count == 2 ? size[1] : nil
                let name = height.map { PlayerLogic.pictureName(width: size[0], height: $0) } ?? "\(bandwidth / 1000) kbps"
                variants.append((bandwidth, height, name, url.absoluteString))
            }
        }
        // One of a height: the same picture at another bitrate or codec is no choice for a viewer
        var seen = Set<String>()
        // A variant with no picture is the sound alone when the others have one
        let list = variants.filter { $0.height != nil || !variants.contains { $0.height != nil } }.sorted { $0.bandwidth > $1.bandwidth }.filter { seen.insert($0.name).inserted }
        guard list.count > 1 else { return [] }
        return [Playlist.Quality(name: auto, url: master.absoluteString)] + list.map { Playlist.Quality(name: $0.name, url: $0.url) }
    }

    /// `BANDWIDTH=1,RESOLUTION=1x2,URI="a,b"` as a map; the quotes are removed.
    private static func attributes(of line: String) -> [String: String] {
        let text = line.drop { $0 != ":" }.dropFirst()
        var result: [String: String] = [:]
        var (key, value, inQuotes, inValue) = ("", "", false, false)
        func finish() {
            if !key.isEmpty { result[key.trimmingCharacters(in: .whitespaces).uppercased()] = value }
            (key, value, inValue) = ("", "", false)
        }
        for character in text {
            if character == "\"" { inQuotes.toggle() } else if character == ",", !inQuotes { finish() } else if character == "=", !inValue, !inQuotes { inValue = true } else if inValue { value.append(character) } else { key.append(character) }
        }
        finish()
        return result
    }
}
