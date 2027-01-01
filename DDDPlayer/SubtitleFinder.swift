import AetherEngine
import Foundation

/// Subtitle files next to a video: `movie.mkv` takes `movie.srt`, `movie.ru.srt` and `movie.eng.forced.ass`.
/// Only for a file whose folder the app may read: the picker of Files gives access to the one file, then the list is empty.
enum SubtitleFinder {
    static let extensions: Set<String> = ["srt", "vtt", "ass", "ssa", "sup"]

    static func sidecars(of video: URL) -> [ExternalSubtitleTrack] {
        guard video.isFileURL else { return [] }
        let base = video.deletingPathExtension().lastPathComponent
        let files = (try? FileManager.default.contentsOfDirectory(at: video.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { extensions.contains($0.pathExtension.lowercased()) && $0.lastPathComponent.lowercased().hasPrefix(base.lowercased() + ".") }
            .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
            .map { file in
                // The middle of the name is the name of the track: movie.ru.srt is "ru", movie.srt has none
                let tag = String(file.deletingPathExtension().lastPathComponent.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let words = tag.split { !$0.isLetter }.map { String($0).lowercased() }
                let language = words.lazy.compactMap { TrackLogic.primaryLanguage($0) }.first { SubtitleLanguages.find($0) != nil }
                return ExternalSubtitleTrack(url: file, name: tag.isEmpty ? file.lastPathComponent : tag, language: language, isForced: words.contains("forced"))
            }
    }
}
