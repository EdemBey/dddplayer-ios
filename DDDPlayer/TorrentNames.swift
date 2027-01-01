import Foundation

/// The names of a torrent's videos and the file a magnet link points at (TorrentLogic.kt of the Android player).
enum TorrentNames {
    private static let heading = try! NSRegularExpression(pattern: #"^(.*?)\s*·\s*[SsСс](\d+)\s*[EeЕе](\d+)\s*$"#)
    private static let episodeInName = try! NSRegularExpression(pattern: #"(?i)(?:^|[^a-z0-9])s(\d{1,2})[ ._-]*e(\d{1,3})(?!\d)"#)

    /// The file of `so=` in a magnet link: one number; a list or a range is no file.
    static func magnetFileIndex(_ magnet: String) -> Int? {
        guard let query = magnet.split(separator: "?", maxSplits: 1).dropFirst().first else { return nil }
        let value = query.split(separator: "&").lazy.compactMap { part -> Substring? in
            let pair = part.split(separator: "=", maxSplits: 1)
            return pair.count == 2 && pair[0].lowercased() == "so" ? pair[1] : nil
        }.first
        return value.flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
    }

    /// The titles of the videos of a torrent, by their file names. A single video takes the title of the caller (Lampa's name
    /// of the film) when it is a real one; a pack keeps the file names unless the caller gave a clean heading of an episode
    /// ("Show · S1 E2"): then every file with an episode number gets the same heading with its own season and episode.
    static func titles(caller: String?, files names: [String]) -> [String] {
        func bare(_ name: String) -> String { (name as NSString).deletingPathExtension }
        let raw = caller?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isMagnet = raw.lowercased().hasPrefix("magnet:") || raw.lowercased().contains("urn:btih")
        if names.count == 1 {
            let title = raw.lowercased().hasSuffix(".torrent") ? String(raw.dropLast(".torrent".count)) : raw
            return [title.isEmpty || title == names[0] || isMagnet ? bare(names[0]) : title]
        }
        func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String { (text as NSString).substring(with: match.range(at: index)) }
        let head = heading.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw))
        guard !isMagnet, let head, case let base = group(head, 1, in: raw).trimmingCharacters(in: .whitespaces), !base.isEmpty else { return names.map(bare) }
        return names.map { name in
            guard let episode = episodeInName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                  let season = Int(group(episode, 1, in: name)), let number = Int(group(episode, 2, in: name)) else { return bare(name) }
            return "\(base) · S\(season) E\(number)"
        }
    }
}
