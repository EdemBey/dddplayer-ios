import AetherEngine
import AVFoundation

/// Music over the ending (X-DDD-Audio-Overlay): on the ending the video's own sound is muted and the music plays
/// in step with the position, the pause and the seeks. The ending comes from an address that the page gives.
@MainActor
final class AudioOverlay {
    private let engine: AetherEngine
    private var music: AVPlayer?
    private var overlay: Playlist.Overlay?
    private var endings: [Player.Segment] = []
    private var loaded: (duration: Double, failed: Bool)?
    private var loading: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    /// The volume to give back when the music ends.
    private var mutedFrom: Float?

    init(engine: AetherEngine) { self.engine = engine }

    /// For a new video; nil or `stop()` for none.
    func start(_ overlay: Playlist.Overlay?) {
        stop()
        guard let overlay, let url = URL(string: overlay.music) else { return }
        self.overlay = overlay
        music = AVPlayer(url: url)
        // The music has no sound of its own: the player's volume is in the engine
        music?.volume = 1
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stop() {
        ticker?.cancel()
        loading?.cancel()
        ticker = nil
        loading = nil
        restore()
        music?.pause()
        music = nil
        overlay = nil
        endings = []
        loaded = nil
    }

    /// Not longer than this, as on the site.
    private static let maxLength = 90.0, shortSegment = 93.0, minEnding = 87.0

    /// Where the music ends.
    static func end(of segment: Player.Segment) -> Double {
        segment.end - segment.start <= shortSegment ? segment.end : segment.start + maxLength
    }

    /// The ending the position is in.
    static func active(_ segments: [Player.Segment], at position: Double) -> Player.Segment? {
        segments.first { $0.kind == .ed && $0.end - $0.start >= minEnding && position >= $0.start && position < end(of: $0) }
    }

    /// The address of the endings with the video's duration added.
    static func url(_ base: String, duration: Double) -> String { base + (base.contains("?") ? "&" : "?") + "duration=\(duration)" }

    private func tick() {
        guard let overlay, let music else { return }
        let duration = engine.duration
        // The duration is known once the video is loaded, so the endings are asked for then
        guard duration > 0 else { return restore() }
        if loaded?.duration != duration, loading == nil { load(overlay, duration: duration) }
        guard loaded?.failed == false, engine.state == .playing,
              let segment = Self.active(endings, at: engine.clock.currentTime) else { return restore() }
        let offset = engine.clock.currentTime - segment.start
        // The music is not ready or shorter than the ending: the video keeps its sound
        guard music.currentItem?.status == .readyToPlay, let length = music.currentItem?.duration.seconds, length.isFinite, offset < length else { return restore() }
        // The speed is the video's, or at 2x the music lags and every tick seeks it
        let rate = engine.playbackRate
        if rate > 0, abs(music.rate - rate) > 0.01 { music.rate = rate }
        if abs(music.currentTime().seconds - offset) > 1 { music.seek(to: CMTime(seconds: offset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        if music.rate == 0 { music.rate = max(rate, 0.1) }
        if mutedFrom == nil {
            mutedFrom = engine.volume
            engine.volume = 0
        }
    }

    private func restore() {
        if music?.rate ?? 0 > 0 { music?.pause() }
        if let volume = mutedFrom {
            engine.volume = volume
            mutedFrom = nil
        }
    }

    private func load(_ overlay: Playlist.Overlay, duration: Double) {
        loading = Task { [weak self] in
            let body = await SiteAPI.fetch(Self.url(overlay.segments, duration: duration))
            guard !Task.isCancelled, let self else { return }
            endings = body.map { SkipSegments.parse($0) } ?? []
            loaded = (duration, endings.isEmpty)
            loading = nil
        }
    }
}
