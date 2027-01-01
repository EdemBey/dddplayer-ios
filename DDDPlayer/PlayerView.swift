import AetherEngine
import SwiftUI
import Torrent

private enum Focus { case picture, play, timeline }

struct PlayerView: View {
    @ObservedObject var player: Player
    @ObservedObject var engine: AetherEngine
    @State private var showsControls = true
    @State private var showsSettings = false
    /// Changes with every action, restarts the timer that hides the controls.
    @State private var activity = 0
    @FocusState private var focus: Focus?

    #if os(tvOS)
    private static let controlsHeight: CGFloat = 220
    private static let buttonSpacing: CGFloat = 32
    #else
    private static let controlsHeight: CGFloat = 150
    private static let buttonSpacing: CGFloat = 12
    #endif

    private var isBusy: Bool {
        switch engine.playbackPhase {
        case .playing, .paused, .ended, .error: false
        default: true
        }
    }

    var body: some View {
        ZStack {
            Group {
                Color.black
                AetherPlayerSurface(engine: engine)
                SubtitleOverlay(engine: engine, clock: engine.clock, bottomInset: showsControls ? Self.controlsHeight : 0)
                touchLayer
            }
            .ignoresSafeArea()
            if player.failure == nil, isBusy || showsControls { status }
            if showsControls, player.failure == nil { controls }
            if let failure = player.failure { failureView(failure) }
        }
        .onAppear { focus = .play }
        #if os(tvOS)
        // A sheet is too narrow for the names of files and tracks
        .fullScreenCover(isPresented: $showsSettings) { PlaybackSettings(player: player, engine: engine).background(.regularMaterial) }
        #else
        .sheet(isPresented: $showsSettings) { PlaybackSettings(player: player, engine: engine) }
        #endif
        .onChange(of: focus) { activity += 1 }
        .task(id: "\(activity) \(engine.state == .playing) \(showsSettings) \(player.seekTarget == nil)") {
            // Hidden under a finger, the timeline would never learn that the drag has ended
            guard engine.state == .playing, !showsSettings, player.seekTarget == nil, !UIAccessibility.isVoiceOverRunning else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { hideControls() }
        }
        #if os(iOS)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .statusBarHidden(!showsControls)
        #else
        .onPlayPauseCommand { togglePlayPause() }
        .onExitCommand { if showsControls, engine.state == .playing { hideControls() } else { player.close() } }
        #endif
    }

    // MARK: - Input

    @ViewBuilder private var touchLayer: some View {
        #if os(tvOS)
        // Takes the remote while the controls are hidden
        Color.clear
            .contentShape(Rectangle())
            .focusable(!showsControls && player.failure == nil)
            .focused($focus, equals: .picture)
            .onTapGesture { togglePlayPause() }
            .onMoveCommand { direction in
                switch direction {
                case .left: player.seek(by: -10)
                case .right: player.seek(by: 10)
                default: return revealControls()
                }
                // The next presses go on seeking
                revealControls(focus: .timeline)
            }
        #else
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { showsControls ? hideControls() : revealControls() }
            .accessibilityLabel(Text("Player controls"))
            .accessibilityAddTraits(.isButton)
        #endif
    }

    private func revealControls(focus target: Focus = .play) {
        activity += 1
        withAnimation(.easeOut(duration: 0.15)) { showsControls = true }
        focus = target
    }

    private func hideControls() {
        withAnimation(.easeIn(duration: 0.2)) { showsControls = false }
        focus = .picture
    }

    private func togglePlayPause() {
        engine.togglePlayPause()
        revealControls()
    }

    private func act(_ action: () -> Void) {
        activity += 1
        action()
    }

    // MARK: - Parts

    private var status: some View {
        VStack(spacing: 12) {
            if isBusy { ProgressView().controlSize(.large).tint(.white) }
            if player.session?.torrent == nil, case .link(let link) = player.session?.source, TorrentLogic.isMagnet(link) {
                Text("Looking for peers…")
            } else if let stats = player.stats, isBusy {
                Text("\(stats.bytesPerSecond.formatted(.byteCount(style: .file)))/s · \(stats.peers) peers")
                    .monospacedDigit()
            }
        }
        .font(.callout)
        .foregroundStyle(.white)
        .shadow(radius: 4)
        .allowsHitTesting(false)
        .offset(y: showsControls ? -90 : 0)
    }

    private var controls: some View {
        VStack(spacing: 16) {
            HStack(spacing: 20) {
                #if os(iOS)
                Button { player.close() } label: { Label("Close", systemImage: "xmark") }
                #endif
                Text(player.session?.title ?? "").font(.headline).lineLimit(1)
                Spacer()
            }
            Spacer()
            Timeline(player: player, clock: engine.clock, duration: engine.duration, focus: $focus, onUse: { activity += 1 }, onPress: togglePlayPause)
            HStack(spacing: Self.buttonSpacing) {
                if let previous = player.neighbour(-1) {
                    Button { act { player.play(previous) } } label: { Label("Previous episode", systemImage: "backward.end.fill") }
                }
                Button { act { player.seek(by: -10) } } label: { Label("Back 10 seconds", systemImage: "gobackward.10") }
                Button { togglePlayPause() } label: {
                    if engine.state == .playing { Label("Pause", systemImage: "pause.fill") } else { Label("Play", systemImage: "play.fill") }
                }
                .focused($focus, equals: .play)
                Button { act { player.seek(by: 10) } } label: { Label("Forward 10 seconds", systemImage: "goforward.10") }
                if let next = player.neighbour(1) {
                    Button { act { player.play(next) } } label: { Label("Next episode", systemImage: "forward.end.fill") }
                }
                Button { showsSettings = true } label: { Label("Tracks and settings", systemImage: "captions.bubble") }
            }
            .font(.title2)
        }
        .labelStyle(.iconOnly)
        #if os(iOS)
        .buttonStyle(TouchButtonStyle())
        #endif
        .foregroundStyle(.white)
        #if os(iOS)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        #endif
        .background {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .transition(.opacity)
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text(message).multilineTextAlignment(.center)
            HStack(spacing: 20) {
                Button("Try again") { player.retry() }
                Button("Close") { player.close() }
            }
            .buttonStyle(.bordered)
        }
        .foregroundStyle(.white)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.8), ignoresSafeAreaEdges: .all)
    }
}

#if os(iOS)
/// An icon alone is smaller than a finger.
private struct TouchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}
#endif

/// Position, buffered part and time. Its own view: the clock ticks ten times a second.
private struct Timeline: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let focus: FocusState<Focus?>.Binding
    let onUse: () -> Void
    let onPress: () -> Void

    private var position: Double { player.seekTarget ?? clock.currentTime }

    var body: some View {
        HStack(spacing: 16) {
            Text(Self.format(position))
            GeometryReader { proxy in
                let width = proxy.size.width
                let done = duration > 0 ? min(1, max(0, position / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white.opacity(0.4))
                        .frame(width: duration > 0 ? width * min(1, max(0, clock.bufferedPosition / duration)) : 0)
                    Capsule().fill(.red).frame(width: width * done)
                    Circle().fill(focus.wrappedValue == .timeline ? .white : .red).frame(width: 18, height: 18).offset(x: width * done - 9)
                }
                .frame(height: 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                #if os(iOS)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { onUse(); player.preview(duration * min(1, max(0, $0.location.x / width))) }
                    .onEnded { player.seek(to: duration * min(1, max(0, $0.location.x / width))) })
                #endif
            }
            .frame(height: 32)
            Text(Self.format(duration))
        }
        .font(.callout.monospacedDigit())
        #if os(tvOS)
        .focusable()
        .focused(focus, equals: .timeline)
        .onTapGesture(perform: onPress)
        .onMoveCommand { direction in
            onUse()
            if direction == .left { player.seek(by: -10) }
            if direction == .right { player.seek(by: 10) }
        }
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Position"))
        .accessibilityValue(Text(Self.format(position)))
        .accessibilityAdjustableAction { player.seek(by: $0 == .increment ? 10 : -10) }
    }

    static func format(_ seconds: Double) -> String {
        Duration.seconds(seconds.isFinite ? max(0, seconds) : 0)
            .formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// Audio, subtitles, speed, picture size and the episodes of a torrent.
private struct PlaybackSettings: View {
    @ObservedObject var player: Player
    @ObservedObject var engine: AetherEngine
    @Environment(\.dismiss) private var dismiss
    @State private var fills = false

    var body: some View {
        NavigationStack {
            List {
                if let episodes = player.session?.episodes, episodes.count > 1 {
                    Section("Episodes") {
                        ForEach(episodes) { episode in
                            row(episode.title, isOn: episode.id == player.session?.file) { player.play(episode); dismiss() }
                        }
                    }
                }
                if player.qualities.count > 1 {
                    Section("Quality") {
                        ForEach(player.qualities, id: \.name) { quality in
                            row(quality.name, isOn: quality.url == player.item?.url) { player.select(quality); dismiss() }
                        }
                    }
                }
                if !engine.audioTracks.isEmpty {
                    Section("Audio") {
                        ForEach(engine.audioTracks) { track in
                            row(name(track), isOn: track.id == engine.activeAudioTrackIndex) { engine.selectAudioTrack(index: track.id) }
                        }
                    }
                }
                if !engine.subtitleTracks.isEmpty {
                    Section("Subtitles") {
                        row(String(localized: "Off"), isOn: !engine.isSubtitleActive) { engine.clearSubtitle() }
                        ForEach(engine.subtitleTracks) { track in
                            row(name(track), isOn: engine.isSubtitleActive && track.id == engine.activeSubtitleTrackIndex) {
                                engine.selectSubtitleTrack(index: track.id)
                            }
                        }
                    }
                }
                Section("Speed") {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { rate in
                        row("\(rate.formatted())×", isOn: engine.playbackRate == rate) { engine.setRate(rate) }
                    }
                }
                Section("Picture") {
                    row(String(localized: "Fit"), isOn: !fills) { fills = false; engine.videoGravity = .resizeAspect }
                    row(String(localized: "Fill the screen"), isOn: fills) { fills = true; engine.videoGravity = .resizeAspectFill }
                }
            }
            .navigationTitle("Tracks and settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            #endif
        }
        .onAppear { fills = engine.videoGravity == .resizeAspectFill }
    }

    private func row(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(verbatim: title)
                Spacer()
                if isOn { Image(systemName: "checkmark") }
            }
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func name(_ track: TrackInfo) -> String {
        let language = track.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        let parts = [language, track.name == track.language ? nil : track.name, track.codec.uppercased()]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
