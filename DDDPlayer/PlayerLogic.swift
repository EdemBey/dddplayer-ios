import AetherEngine
import AVFoundation
import Foundation

/// Rules of the player screen that need no view. Ported from the Android SeekStepLogic, DelayLogic,
/// ControlsRowLogic, ChapterLogic and the enums of PlayerEnums.kt.
enum PlayerLogic {
    /// Seconds of one arrow press. `holdRepeat` is 0 for a tap and grows while the key is held.
    static func seekStep(duration: Double, holdRepeat: Int, press: Int) -> Double {
        if holdRepeat == 0 { return Double(press) / 1000 }
        // 4.5 s for a two hour film
        let base = min(max(Int(duration * 1000) / 200 / 8, 250), 10_000)
        let factor = switch holdRepeat { case ..<5: 1; case ..<15: 2; case ..<30: 4; case ..<50: 8; default: 16 }
        return Double(min(max(base * factor, 500), 60_000)) / 1000
    }

    // MARK: - Delays

    static let delayStep = 0.05
    /// The slider always shows -10...+10 s; the value itself may go further with the buttons.
    static let delayScale = -10.0...10.0

    /// Positive is later than the picture, as in VLC. "0 ms", "+150 ms", "+12.35 s", "+2 min 05.50 s", "−1 h 02 min 05.50 s".
    static func delayText(_ seconds: Double) -> String {
        let ms = Int((seconds * 1000).rounded())
        let sign = ms > 0 ? "+" : ms < 0 ? "−" : ""
        let magnitude = abs(ms)
        if magnitude < 1000 { return String(localized: "\(sign + String(magnitude)) ms") }
        let hundredths = (magnitude + 5) / 10
        let rest = String(format: "%05.2f", Double(hundredths % 6000) / 100)
        let minutes = hundredths / 6000
        if minutes == 0 { return String(localized: "\(sign + String(format: "%.2f", Double(hundredths) / 100)) s") }
        if minutes < 60 { return String(localized: "\(sign + String(minutes)) min \(rest) s") }
        return String(localized: "\(sign + String(minutes / 60)) h \(String(format: "%02d", minutes % 60)) min \(rest) s")
    }

    // MARK: - Speed

    static let speeds: [Float] = stride(from: 0.5, through: 3, by: 0.25).map { Float($0) }
    static let customSpeeds: ClosedRange<Float> = 0.25...4
    static let customSpeedStep: Float = 0.05

    /// The messages of the engine are for developers, and in English.
    static func text(of error: PlaybackErrorInfo) -> String {
        let code = error.underlyingCode
        switch error.kind {
        case .sourceRefused where code == 404 || code == 410: return String(localized: "The video was not found. The link may be out of date.")
        case .sourceRefused where code == 401 || code == 403: return String(localized: "The server refused access. The link may be out of date.")
        case .sourceRateLimited, .sourceRefused: return String(localized: "The server cannot give the video now. Try again later.") + (code.map { " (\($0))" } ?? "")
        // So AVFoundation tells of a refused playlist (HLS)
        case _ where error.underlyingDomain == NSURLErrorDomain && code == NSURLErrorFileDoesNotExist: return String(localized: "The video was not found. The link may be out of date.")
        case _ where error.underlyingDomain == NSURLErrorDomain && (code == NSURLErrorNoPermissionsToReadFile || code == NSURLErrorUserAuthenticationRequired):
            return String(localized: "The server refused access. The link may be out of date.")
        case .sourceCertificateRejected: return String(localized: "The certificate of the server is not trusted")
        case _ where error.underlyingDomain == NSURLErrorDomain, .liveSourceUnavailable, .vodSourceFailed, .hlsIngestFailed: return String(localized: "No connection to the server")
        case .encryptedWithoutKey, .decryptionFailed: return String(localized: "The video is encrypted")
        case .storageExhausted: return String(localized: "Not enough free space on the device")
        case .sourceOpenFailed, .nativeItemFailed, .softwarePipelineFailed, .dolbyVisionRequiresHardware, .hlsFormatUnsupported, .noPlayableTrackWithinBudget, .masterPlaylistRejected:
            return String(localized: "This format is not supported, or the file is damaged")
        default: return String(localized: "Playback failed") + " (\(error.kind.rawValue))"
        }
    }

    static func speedText(_ speed: Float) -> String { String(format: "%.2fx", speed) }

    /// Rounded to the step of the slider.
    static func normalized(speed: Float) -> Float {
        min(max((speed / customSpeedStep).rounded() * customSpeedStep, customSpeeds.lowerBound), customSpeeds.upperBound)
    }

    static func isPreset(_ speed: Float) -> Bool { speeds.contains { abs($0 - speed) < 0.001 } }

    // MARK: - Qualities

    /// From the highest to the lowest: a page gives them in any order. Those without a number ("Auto") stay first.
    static func sorted(_ qualities: [Playlist.Quality]) -> [Playlist.Quality] {
        qualities.enumerated().sorted { a, b in
            let (left, right) = (lines(a.element.name), lines(b.element.name))
            return left != right ? left > right : a.offset < b.offset
        }.map(\.element)
    }

    /// The height of the picture by its name: "1080p", "4K UHD", "Full HD".
    private static func lines(_ name: String) -> Int {
        let name = name.lowercased()
        if let match = name.firstMatch(of: /(?:^|[^0-9])([0-9]{3,4})(?:p|i|$|[^0-9])/), let value = Int(match.1) { return value }
        for (mark, value) in [("8k", 4320), ("4k", 2160), ("uhd", 2160), ("2k", 1440), ("qhd", 1440), ("fhd", 1080), ("full hd", 1080), ("fullhd", 1080), ("hd", 720), ("sd", 480)] where name.contains(mark) {
            return value
        }
        return .max
    }

    /// "4K", "1080p": by the width too, a wide film has fewer lines than its name says.
    static func pictureName(width: Int, height: Int) -> String {
        for (w, h, name) in [(7680, 4320, "8K"), (3840, 2160, "4K"), (2560, 1440, "1440p"), (1920, 1080, "1080p"), (1280, 720, "720p"), (854, 480, "480p")]
        where width >= w * 95 / 100 || height >= h { return name }
        return "\(height)p"
    }

    // MARK: - Chapters

    /// Inside a chapter this restarts it; within 3 s of its start it goes to the one before, so presses in a row do not loop.
    static func previousChapterStart(_ chapters: [Player.Chapter], at position: Double) -> Double? {
        guard let current = chapters.lastIndex(where: { $0.start < position }) else { return nil }
        let target = current > 0 && position - chapters[current].start < 3 ? current - 1 : current
        return chapters[target].start
    }

    static func nextChapterStart(_ chapters: [Player.Chapter], at position: Double) -> Double? {
        chapters.first { $0.start > position }?.start
    }

    // MARK: - Buttons

    /// The names of a comma-separated setting: speed, resize, pip, quality, audio, subtitles, rotate, playlist...
    static func buttons(_ key: Settings.Key) -> Set<String> {
        Set(Settings.string(key).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// When the video ends on the wall clock: at 2x the remaining 10 minutes take 5.
    static func endTime(from now: Date, remaining: Double, rate: Double) -> Date {
        now.addingTimeInterval(remaining / max(rate, 0.01))
    }

    /// "Und [MP3 2.0]"-like name of a track for a button, a badge or a menu row.
    static func trackName(_ track: TrackInfo) -> String {
        let parts = trackParts(track)
        return [parts.title, parts.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What tells the track from the others, and its format.
    static func trackParts(_ track: TrackInfo) -> (title: String, detail: String) {
        let language = track.language.flatMap { $0 == "und" ? nil : Locale.current.localizedString(forLanguageCode: $0) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let layout: String? = switch track.channels { case 1: "1.0"; case 2: "2.0"; case 6: "5.1"; case 8: "7.1"; case 0: nil; default: "\(track.channels)ch" }
        let codec = ["subrip": "SRT", "mov_text": "TX3G", "hdmv_pgs_subtitle": "PGS", "dvd_subtitle": "VobSub", "webvtt": "VTT"][track.codec.lowercased()] ?? track.codec.uppercased()
        let title = [language, redundant(track.name, of: track) ? nil : track.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let detail = [codec, layout].compactMap { $0 }.joined(separator: " ")
        return title.isEmpty ? (detail, "") : (title, detail)
    }

    /// Names like "ENG (aac)" repeat the language and the codec that are shown anyway.
    private static func redundant(_ name: String, of track: TrackInfo) -> Bool {
        name.lowercased() == track.language?.lowercased() || (!name.contains(/[-_]/) && TrackLogic.primaryLanguage(name) != nil && TrackLogic.primaryLanguage(name) == track.language.flatMap(TrackLogic.primaryLanguage)) || name.lowercased().contains("(\(track.codec.lowercased()))")
    }

    /// Presses in a row count as the repeat of a held key.
    struct HoldCounter {
        private var last = Date.distantPast
        private var count = 0
        mutating func press(at now: Date = Date(), gap: TimeInterval = 0.25) -> Int {
            count = now.timeIntervalSince(last) < gap ? count + 1 : 0
            last = now
            return count
        }
    }
}

/// How the picture sits in the screen. Menu choices, `Settings.Key.resizeMode` is the default of a new video.
struct PictureSettings: Equatable {
    enum Resize: Int, CaseIterable { case fit, crop, scale, stretch }
    enum Aspect: CaseIterable {
        case original, r4x3, r16x9, r1_85, r2_35, r2_39
        var ratio: CGFloat? {
            switch self { case .original: nil; case .r4x3: 4 / 3; case .r16x9: 16 / 9; case .r1_85: 1.85; case .r2_35: 2.35; case .r2_39: 2.39 }
        }
        var label: String? {
            switch self { case .original: nil; case .r4x3: "4:3"; case .r16x9: "16:9"; case .r1_85: "1.85:1"; case .r2_35: "2.35:1"; case .r2_39: "2.39:1" }
        }
    }

    var resize = Resize(rawValue: Settings.int(.resizeMode)) ?? .fit
    /// Percent over fit, 100...200.
    var zoom = min(max(Settings.int(.zoomScale), 100), 200)
    var aspect = Aspect.original

    var gravity: AVLayerVideoGravity {
        // A forced ratio is drawn by the frame, the layer fills it
        if aspect != .original { return .resize }
        switch resize { case .fit, .scale: return .resizeAspect; case .crop: return .resizeAspectFill; case .stretch: return .resize }
    }

    mutating func choose(_ mode: Resize) {
        resize = mode
        if Settings.bool(.rememberZoom) { UserDefaults.standard.set(mode.rawValue, forKey: Settings.Key.resizeMode.rawValue) }
    }

    mutating func setZoom(_ percent: Int) {
        zoom = min(max(percent, 100), 200)
        UserDefaults.standard.set(zoom, forKey: Settings.Key.zoomScale.rawValue)
        choose(.scale)
    }
}
