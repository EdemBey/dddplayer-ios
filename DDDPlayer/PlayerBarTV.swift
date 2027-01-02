#if os(tvOS)
import AetherEngine
import SwiftUI

/// The player's bar on Apple TV, as in the system player: the title and the round buttons over a thin timeline.
/// There are no transport buttons: the remote has them (press, play/pause, left and right).
struct PlayerBarTV: View {
    @ObservedObject var player: Player
    @ObservedObject var engine: AetherEngine
    let focus: FocusState<PlayerFocus?>.Binding
    /// The title without the buttons, after the key Up or a change of the video.
    let infoOnly: Bool
    /// The page of the open menu.
    let menu: PlayerMenuPage?
    let open: (PlayerMenuPage) -> Void
    let togglePlayPause: () -> Void
    let onUse: () -> Void

    @AppStorage(Settings.Key.showPlaylistIndex.rawValue) private var showsIndex = true

    @AppStorage(Settings.Key.seekPreview.rawValue) private var showsPreview = false

    var body: some View {
        VStack(spacing: 22) {
            HStack(alignment: .bottom, spacing: 40) {
                heading
                Spacer(minLength: 0)
                if !infoOnly { buttons.layoutPriority(1) }
            }
            .focusSection()
            // The frames of the seek stand in front of it; not 0, or Up would not find the buttons
            .opacity(player.seekTarget != nil && (showsPreview || player.isChoosing) ? 0.12 : 1)
            PlayerTimelineView(player: player, clock: engine.clock, engine: engine, duration: engine.duration, focus: focus,
                               onUse: onUse, onPress: togglePlayPause)
                .disabled(infoOnly)
        }
        .foregroundStyle(.white)
    }

    // MARK: - Heading

    private var heading: some View {
        HStack(alignment: .bottom, spacing: 28) {
            if let poster = player.poster {
                AsyncImage(url: poster) { $0.resizable().scaledToFit() } placeholder: { Color.clear.frame(width: 1) }
                    .frame(height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let number { Text(verbatim: number).font(.system(size: 25, weight: .semibold)).foregroundStyle(.white.opacity(0.7)) }
                Text(player.session?.title ?? "").font(.system(size: 46, weight: .bold)).lineLimit(2)
                if !facts.isEmpty { Text(verbatim: facts).font(.system(size: 25, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            }
        }
        .shadow(color: .black.opacity(0.4), radius: 8)
        .accessibilityElement(children: .combine)
    }

    private var number: String? {
        guard showsIndex, let episodes = player.session?.episodes, episodes.count > 1,
              let index = episodes.firstIndex(where: { $0.id == player.session?.file }) else { return nil }
        return String(localized: "\(index + 1) of \(episodes.count)")
    }

    /// The picture, the sound and the subtitles in one quiet line.
    private var facts: String {
        var list: [String] = []
        if engine.sourceVideoHeight > 0 { list.append(PlayerLogic.pictureName(width: Int(engine.sourceVideoWidth), height: Int(engine.sourceVideoHeight))) }
        switch engine.videoFormat {
        case .sdr: break
        case .hdr10: list.append("HDR10")
        case .hdr10Plus: list.append("HDR10+")
        case .dolbyVision: list.append("Dolby Vision")
        case .hlg: list.append("HLG")
        }
        if let voiceover = player.voiceovers.first(where: { $0.id == player.voiceover }) {
            list.append(voiceover.name)
        } else if let audio = player.audioTracks.first(where: { $0.id == player.activeAudioTrack }), player.audioTracks.count > 1 {
            list.append(player.audioName(audio))
        }
        if engine.isSubtitleActive, let subtitle = engine.subtitleTracks.first(where: { $0.id == engine.activeSubtitleTrackIndex }) {
            list.append(String(localized: "Subtitles") + ": " + PlayerLogic.trackName(subtitle))
        }
        return list.joined(separator: " · ")
    }

    // MARK: - Buttons

    private var buttons: some View {
        let hidden = PlayerLogic.buttons(.hiddenButtons)
        let hasEpisodes = (player.session?.episodes.count ?? 0) > 1
        return HStack(spacing: 20) {
            if hasEpisodes, !hidden.contains("chapter_prev") { step(-1, "Previous video", "backward.end.fill") }
            if hasEpisodes, !hidden.contains("chapter_next") { step(1, "Next video", "forward.end.fill") }
            if hasEpisodes { button(.playlist, "Playlist", "list.bullet") }
            if !player.chapters.isEmpty {
                chapterStep(-1, "Previous chapter", "backward.end.alt.fill")
                chapterStep(1, "Next chapter", "forward.end.alt.fill")
                button(.chapters, "Chapters", "bookmark")
            }
            if player.qualities.count > 1, !hidden.contains("quality") {
                button(.quality, "Quality", "slider.horizontal.3", text: player.qualities.first { $0.url == player.item?.url }?.name)
            }
            if !hidden.contains("speed") {
                button(.speed, "Speed", "gauge.with.needle", text: abs(engine.playbackRate - 1) > 0.001 ? PlayerLogic.speedText(engine.playbackRate) : nil)
            }
            if player.audioTracks.count > 1 || player.voiceovers.count > 1, !hidden.contains("audio") { button(.audio, "Audio", "waveform") }
            if !hidden.contains("subtitles") { button(.subtitles, "Subtitles", engine.isSubtitleActive ? "captions.bubble.fill" : "captions.bubble") }
            if !hidden.contains("resize") { button(.scale, "Scale", "aspectratio") }
            button(.main, "Settings", "ellipsis")
        }
    }

    private func step(_ direction: Int, _ title: LocalizedStringKey, _ icon: String) -> some View {
        Button {
            onUse()
            if let episode = player.adjacent(direction) { player.play(episode) }
        } label: { Image(systemName: icon) }
            .buttonStyle(TVPlateStyle(isRound: true))
            .disabled(player.adjacent(direction) == nil)
            .accessibilityLabel(Text(title))
    }

    private func chapterStep(_ direction: Int, _ title: LocalizedStringKey, _ icon: String) -> some View {
        Button {
            onUse()
            if direction < 0 { player.previousChapter() } else { player.nextChapter() }
        } label: { Image(systemName: icon) }
            .buttonStyle(TVPlateStyle(isRound: true))
            .accessibilityLabel(Text(title))
    }

    private func button(_ page: PlayerMenuPage, _ title: LocalizedStringKey, _ icon: String, text: String? = nil) -> some View {
        Button { onUse(); open(page) } label: {
            if let text { Text(verbatim: text).monospacedDigit() } else { Image(systemName: icon) }
        }
        .buttonStyle(TVPlateStyle(isRound: text == nil, isOn: menu == page))
        .focused(focus, equals: .menu(page))
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: text ?? ""))
    }
}
#endif
