import Foundation

/// A subtitle file picked by the user (Files, iCloud, a drive): a copy that the player reads after the access is over.
enum SubtitleFile {
    static let extensions: Set<String> = ["srt", "ass", "ssa", "vtt"]
    private static let maxBytes = 5 * 1024 * 1024

    /// The copy in the caches, in UTF-8; nil for another format, a big file or one that cannot be read.
    static func importFile(_ url: URL) -> URL? {
        guard extensions.contains(url.pathExtension.lowercased()) else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Coordinated: a file of iCloud is downloaded first
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: nil) { data = try? Data(contentsOf: $0) }
        guard let data, data.count <= maxBytes else { return nil }
        // A folder of its own: two files may have one name
        let folder = URL.cachesDirectory.appending(path: "subtitles/\(UUID().uuidString)")
        let copy = folder.appending(path: url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try utf8(data).write(to: copy)
        } catch { return nil }
        return copy
    }

    /// Old Russian subtitles are in windows-1251 and the engine reads such text only when the track names its language.
    /// UTF-8 and UTF-16 stay as they are, as do the other encodings, which the engine takes by its own rules.
    /// shortcut: only windows-1251 is told apart (the words that have no ASCII letters and few bytes below 0xC0); Chinese and others need statistics.
    static func utf8(_ data: Data) -> Data {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) || String(data: data, encoding: .utf8) != nil { return data }
        var (high, letters, whole, mixed, ascii) = (0, 0, 0, 0, 0)
        var wordHigh = 0
        func endWord() {
            if wordHigh > 0 { if ascii == 0 && wordHigh > 1 { whole += 1 } else { mixed += 1 } }
            (wordHigh, ascii) = (0, 0)
        }
        for byte in data {
            if byte >= 0x80 {
                high += 1
                wordHigh += 1
                // The letters of windows-1251, with Ё, ё and the Ukrainian ones
                if byte >= 0xC0 || [0xA8, 0xB8, 0xAA, 0xBA, 0xAF, 0xBF, 0xB2, 0xB3, 0xA5, 0xB4].contains(byte) { letters += 1 }
            } else if (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A {
                ascii += 1
            } else {
                endWord()
            }
        }
        endWord()
        guard high > 0, letters * 100 >= high * 85, whole > mixed * 2, let text = String(data: data, encoding: .windowsCP1251) else { return data }
        return Data(text.utf8)
    }
}
