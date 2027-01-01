import AetherEngine
import SwiftUI

/// The dark glass card at the top: poster, title, badges of the picture, the sound and the subtitles, the clock and the end time.
struct PlayerInfoPanelView: View {
    @ObservedObject var player: Player
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock
    /// A phone in portrait has room for the title alone (as PortraitLayout.kt).
    let isCompact: Bool
    let onClose: (() -> Void)?

    @AppStorage(Settings.Key.showPlaylistIndex.rawValue) private var showsIndex = true

    var body: some View {
        HStack(spacing: 16) {
            if let onClose {
                Button(action: onClose) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel(Text("Close"))
            }
            if !isCompact { poster }
            VStack(alignment: .leading, spacing: 6) {
                Text(player.session?.title ?? "").font(titleFont).lineLimit(1)
                if !isCompact { badges }
            }
            Spacer(minLength: 0)
            if !isCompact { PlayerClockView(engine: engine, clock: clock) }
        }
        .foregroundStyle(.white)
        .padding(padding)
        .playerGlass(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }

    private var titleFont: Font {
        #if os(tvOS)
        .title3.bold()
        #else
        .headline
        #endif
    }

    private var padding: CGFloat {
        #if os(tvOS)
        20
        #else
        12
        #endif
    }

    private var posterHeight: CGFloat {
        #if os(tvOS)
        90
        #else
        54
        #endif
    }

    /// The poster, or the number of the video in the playlist on a plate.
    private var poster: some View {
        let number = (player.session?.episodes.count ?? 0) > 1 && showsIndex ? (player.session?.file).map { $0 + 1 } : nil
        return ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.12))
            if let url = player.poster {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            } else if let number {
                Text(verbatim: "\(number)").font(.title2.bold()).foregroundStyle(.secondary)
            } else {
                Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(width: posterHeight * 1.5, height: posterHeight)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topLeading) {
            if player.poster != nil, let number {
                Text(verbatim: "\(number)").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6)).padding(3)
            }
        }
        .accessibilityHidden(true)
    }

    private var badges: some View {
        HStack(spacing: 8) {
            if engine.sourceVideoWidth > 0 { badge(verbatim: "\(engine.sourceVideoWidth)×\(engine.sourceVideoHeight)") }
            switch engine.videoFormat {
            case .sdr: EmptyView()
            case .hdr10: badge(verbatim: "HDR10")
            case .hdr10Plus: badge(verbatim: "HDR10+")
            case .dolbyVision: badge(verbatim: "Dolby Vision")
            case .hlg: badge(verbatim: "HLG")
            }
            if let audio = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }) { badge(verbatim: player.audioName(audio)) }
            if let subtitle = engine.subtitleTracks.first(where: { $0.id == engine.activeSubtitleTrackIndex }), engine.isSubtitleActive {
                badge(verbatim: PlayerLogic.trackName(subtitle))
            } else if !engine.subtitleTracks.isEmpty {
                badge(text: "Off")
            }
        }
        .lineLimit(1)
    }

    private func badge(verbatim text: String) -> some View { badge(Text(verbatim: text)) }
    private func badge(text: LocalizedStringKey) -> some View { badge(Text(text)) }
    private func badge(_ text: Text) -> some View {
        text.font(.footnote.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 3)
            .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// The time of day and "Ends at", which follows the speed.
struct PlayerClockView: View {
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .trailing, spacing: 2) {
                Text(context.date, format: .dateTime.hour().minute()).font(.title3.bold()).monospacedDigit()
                if engine.duration > 0, !engine.isLive {
                    let end = PlayerLogic.endTime(from: context.date, remaining: max(0, engine.duration - clock.currentTime), rate: Double(engine.playbackRate))
                    Text("Ends at \(end.formatted(.dateTime.hour().minute()))").monospacedDigit()
                        #if os(tvOS)
                        .font(.system(size: 25, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                        #else
                        .font(.footnote).foregroundStyle(.white.opacity(0.7))
                        #endif
                }
            }
            #if os(tvOS)
            .shadow(color: .black.opacity(0.5), radius: 8)
            #endif
        }
    }
}

extension View {
    /// Dark glass: the picture shows through, the text stays readable on a white frame too.
    func playerGlass(cornerRadius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.black.opacity(0.35))
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(.white.opacity(0.15), lineWidth: 1)
        }
    }
}
