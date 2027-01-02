import AetherEngine
import SwiftUI

/// Position, buffered part, chapter ticks and segment bands, time at both ends. Its own view: the clock ticks ten times a second.
struct PlayerTimelineView: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: PlaybackClock
    let engine: AetherEngine
    let duration: Double
    let focus: FocusState<PlayerFocus?>.Binding
    let onUse: () -> Void
    let onPress: () -> Void

    @AppStorage(Settings.Key.segmentMarks.rawValue) private var showsSegments = true
    @AppStorage(Settings.Key.seekPreview.rawValue) private var showsPreview = false
    @AppStorage(Settings.Key.seekPreviewStyle.rawValue) private var previewStyle = 0
    @AppStorage(Settings.Key.seekStep.rawValue) private var seekStep = 5000
    @State private var isDragging = false
    @State private var hold = PlayerLogic.HoldCounter()
    @StateObject private var frames = SeekFrames()

    private var position: Double { player.seekTarget ?? clock.currentTime }
    /// The engine does not call every HLS channel live; the list does, and it has no length.
    private var isLive: Bool { engine.isLive || (player.item?.isLive == true && duration <= 0) }
    /// The video, or the window of a live stream that can be rewound.
    private var span: ClosedRange<Double>? { player.seekSpan }
    private func fraction(_ seconds: Double) -> Double {
        guard let span, span.upperBound > span.lowerBound else { return 0 }
        return min(1, max(0, (seconds - span.lowerBound) / (span.upperBound - span.lowerBound)))
    }
    private func time(at fraction: Double) -> Double {
        guard let span else { return 0 }
        return span.lowerBound + (span.upperBound - span.lowerBound) * min(1, max(0, fraction))
    }
    /// How far the position is behind the live edge.
    private var behindSeconds: Double { player.seekTarget.map { (span?.upperBound ?? $0) - $0 } ?? clock.behindLiveSeconds }
    private var behind: String { behindSeconds > 1 ? "−" + Self.format(behindSeconds) : "" }

    var body: some View {
        #if os(tvOS)
        // As in the system player: the time goes along under the position, the rest of the video is at the end
        VStack(spacing: 6) {
            bar.frame(height: 24)
            GeometryReader { proxy in
                if isLive {
                    Text(behind).fixedSize().position(x: 40, y: 16)
                    LiveBadge(isAtEdge: !engine.isLive || clock.isAtLiveEdge).frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    Text(Self.format(position)).fixedSize()
                        .position(x: min(max(proxy.size.width * fraction(position), Double(Self.format(position).count) * 6.5), proxy.size.width - 190), y: 16)
                    Text(duration > 0 ? "−" + Self.format(duration - position) : "--:--").fixedSize()
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(height: 32)
        }
        .font(.system(size: 25, weight: .medium).monospacedDigit())
        .focusable()
        .focused(focus, equals: .timeline)
        .onTapGesture(perform: onPress)
        .onMoveCommand { direction in
            guard direction == .left || direction == .right else { return }
            onUse()
            let step = PlayerLogic.seekStep(duration: duration, holdRepeat: hold.press(), press: seekStep)
            player.press(by: direction == .left ? -step : step)
        }
        .modifier(TimelineAccessibility(position: position, seek: { player.seek(by: $0 * Double(seekStep) / 1000) }))
        #else
        HStack(spacing: 16) {
            Text(isLive ? behind : Self.format(position)).frame(minWidth: 52, alignment: .leading)
            bar.frame(height: 32)
            Group {
                if isLive { LiveBadge(isAtEdge: !engine.isLive || clock.isAtLiveEdge) } else { Text(duration > 0 ? Self.format(duration) : "--:--") }
            }
            .frame(minWidth: 52, alignment: .trailing)
        }
        .font(.callout.monospacedDigit())
        .modifier(TimelineAccessibility(position: position, seek: { player.seek(by: $0 * Double(seekStep) / 1000) }))
        #endif
    }

    private var bar: some View {
        GeometryReader { proxy in
                let width = proxy.size.width
                let done = fraction(position)
                ZStack(alignment: .leading) {
                    ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25)).frame(height: barHeight)
                    Capsule().fill(.white.opacity(0.4)).frame(width: width * fraction(clock.bufferedPosition), height: barHeight)
                    Capsule().fill(.white).frame(width: width * done, height: barHeight)
                    if showsSegments {
                        ForEach(Array(player.segments.enumerated()), id: \.offset) { _, segment in
                            Rectangle().fill(Self.color(of: segment.kind))
                                .frame(width: max(0, width * (fraction(segment.end) - fraction(segment.start))), height: barHeight)
                                .offset(x: width * fraction(segment.start))
                        }
                    }
                    }
                    .clipShape(Capsule())
                    ForEach(player.chapters.filter { $0.start > 0 && $0.start < duration }) { chapter in
                        Capsule().fill(.white.opacity(0.85)).frame(width: 2, height: barHeight + 8).offset(x: width * fraction(chapter.start) - 1)
                    }
                    Circle().fill(.white)
                        .frame(width: thumbSize, height: thumbSize)
                        .shadow(radius: 2)
                        .offset(x: width * done - thumbSize / 2)
                }
                .frame(height: barHeight)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .top) { preview(width: width, done: done) }
                // The pictures are of one video
                .onChange(of: "\(player.session?.id.uuidString ?? "")/\(player.session?.file ?? 0)") { frames.clear() }
                .contentShape(Rectangle())
                #if os(iOS)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { isDragging = true; onUse(); player.preview(time(at: $0.location.x / width)) }
                    .onEnded { isDragging = false; player.seek(to: time(at: $0.location.x / width)) })
                #endif
            }
    }

    private var isActive: Bool { focus.wrappedValue == .timeline || isDragging }

    private var barHeight: CGFloat {
        #if os(tvOS)
        isActive ? 14 : 8
        #else
        6
        #endif
    }

    private var thumbSize: CGFloat {
        #if os(tvOS)
        isActive ? 28 : 0
        #else
        isDragging ? 24 : 16
        #endif
    }

    /// The frames of the target while the user seeks, with its time; without frames when the moment only waits for OK.
    @ViewBuilder private func preview(width: CGFloat, done: Double) -> some View {
        let withFrames = showsPreview && !player.previewsBlocked && !isLive && duration > 0 && engine.supportsCacheBackedStills
        if player.seekTarget != nil, withFrames || player.isChoosing {
            let block = SeekPreviewView.blockWidth(style: previewStyle, stripWidth: width)
            let middle = width >= block ? min(max(width * done, block / 2), width - block / 2) : width / 2
            SeekPreviewView(frames: frames, engine: engine, style: previewStyle, target: position, label: isLive ? behind : Self.format(position),
                            duration: duration, interval: SeekPreviewLogic.interval(seekStepMs: seekStep), showsFrames: withFrames,
                            isChoosing: player.isChoosing, width: width)
                .frame(height: SeekPreviewView.height, alignment: .bottom)
                // Its bottom is a little over the bar
                .offset(x: middle - width / 2, y: -SeekPreviewView.height - 12)
                .allowsHitTesting(false)
        }
    }

    static func format(_ seconds: Double) -> String {
        // A page may send any number, and `Duration` traps on a huge one
        let seconds = seconds.isFinite ? min(max(0, seconds), 359_999) : 0
        return Duration.seconds(seconds)
            .formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    /// The colours of the bands, from the settings (0 yellow, 1 white, 2 red, 3 green, 4 blue, 5 purple).
    static func color(of kind: Player.Segment.Kind) -> Color {
        let key: Settings.Key = switch kind { case .op: .openingColor; case .ed: .endingColor; case .recap: .recapColor; case .preview: .previewColor }
        let palette: [Color] = [
            Color(red: 1, green: 0.77, blue: 0).opacity(0.6), .white.opacity(0.6), Color(red: 0.9, green: 0.22, blue: 0.21).opacity(0.63),
            Color(red: 0.26, green: 0.63, blue: 0.28).opacity(0.59), Color(red: 0.12, green: 0.53, blue: 0.9).opacity(0.63),
            Color(red: 0.56, green: 0.14, blue: 0.67).opacity(0.63),
        ]
        return palette[min(max(Settings.int(key), 0), palette.count - 1)]
    }
}

private struct TimelineAccessibility: ViewModifier {
    let position: Double
    let seek: (Double) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Position"))
            .accessibilityValue(Text(PlayerTimelineView.format(position)))
            .accessibilityAdjustableAction { seek($0 == .increment ? 1 : -1) }
    }
}
