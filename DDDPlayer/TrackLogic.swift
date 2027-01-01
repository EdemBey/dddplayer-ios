import AetherEngine
import Foundation

/// Which audio and subtitle track to turn on, and how to find the same one in the next video (TrackLogic.kt).
enum TrackLogic {
    /// What to select among subtitles: nothing, or a track.
    enum Subtitles: Equatable {
        case off
        case track(TrackInfo)
    }

    // MARK: - Languages

    // ISO 639-2 bibliographic codes that differ from the terminologic ones
    private static let bibliographic = ["ger": "de", "fre": "fr", "chi": "zh", "cze": "cs", "dut": "nl", "gre": "el", "ice": "is",
                                        "mac": "mk", "may": "ms", "per": "fa", "rum": "ro", "slo": "sk", "tib": "bo", "wel": "cy",
                                        "arm": "hy", "baq": "eu", "bur": "my", "geo": "ka", "alb": "sq", "mao": "mi"]

    /// "ru", "rus" and "ru-RU" are the same; nil for no language (`und`, `ext`, empty).
    static func primaryLanguage(_ code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !code.isEmpty else { return nil }
        let primary = String(code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
        guard !primary.isEmpty, primary != "und", primary != "ext" else { return nil }
        if primary.count == 3 {
            return bibliographic[primary] ?? Locale.LanguageCode(primary).identifier(.alpha2) ?? primary
        }
        return primary
    }

    static func sameLanguage(_ a: String?, _ b: String?) -> Bool {
        guard let a = primaryLanguage(a), let b = primaryLanguage(b) else { return false }
        return a == b
    }

    /// The codes of the setting: "" is as in the file (none), "device" the system's languages, else one code.
    static func preferredLanguages(_ setting: String) -> [String] {
        switch setting {
        case "": return []
        case "device": return Locale.preferredLanguages.compactMap { primaryLanguage($0) }
        default: return [setting]
        }
    }

    // MARK: - Audio

    /// To choose the same track in other videos: the name, the language, the codec and the channels.
    static func audioSignature(_ track: TrackInfo) -> String {
        [track.name.trimmingCharacters(in: .whitespacesAndNewlines), track.language ?? "und", track.codec, String(track.channels)]
            .joined(separator: "|").replacingOccurrences(of: "\n", with: " ")
    }

    /// The first of the signatures that a track has: the playlist's own choice, then the most used ones.
    static func rememberedAudio(_ tracks: [TrackInfo], signatures: [String]) -> TrackInfo? {
        for signature in signatures {
            if let track = tracks.first(where: { audioSignature($0) == signature }) { return track }
        }
        return nil
    }

    // MARK: - Subtitles

    /// For the next videos of the playlist: the name, the language, the kind (forced or full) and the number
    /// among the subtitles, counted from 1. `nil`: turned off.
    static let subtitlesOffSignature = "off"

    static func subtitleSignature(_ subtitles: Subtitles, in tracks: [TrackInfo]) -> String {
        guard case .track(let track) = subtitles else { return subtitlesOffSignature }
        let number = (tracks.firstIndex { $0.id == track.id } ?? 0) + 1
        return [name(track), track.language ?? "und", kind(track), String(number)].joined(separator: "|")
    }

    /// By the signature: the same track entirely, then by the name (the number may have moved), then the same number among
    /// those of the language and kind (the names of the series differ), then the first of the language and kind.
    static func findSubtitles(_ tracks: [TrackInfo], signature: String) -> Subtitles? {
        if signature == subtitlesOffSignature { return .off }
        // The name may have a "|": the language, the kind and the number are taken from the end
        let parts = signature.components(separatedBy: "|")
        guard parts.count >= 4, let number = Int(parts[parts.count - 1]) else { return nil }
        let kind = parts[parts.count - 2], language = parts[parts.count - 3]
        let name = parts.dropLast(3).joined(separator: "|")
        func same(_ name: String?, _ number: Int?) -> TrackInfo? {
            tracks.enumerated().first { index, track in
                // Tracks without a known language (und, ext) only match each other
                let languageMatches = sameLanguage(track.language, language) || (primaryLanguage(track.language) == nil && primaryLanguage(language) == nil)
                return languageMatches && self.kind(track) == kind && (number == nil || index + 1 == number) && (name == nil || self.name(track) == name)
            }?.element
        }
        return (same(name, number) ?? same(name, nil) ?? same(nil, number) ?? same(nil, nil)).map { .track($0) }
    }

    /// For the setting "subtitle auto mode", when a video is loaded: 1 off, 2 forced only (first in the language of the sound),
    /// 3 full (in the preferred language, else the default one, else the first). nil: change nothing (mode 0, or no track fits).
    static func autoSubtitles(_ tracks: [TrackInfo], mode: Int, preferred: [String], audioLanguage: String?) -> Subtitles? {
        if mode == 1 { return .off }
        let forced = tracks.filter(\.isForced), full = tracks.filter { !$0.isForced }
        func byLanguage(_ list: [TrackInfo], _ languages: [String]) -> TrackInfo? {
            for language in languages { if let track = list.first(where: { sameLanguage($0.language, language) }) { return track } }
            return nil
        }
        switch mode {
        case 2:
            // Forced ones translate the signs: the language of the sound first; none of them: off
            let track = byLanguage(forced, (audioLanguage.map { [$0] } ?? []) + preferred) ?? forced.first { $0.isDefault } ?? forced.first
            return track.map { .track($0) } ?? .off
        case 3:
            let track = byLanguage(full, preferred) ?? full.first { $0.isDefault } ?? full.first ?? byLanguage(forced, preferred) ?? forced.first
            return track.map { .track($0) }
        default: return nil
        }
    }

    private static func name(_ track: TrackInfo) -> String { track.name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ") }
    private static func kind(_ track: TrackInfo) -> String { track.isForced ? "forced" : "full" }

    // MARK: - Memory of the most used audio tracks

    struct AudioStat: Codable, Equatable {
        var signature: String
        var label: String
        var count: Int
        var pinned = false
    }

    private static let statsKey = "audio_track_stats", statsLimit = 20

    static var audioStats: [AudioStat] {
        get { UserDefaults.standard.data(forKey: statsKey).flatMap { try? JSONDecoder().decode([AudioStat].self, from: $0) } ?? [] }
        set {
            // Pinned ones (put in order by the user) first, the rest by the number of choices
            let pinned = newValue.filter(\.pinned)
            let rest = newValue.filter { !$0.pinned }.enumerated().sorted { ($0.element.count, -$0.offset) > ($1.element.count, -$1.offset) }.map(\.element)
            UserDefaults.standard.set(try? JSONEncoder().encode(pinned + rest.prefix(max(0, statsLimit - pinned.count))), forKey: statsKey)
        }
    }

    /// A track chosen by the user counts once per video. A new one goes first among equals, or it would not get into a full list.
    static func recordAudioChoice(_ signature: String, label: String) {
        var stats = audioStats
        var stat = AudioStat(signature: signature, label: label, count: 1)
        if let index = stats.firstIndex(where: { $0.signature == signature }) {
            stat = stats.remove(at: index)
            (stat.label, stat.count) = (label, stat.count + 1)
            stats.insert(stat, at: stat.pinned ? index : 0)
        } else {
            stats.insert(stat, at: 0)
        }
        audioStats = stats
    }
}
