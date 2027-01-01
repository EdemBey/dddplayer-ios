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
    @AppStorage(Settings.Key.seekStep.rawValue) private var seekStep = 5000
    @State private var isDragging = false
    @State private var hold = PlayerLogic.HoldCounter()

    private var position: Double { player.seekTarget ?? clock.currentTime }
    private func fraction(_ seconds: Double) -> Double { duration > 0 ? min(1, max(0, seconds / duration)) : 0 }

    var body: some View {
        #if os(tvOS)
        // As in the system player: the time goes along under the position, the rest of the video is at the end
        VStack(spacing: 6) {
            bar.frame(height: 24)
            GeometryReader { proxy in
                Text(Self.format(position)).fixedSize()
                    .position(x: min(max(proxy.size.width * fraction(position), Double(Self.format(position).count) * 6.5), proxy.size.width - 190), y: 16)
                Text(duration > 0 ? "−" + Self.format(duration - position) : "--:--").fixedSize()
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .trailing)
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
            player.seek(by: direction == .left ? -step : step)
        }
        .modifier(TimelineAccessibility(position: position, seek: { player.seek(by: $0 * Double(seekStep) / 1000) }))
        #else
        HStack(spacing: 16) {
            Text(Self.format(position)).frame(minWidth: 52, alignment: .leading)
            bar.frame(height: 32)
            Text(duration > 0 ? Self.format(duration) : "--:--").frame(minWidth: 52, alignment: .trailing)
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
                .overlay(alignment: .topLeading) { preview(width: width, done: done) }
                .contentShape(Rectangle())
                #if os(iOS)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { isDragging = true; onUse(); player.preview(duration * min(1, max(0, $0.location.x / width))) }
                    .onEnded { isDragging = false; player.seek(to: duration * min(1, max(0, $0.location.x / width))) })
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

    /// A still of the target while the user seeks, with its time.
    @ViewBuilder private func preview(width: CGFloat, done: Double) -> some View {
        if showsPreview, player.seekTarget != nil, duration > 0 {
            SeekPreview(engine: engine, target: position)
                .fixedSize()
                .position(x: min(max(width * done, 90), max(90, width - 90)), y: -70)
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

/// The frame under the thumb. The engine cuts it out of what it already holds, so it costs no connection.
private struct SeekPreview: View {
    let engine: AetherEngine
    let target: Double
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 4) {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(height: previewHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.6), lineWidth: 1))
            }
            Text(PlayerTimelineView.format(target)).font(.footnote.monospacedDigit().bold())
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(.black.opacity(0.6), in: Capsule())
        }
        .task(id: Int(target)) {
            // A drag asks for a new still every few milliseconds, only the last one is worth decoding
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, engine.supportsCacheBackedStills else { return }
            if let still = await engine.scrubThumbnail(atSeconds: target, maxWidth: 320) { image = still }
        }
    }

    private var previewHeight: CGFloat {
        #if os(tvOS)
        180
        #else
        90
        #endif
    }
}
