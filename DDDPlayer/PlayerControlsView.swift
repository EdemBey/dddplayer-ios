import AetherEngine
import SwiftUI

/// The glass panel at the bottom: the timeline, the transport and the buttons of the menus.
struct PlayerControlsView: View {
    @ObservedObject var player: Player
    @ObservedObject var engine: AetherEngine
    let focus: FocusState<PlayerFocus?>.Binding
    /// iPhone in portrait: a narrow panel, as PortraitLayout.kt.
    let isPortrait: Bool
    let pipIsPossible: Bool
    let open: (PlayerMenuPage) -> Void
    let togglePlayPause: () -> Void
    let onUse: () -> Void
    let onRotate: () -> Void
    let onPictureInPicture: () -> Void

    @AppStorage(Settings.Key.hiddenButtons.rawValue) private var hidden = ""
    @AppStorage(Settings.Key.portraitButtons.rawValue) private var portrait = "rotate"
    @AppStorage(Settings.Key.seekStep.rawValue) private var seekStep = 5000

    /// The buttons at the right, in the order of the Android panel. The gear is always last.
    private enum Kind: String, CaseIterable { case speed, resize, pip, quality, playlist, audio, subtitles, rotate, settings }

    var body: some View {
        VStack(spacing: isPortrait ? 4 : 8) {
            PlayerTimelineView(player: player, clock: engine.clock, engine: engine, duration: engine.duration, focus: focus,
                               onUse: onUse, onPress: togglePlayPause)
            if isPortrait { portraitRow } else { landscapeRow }
        }
        .foregroundStyle(.white)
        .buttonStyle(PlayerButtonStyle())
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 10)
        .playerGlass(cornerRadius: 28)
    }

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        36
        #else
        20
        #endif
    }

    // MARK: - Rows

    private var landscapeRow: some View {
        let hiddenNames = PlayerLogic.buttons(.hiddenButtons)
        let kinds = Kind.allCases.filter { $0 == .settings || (isAvailable($0) && !hiddenNames.contains($0.rawValue)) }
        return HStack(spacing: 0) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
            transport
            // When the row is too wide for the side, its leftmost buttons go: all of them are in the gear menu
            ViewThatFits(in: .horizontal) {
                ForEach(0..<kinds.count, id: \.self) { dropped in
                    HStack(spacing: buttonSpacing) { ForEach(kinds.dropFirst(dropped), id: \.self, content: button) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var portraitRow: some View {
        let names = PlayerLogic.buttons(.portraitButtons)
        let picked = Kind.allCases.filter { $0 != .settings && names.contains($0.rawValue) && isAvailable($0) }
        let before = (picked.count + 1) / 2
        return HStack(spacing: 0) {
            ForEach(picked.prefix(before), id: \.self) { button($0).frame(maxWidth: .infinity) }
            transport(spacing: 0).frame(maxWidth: .infinity)
            ForEach(picked.dropFirst(before), id: \.self) { button($0).frame(maxWidth: .infinity) }
            button(.settings).frame(maxWidth: .infinity)
        }
    }

    private var buttonSpacing: CGFloat {
        #if os(tvOS)
        28
        #else
        6
        #endif
    }

    // MARK: - Transport

    private var transport: some View { transport(spacing: buttonSpacing) }

    private func transport(spacing: CGFloat) -> some View {
        let hiddenNames = PlayerLogic.buttons(.hiddenButtons)
        let step = Double(seekStep) / 1000
        return HStack(spacing: spacing) {
            if !hiddenNames.contains("chapter_prev") || isPortrait {
                Button { onUse(); jump(-1) } label: { Label("Previous", systemImage: "backward.end.fill") }
                    .disabled(player.neighbour(-1) == nil && player.chapters.isEmpty)
            }
            Button { onUse(); player.seek(by: -step) } label: { Label("Back \(step.formatted()) seconds", systemImage: "backward.fill") }
            Button(action: togglePlayPause) {
                Label(engine.state == .playing ? "Pause" : "Play", systemImage: engine.state == .playing ? "pause.fill" : "play.fill")
                    .font(playFont).frame(minWidth: 44)
            }
            .focused(focus, equals: .play)
            Button { onUse(); player.seek(by: step) } label: { Label("Forward \(step.formatted()) seconds", systemImage: "forward.fill") }
            if !hiddenNames.contains("chapter_next") || isPortrait {
                Button { onUse(); jump(1) } label: { Label("Next", systemImage: "forward.end.fill") }
                    .disabled(player.neighbour(1) == nil && player.chapters.isEmpty)
            }
        }
        .labelStyle(.iconOnly)
        .font(iconFont)
    }

    /// The neighbour video, else the neighbour chapter.
    private func jump(_ direction: Int) {
        if let episode = player.neighbour(direction) { return player.play(episode) }
        let position = player.seekTarget ?? engine.clock.currentTime
        let chapter = direction < 0 ? PlayerLogic.previousChapterStart(player.chapters, at: position) : PlayerLogic.nextChapterStart(player.chapters, at: position)
        if let chapter { player.seek(to: chapter) } else if direction < 0 { player.seek(to: 0) }
    }

    private var iconFont: Font {
        #if os(tvOS)
        .title3
        #else
        .title3
        #endif
    }

    private var playFont: Font {
        #if os(tvOS)
        .largeTitle
        #else
        .largeTitle
        #endif
    }

    // MARK: - Buttons

    /// Only when there is a choice.
    private func isAvailable(_ kind: Kind) -> Bool {
        switch kind {
        case .speed, .resize, .subtitles, .settings: true
        case .pip:
            #if os(iOS)
            pipIsPossible
            #else
            false
            #endif
        case .quality: player.qualities.count > 1
        case .playlist: (player.session?.episodes.count ?? 0) > 1
        case .audio: engine.audioTracks.count > 1 || player.voiceovers.count > 1
        case .rotate:
            #if os(iOS)
            true
            #else
            false
            #endif
        }
    }

    @ViewBuilder private func button(_ kind: Kind) -> some View {
        switch kind {
        case .speed:
            Button { onUse(); open(.speed) } label: { Text(verbatim: PlayerLogic.speedText(engine.playbackRate)).font(.callout.bold().monospacedDigit()) }
                .accessibilityLabel(Text("Speed"))
                .accessibilityValue(Text(verbatim: PlayerLogic.speedText(engine.playbackRate)))
        case .resize:
            Button { onUse(); open(.scale) } label: { Label("Scale", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }.labelStyle(.iconOnly).font(iconFont)
        case .pip:
            Button { onUse(); onPictureInPicture() } label: { Label("Picture in picture", systemImage: "pip.enter") }.labelStyle(.iconOnly).font(iconFont)
        case .quality:
            let current = player.qualities.first { $0.url == player.item?.url }?.name
            Button { onUse(); open(.quality) } label: { Text(verbatim: current ?? String(localized: "Quality")).font(.callout.bold()).lineLimit(1) }
                .accessibilityLabel(Text("Quality"))
        case .playlist:
            Button { onUse(); open(.playlist) } label: { Label("Playlist", systemImage: "list.number") }.labelStyle(.iconOnly).font(iconFont)
        case .audio:
            Button { onUse(); open(.audio) } label: { Label("Audio", systemImage: "speaker.wave.2") }.labelStyle(.iconOnly).font(iconFont)
        case .subtitles:
            Button { onUse(); open(.subtitles) } label: { Label("Subtitles", systemImage: "captions.bubble") }.labelStyle(.iconOnly).font(iconFont)
        case .rotate:
            Button { onUse(); onRotate() } label: { Label("Rotate screen", systemImage: "rotate.right") }.labelStyle(.iconOnly).font(iconFont)
        case .settings:
            Button { onUse(); open(.main) } label: { Label("Settings", systemImage: "gearshape") }.labelStyle(.iconOnly).font(iconFont)
        }
    }
}

/// An icon alone is smaller than a finger (iOS); on the Apple TV the focused button turns into a white plate.
struct PlayerButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, padding)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            #if os(tvOS)
            .foregroundStyle(isFocused ? .black : .white)
            .background(isFocused ? Color.white : .clear, in: Capsule())
            .scaleEffect(isFocused ? 1.12 : 1)
            .animation(.easeOut(duration: 0.12), value: isFocused)
            #endif
            .opacity(isEnabled ? (configuration.isPressed ? 0.5 : 1) : 0.3)
    }

    private var padding: CGFloat {
        #if os(tvOS)
        16
        #else
        4
        #endif
    }
}
