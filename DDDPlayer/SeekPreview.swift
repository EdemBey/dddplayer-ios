import AetherEngine
import SwiftUI

/// Which moments the film strip shows (SeekPreviewLogic.kt). Frames sit on a grid, so they are reused as the strip moves.
enum SeekPreviewLogic {
    /// 0 a single frame, 1 a frame with a neighbour at each side, 2 a strip across the bar.
    static let sides = [0, 1, 5]
    /// Pictures kept at once: about 230 KB each, 14 MB in all. The farthest from the target go first.
    static let memoryLimit = 60

    /// One press of the remote moves the strip by one frame; closer frames would often be the same keyframe.
    static func interval(seekStepMs: Int) -> Double { Double(max(seekStepMs, 5000)) / 1000 }

    static func lastFrame(duration: Double, interval: Double) -> Int { Int(max(0, duration - 0.001) / interval) }

    static func frame(at seconds: Double, duration: Double, interval: Double) -> Int {
        min(max(0, Int(((seconds + interval / 2) / interval).rounded(.down))), lastFrame(duration: duration, interval: interval))
    }

    /// From the middle outwards: in this order they are loaded.
    static func window(around center: Int, last: Int, sides: Int) -> [Int] {
        (-sides...sides).map { center + $0 }.filter { (0...last).contains($0) }.sorted { abs($0 - center) < abs($1 - center) }
    }

    /// Alloha's video goes through a server that closes the session of a viewer who takes pieces from all over the episode.
    static func isProtected(_ url: URL) -> Bool { ["/play.m3u8", "/stream.m3u8"].contains(url.path) }
}

/// The pictures of the strip. The engine cuts them out of the bytes it already holds, so a picture costs no request for the video;
/// a moment it does not hold yet gives nothing and only its time is shown.
@MainActor
final class SeekFrames: ObservableObject {
    struct Picture { let image: CGImage, actual: Double }

    @Published private(set) var pictures: [Int: Picture] = [:]
    private var job: Task<Void, Never>?

    func load(around center: Int, sides: Int, last: Int, interval: Double, engine: AetherEngine) {
        job?.cancel()
        guard engine.supportsCacheBackedStills else { return }
        let wanted = SeekPreviewLogic.window(around: center, last: last, sides: sides)
        job = Task {
            // A held key asks for a new place every few milliseconds, only the last one is worth decoding
            try? await Task.sleep(for: .milliseconds(120))
            // What is not there yet may come with the next segment
            for _ in 0..<4 {
                let missing = wanted.filter { pictures[$0] == nil }
                guard !missing.isEmpty, !Task.isCancelled else { return }
                await fetch(missing, interval: interval, engine: engine)
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    /// One at a time: in the engine a new request cancels the one before it.
    private func fetch(_ numbers: [Int], interval: Double, engine: AetherEngine) async {
        for number in numbers {
            guard !Task.isCancelled else { return }
            if let frame = await engine.scrubPreviewFrame(atSeconds: Double(number) * interval, refined: false, maxWidth: 320, isCancelled: { false }), !Task.isCancelled {
                pictures[number] = Picture(image: frame.image, actual: frame.actualSeconds)
            }
        }
        trim(around: numbers.first ?? 0)
    }

    private func trim(around center: Int) {
        guard pictures.count > SeekPreviewLogic.memoryLimit else { return }
        for number in pictures.keys.sorted(by: { abs($0 - center) > abs($1 - center) }).prefix(pictures.count - SeekPreviewLogic.memoryLimit) {
            pictures[number] = nil
        }
    }

    /// The target is gone: the decoders of the stills close, the pictures stay.
    func stop(engine: AetherEngine) {
        job?.cancel()
        Task { await engine.releaseScrubPreviewDecoders() }
    }

    func clear() {
        job?.cancel()
        pictures = [:]
    }
}

/// The frames around the moment the user seeks to: one, three, or a strip that slides; the time under them,
/// and the hint while the moment waits for OK.
struct SeekPreviewView: View {
    @ObservedObject var frames: SeekFrames
    let engine: AetherEngine
    /// 0, 1 or 2 as `Settings.Key.seekPreviewStyle`.
    let style: Int
    let target: Double
    /// What is written under the frames: the time of the target, or how far it is behind a live stream.
    let label: String
    let duration: Double
    let interval: Double
    let showsFrames: Bool
    let isChoosing: Bool
    /// The width the strip may take.
    let width: CGFloat

    private var last: Int { SeekPreviewLogic.lastFrame(duration: duration, interval: interval) }
    private var center: Int { SeekPreviewLogic.frame(at: target, duration: duration, interval: interval) }

    /// Room for the frames, the time and the hint; the block sits at the bottom of it.
    static let height = 150 * Tiles.scale

    /// The width of the block, for placing it over the thumb.
    static func blockWidth(style: Int, stripWidth: CGFloat) -> CGFloat {
        switch style {
        case 2: stripWidth
        case 1: Tiles.middle(1) + 2 * (Tiles.side + 8)
        default: Tiles.middle(0)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            if showsFrames {
                switch style {
                case 2: strip
                case 1: sides
                default: tile(center, Tiles.middle(0))
                }
            }
            Text(verbatim: label).font(.footnote.monospacedDigit().bold())
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(.black.opacity(0.6), in: Capsule())
            if isChoosing { Text("OK — go, Back — cancel").font(.caption).foregroundStyle(.white.opacity(0.8)) }
        }
        .foregroundStyle(.white)
        .shadow(radius: 3)
        .task(id: center) {
            guard showsFrames, !engine.isLive else { return }
            frames.load(around: center, sides: SeekPreviewLogic.sides[min(max(style, 0), 2)], last: last, interval: interval, engine: engine)
        }
        .onDisappear { frames.stop(engine: engine) }
    }

    private var sides: some View {
        HStack(spacing: 8) {
            side(center - 1)
            tile(center, Tiles.middle(1))
            side(center + 1)
        }
    }

    private func side(_ number: Int) -> some View {
        // The place stays when there is no neighbour: the middle one must not jump
        tile(number, Tiles.side).opacity(number < 0 || number > last ? 0 : 0.7)
    }

    /// Each tile slides to its new place when the target moves to the next frame.
    private var strip: some View {
        ZStack {
            ForEach(SeekPreviewLogic.window(around: center, last: last, sides: 5), id: \.self) { number in
                let distance = number - center
                let small = Tiles.middle(2) * 0.64
                let shift = distance == 0 ? 0 : CGFloat(distance.signum()) * ((Tiles.middle(2) + small) / 2 + 6 + CGFloat(abs(distance) - 1) * (small + 6))
                tile(number, distance == 0 ? Tiles.middle(2) : small)
                    .offset(x: shift)
                    .zIndex(distance == 0 ? 1 : 0)
            }
        }
        .frame(width: width, height: Tiles.middle(2) * 9 / 16)
        .clipped()
        .animation(.easeOut(duration: 0.17), value: center)
    }

    /// The same keyframe as the tile nearer to the middle: the video has no picture of its own here.
    private func isRepeated(_ number: Int) -> Bool {
        guard number != center, let mine = frames.pictures[number],
              let inner = frames.pictures[number > center ? number - 1 : number + 1] else { return false }
        return abs(inner.actual - mine.actual) < 0.01
    }

    private func tile(_ number: Int, _ width: CGFloat) -> some View {
        let picture = frames.pictures[number], repeated = isRepeated(number)
        return ZStack {
            Color.black.opacity(0.55)
            if let picture { Image(decorative: picture.image, scale: 1).resizable().scaledToFit().opacity(repeated ? 0.25 : 1) }
            // Time only where there is no picture
            if picture == nil || repeated {
                Text(PlayerTimelineView.format(Double(number) * interval)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(number == center ? 0.7 : 0.3), lineWidth: 1))
    }

    /// The widths of the tiles, as the Android player's dp on a phone, twice as big on Apple TV.
    private enum Tiles {
        #if os(tvOS)
        static let scale: CGFloat = 2
        #else
        static let scale: CGFloat = 1
        #endif
        static func middle(_ style: Int) -> CGFloat { [160, 128, 112][min(max(style, 0), 2)] * scale }
        static let side: CGFloat = 72 * scale
    }
}
