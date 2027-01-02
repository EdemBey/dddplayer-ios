import AetherEngine
import Combine
import SwiftUI
import Torrent

enum PlayerFocus: Hashable {
    case picture, skip, resume, timeline, play, menu(PlayerMenuPage)

    /// Where the remote is when the controls come up.
    #if os(tvOS)
    static let first = PlayerFocus.timeline
    #else
    static let first = PlayerFocus.play
    #endif
}

/// What the screen shows besides the menu: they have their own navigation and must not sit inside the menu's.
private enum PlayerSheet: Identifiable {
    case settings, subtitleSearch
    var id: Self { self }
}

private struct ControlsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PlayerView: View {
    @ObservedObject var player: Player
    @ObservedObject var engine: AetherEngine
    @State private var showsControls = true
    /// The info panel alone, for a few seconds.
    @State private var showsInfo = false
    @State private var infoStamp = 0
    @State private var menu: PlayerMenuPage?
    @State private var sheet: PlayerSheet?
    @State private var picture = PictureSettings()
    /// Changes with every action, restarts the timer that hides the controls.
    @State private var activity = 0
    @State private var isDimmed = false
    @State private var controlsHeight: CGFloat = 0
    @State private var hold = PlayerLogic.HoldCounter()
    /// The time of the first press of Back, while the second one is awaited.
    @State private var exitAsked: Date?
    /// Paused by OK with the setting that keeps the controls hidden.
    @State private var pausedQuietly = false
    @FocusState private var focus: PlayerFocus?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #if os(iOS)
    @StateObject private var pip = PlayerPiP()
    @StateObject private var gestures = PlayerGestures()
    #endif

    private var isBusy: Bool {
        switch engine.playbackPhase {
        case .playing, .paused, .ended, .error: false
        default: true
        }
    }

    /// iPhone in portrait.
    private var isPortrait: Bool { horizontalSizeClass == .compact && verticalSizeClass == .regular }
    private var isOverlaid: Bool { menu != nil || sheet != nil || player.resumeQuestion != nil }

    /// The subtitles are over the bar.
    private var subtitleInset: CGFloat {
        #if os(tvOS)
        // With the margin of the screen: the subtitles are on the whole of it
        showsControls || showsInfo ? controlsHeight + 76 : 0
        #else
        showsControls ? controlsHeight + 8 : 0
        #endif
    }

    var body: some View {
        ZStack {
            Group {
                Color.black
                surface
                #if os(tvOS)
                // Under the subtitles: they stay as bright as they were
                if (showsControls || showsInfo), player.resumeQuestion == nil, player.failure == nil {
                    LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0), .init(color: .black.opacity(0.45), location: 0.14), .init(color: .clear, location: 0.3),
                                           .init(color: .clear, location: 0.45), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                #endif
                SubtitleOverlay(engine: engine, clock: engine.clock, delay: player.subtitleDelay,
                                bottomInset: subtitleInset)
                Color.black.opacity(isDimmed ? Double(Settings.int(.pauseDim)) / 100 : 0).allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.6), value: isDimmed)
                touchLayer
            }
            .ignoresSafeArea()
            standaloneClock
            #if os(iOS)
            PlayerGestureHints(gestures: gestures)
            #endif
            if player.failure == nil, isBusy || showsControls || player.status != nil || player.torrentHold != nil { status }
            #if os(tvOS)
            if player.failure == nil { overlayTV.disabled(player.resumeQuestion != nil) }
            #else
            if player.failure == nil { overlay.disabled(player.resumeQuestion != nil) }
            #endif
            if let position = player.resumeQuestion, player.failure == nil { resumeDialog(position) }
            if let failure = player.failure { failureView(failure) }
            if let channel = player.zapTarget { toast(Text(verbatim: channel.title)) }
            else if exitAsked != nil { toast(Text("Press Back again to exit")) }
        }
        .onAppear { focus = .first; start() }
        .onDisappear { stop() }
        #if os(tvOS)
        .onChange(of: menu) { old, new in
            // Back to the button that opened it
            if let old, new == nil, sheet == nil { focus = showsControls ? .menu(old) : .picture }
        }
        .onChange(of: player.failure) { if $1 != nil { menu = nil } }
        // A sheet is too narrow for the names of files and tracks
        .fullScreenCover(item: $sheet) { sheetView($0) }
        #else
        .sheet(item: $menu) { menuView($0) }
        .sheet(item: $sheet) { sheetView($0) }
        #endif
        .onChange(of: focus) { _, now in
            activity += 1
            // Down to the buttons: the moment that waited for OK is dropped
            if now != .timeline, now != .picture { player.cancelChoice() }
        }
        .onChange(of: player.session?.file) { if Settings.bool(.showInfoOnChange) { showInfo() } }
        .onChange(of: player.skippable) { _, segment in
            #if os(tvOS)
            // The button takes the remote, so OK skips
            if segment != nil, !showsControls, !isOverlaid { focus = .skip } else if segment == nil, focus == .skip { focus = .picture }
            #endif
        }
        .onChange(of: player.resumeQuestion) { _, question in
            #if os(tvOS)
            if question != nil { focus = .resume } else { focus = showsControls ? .first : .picture }
            #endif
        }
        .task(id: "\(activity) \(engine.state == .playing) \(isOverlaid) \(player.seekTarget == nil)") {
            // Hidden under a finger, the timeline would never learn that the drag has ended
            guard engine.state == .playing, !isOverlaid, player.seekTarget == nil, !UIAccessibility.isVoiceOverRunning else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { hideControls() }
        }
        .task(id: infoStamp) {
            guard showsInfo else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation { showsInfo = false } }
        }
        // Dimmed only when the user paused, after five quiet seconds
        .task(id: "\(engine.state == .paused) \(activity) \(showsControls)") {
            isDimmed = false
            guard engine.state == .paused, Settings.int(.pauseDim) > 0, !showsControls else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { isDimmed = true }
        }
        .task(id: exitAsked) {
            guard exitAsked != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { exitAsked = nil }
        }
        .onChange(of: picture.gravity) { _, gravity in engine.videoGravity = gravity }
        #if os(iOS)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .statusBarHidden(!showsControls)
        #else
        .onPlayPauseCommand { togglePlayPause() }
        // While a video plays, the system gives this key to the engine (Now Playing), not to the view
        .onChange(of: engine.state) { before, now in
            if before == .playing, now == .paused, !pausedQuietly, player.resumeQuestion == nil, !isOverlaid { revealControls() }
            if now == .playing || now == .paused { pausedQuietly = false }
        }
        .onExitCommand { goBack() }
        #endif
    }

    private func start() {
        engine.videoGravity = picture.gravity
        #if os(iOS)
        pip.attach(engine)
        #endif
    }

    private func stop() {
        #if os(iOS)
        gestures.restoreBrightness()
        pip.release()
        #endif
    }

    // MARK: - Picture

    private var surface: some View {
        Group {
            if let ratio = picture.aspect.ratio {
                AetherPlayerSurface(engine: engine).aspectRatio(ratio, contentMode: picture.resize == .crop ? .fill : .fit)
            } else {
                AetherPlayerSurface(engine: engine)
            }
        }
        .scaleEffect(picture.resize == .scale ? Double(picture.zoom) / 100 : 1)
        .clipped()
        .ignoresSafeArea()
    }

    // MARK: - Input

    @ViewBuilder private var touchLayer: some View {
        #if os(tvOS)
        // Takes the remote while the controls are hidden
        Color.clear
            .contentShape(Rectangle())
            .focusable(!showsControls && player.failure == nil && !isOverlaid)
            .focused($focus, equals: .picture)
            .onTapGesture(perform: pressOK)
            .onMoveCommand(perform: remote)
        #else
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture(count: 2).onEnded { doubleTap(at: $0.location.x, width: proxy.size.width) }
                    .exclusively(before: SpatialTapGesture().onEnded { _ in showsControls ? hideControls() : revealControls() }))
                .simultaneousGesture(DragGesture(minimumDistance: 30)
                    .onChanged { drag($0, in: proxy.size) }
                    .onEnded { endDrag($0, in: proxy.size) })
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { pinch($0) }
                    .onEnded { _ in gestures.isPinching = false })
        }
        .accessibilityLabel(Text("Player controls"))
        .accessibilityAddTraits(.isButton)
        #endif
    }

    private func revealControls(focus target: PlayerFocus = .first) {
        activity += 1
        withAnimation(.easeOut(duration: 0.15)) { showsControls = true }
        focus = target
    }

    private func hideControls() {
        withAnimation(.easeIn(duration: 0.2)) { showsControls = false }
        focus = player.skippable == nil ? .picture : .skip
    }

    private func showInfo() {
        withAnimation(.easeOut(duration: 0.15)) { showsInfo = true }
        infoStamp += 1
    }

    private func togglePlayPause() {
        if player.resumeQuestion != nil { return player.answerResume(true) }
        if player.torrentHold != nil { return player.startTorrentNow() }
        // The moment that waits for OK
        if player.isChoosing { return player.confirmChoice() }
        engine.togglePlayPause()
        revealControls()
    }

    /// The first press of Back hides the controls, then asks again before leaving (`.confirmExit`).
    private func goBack() {
        if player.isChoosing { return player.cancelChoice() }
        if player.zapTarget != nil { return player.stopZap() }
        if showsControls { hideControls() }
        else if Settings.bool(.confirmExit), exitAsked == nil { exitAsked = Date() }
        else { player.close() }
    }

    #if os(tvOS)
    private func pressOK() {
        if player.torrentHold != nil { return player.startTorrentNow() }
        if player.isChoosing { return player.confirmChoice() }
        if player.confirmZap() { return }
        // The channels: OK opens the list
        if isChannelMode { return openMenu(.playlist) }
        switch Settings.int(.okAction) {
        case 0: pausedQuietly = true; engine.togglePlayPause()
        case 1: togglePlayPause()
        default: revealControls()
        }
    }

    private func openMenu(_ page: PlayerMenuPage = .main) {
        revealControls()
        menu = page
    }

    /// A list with a live stream, and the setting that gives its keys to the channels.
    private var isChannelMode: Bool { player.isChannelList && Settings.bool(.liveMode) }

    private func remote(_ direction: MoveCommandDirection) {
        switch direction {
        case .left, .right:
            // With the controls hidden, the channels are switched; else the presses seek
            if isChannelMode, !showsControls { return player.zap(direction == .left ? -1 : 1) }
            let step = PlayerLogic.seekStep(duration: engine.duration, holdRepeat: hold.press(), press: Settings.int(.seekStep))
            player.press(by: direction == .left ? -step : step)
            // The next presses go on seeking
            revealControls(focus: .timeline)
        case .up:
            player.stopZap()
            switch isChannelMode ? 3 : Settings.int(.upAction) {
            case 0: break
            case 1, 2: openMenu()
            case 3 where showsInfo: openMenu()
            default: showInfo()
            }
        case .down:
            player.stopZap()
            revealControls()
        @unknown default: break
        }
    }
    #else
    private func doubleTap(at x: CGFloat, width: CGFloat) {
        let forward = x > width / 2
        gestures.tapped(forward: forward)
        player.seek(by: forward ? 15 : -15)
    }

    private func drag(_ value: DragGesture.Value, in size: CGSize) {
        guard !gestures.isPinching else { return }
        let horizontal = gestures.swipe(value, in: size, volumeAndBrightness: Settings.bool(.volumeBrightness), engine: engine)
        guard let dx = horizontal else { return }
        switch Settings.int(.swipeAction) {
        case 1:
            guard engine.duration > 0 else { return }
            let from = gestures.seekFrom ?? engine.clock.currentTime
            gestures.seekFrom = from
            // A swipe over the screen is 300 s
            let target = min(max(0, from + dx / size.width * 300), engine.duration)
            player.preview(target)
            gestures.hint = "\(target >= from ? "+" : "−")\(PlayerTimelineView.format(abs(target - from))) → \(PlayerTimelineView.format(target))"
        case 2, 3:
            gestures.hint = swipeTarget(dx).map { target in
                if case .episode(let episode) = target { episode.title } else { String(localized: "Exit") }
            }
        default: break
        }
    }

    private func endDrag(_ value: DragGesture.Value, in size: CGSize) {
        defer { gestures.endSwipe() }
        guard gestures.mode == .horizontal else { return }
        let dx = value.translation.width
        switch Settings.int(.swipeAction) {
        case 1:
            if let from = gestures.seekFrom { player.seek(to: min(max(0, from + dx / size.width * 300), engine.duration)) }
            activity += 1
        case 2, 3:
            guard abs(dx) > size.width / 2, let target = swipeTarget(dx) else { return }
            if case .episode(let episode) = target { player.play(episode) } else { player.close() }
        default: break
        }
    }

    private enum SwipeTarget { case episode(Player.Episode), exit }

    /// Where a long horizontal swipe leads. Left is the next video, right is the previous one (`.swipeAction` 2) or always leaving (3).
    private func swipeTarget(_ dx: CGFloat) -> SwipeTarget? {
        guard dx != 0 else { return nil }
        if dx < 0 { return player.adjacent(1).map { .episode($0) } ?? .exit }
        if Settings.int(.swipeAction) == 3 { return .exit }
        return player.adjacent(-1).map { .episode($0) } ?? .exit
    }

    private func pinch(_ value: MagnifyGesture.Value) {
        if !gestures.isPinching {
            gestures.isPinching = true
            gestures.pinchFrom = picture.resize == .scale ? Double(picture.zoom) : 100
        }
        picture.setZoom(Int((gestures.pinchFrom * value.magnification).rounded()))
    }

    private func rotate() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        // shortcut: one turn to the other side, not a lock of the orientation: that takes the app delegate
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: scene.interfaceOrientation.isPortrait ? .landscape : .portrait))
    }
    #endif

    // MARK: - Parts

    private func menuView(_ page: PlayerMenuPage) -> some View {
        #if os(iOS)
        let pipIsPossible = pip.isPossible
        #else
        let pipIsPossible = false
        #endif
        return PlayerMenuView(
            first: page, player: player, engine: engine, picture: $picture, pipIsPossible: pipIsPossible,
            close: { menu = nil },
            onPictureInPicture: startPictureInPicture, onRotate: rotateScreen,
            onFindSubtitles: { present(.subtitleSearch) }, onGlobalSettings: { present(.settings) })
    }

    @ViewBuilder private func sheetView(_ sheet: PlayerSheet) -> some View {
        switch sheet {
        case .settings: SettingsView()
        case .subtitleSearch: SubtitleSearchView(player: player)
        }
    }

    /// A second sheet cannot open while the first is still going away.
    private func present(_ next: PlayerSheet) {
        menu = nil
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            sheet = next
        }
    }

    private func startPictureInPicture() {
        #if os(iOS)
        pip.start()
        #endif
    }

    private func rotateScreen() {
        #if os(iOS)
        rotate()
        #endif
    }

    @ViewBuilder private var standaloneClock: some View {
        let transparency = Settings.int(.clockTransparency)
        if transparency >= 0, !showsControls, !showsInfo {
            VStack {
                HStack {
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(context.date, format: .dateTime.hour().minute()).font(.title3.bold().monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .shadow(radius: 3)
                    .opacity(Double(100 - transparency) / 100)
                }
                Spacer()
            }
            .padding(edgePadding)
            .allowsHitTesting(false)
        }
    }

    private var edgePadding: CGFloat {
        #if os(tvOS)
        24
        #else
        16
        #endif
    }

    @ViewBuilder private func holdText(_ hold: Player.TorrentHold) -> some View {
        Text(verbatim: "\(hold.percent) %").monospacedDigit()
        if let seconds = hold.seconds {
            let time = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
            if hold.isLimited { Text("Starts in ~\(time)") } else { Text("Until smooth playback: ~\(time)") }
        }
        #if os(tvOS)
        Text("OK: start now")
        #else
        Text("Tap here to start now").underline()
        #endif
    }

    private var status: some View {
        VStack(spacing: 12) {
            if isBusy || player.status != nil || player.torrentHold != nil { ProgressView().controlSize(.large).tint(.white) }
            if let hold = player.torrentHold {
                holdText(hold)
            } else if let status = player.status {
                Text(verbatim: status)
            } else if player.session?.torrent == nil, case .link(let link) = player.session?.source, TorrentLogic.isMagnet(link) {
                Text("Looking for peers…")
            }
            if let stats = player.stats, isBusy || player.torrentHold != nil {
                Text("\(stats.bytesPerSecond.formatted(.byteCount(style: .file)))/s · \(stats.peers) peers")
                    .monospacedDigit()
            }
        }
        .font(.callout)
        .foregroundStyle(.white)
        .shadow(radius: 4)
        .allowsHitTesting(player.torrentHold != nil)
        .onTapGesture { player.startTorrentNow() }
        .offset(y: showsControls ? -controlsHeight / 3 : 0)
    }

    /// The info panel at the top, the "Skip" button and the controls at the bottom.
    private var overlay: some View {
        VStack(spacing: 12) {
            if showsControls || showsInfo {
                PlayerInfoPanelView(player: player, engine: engine, clock: engine.clock, isCompact: isPortrait, onClose: closeButton)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            if let segment = player.skippable, !isOverlaid { skipButton(segment).frame(maxWidth: .infinity, alignment: .trailing) }
            if showsControls {
                PlayerControlsView(
                    player: player, engine: engine, focus: $focus, isPortrait: isPortrait, pipIsPossible: pipIsPossible,
                    open: { menu = $0 }, togglePlayPause: togglePlayPause, onUse: { activity += 1 },
                    onRotate: rotateScreen, onPictureInPicture: startPictureInPicture)
                    .background(GeometryReader { Color.clear.preference(key: ControlsHeightKey.self, value: $0.size.height) })
                    .onPreferenceChange(ControlsHeightKey.self) { controlsHeight = $0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, edgePadding)
        .padding(.vertical, 8)
    }

    #if os(tvOS)
    /// As in the system player: everything is at the bottom over a shade, the menu is a plate over the buttons.
    private var overlayTV: some View {
        ZStack(alignment: .bottomTrailing) {
            if (showsControls || showsInfo), player.resumeQuestion == nil {
                PlayerClockView(engine: engine, clock: engine.clock)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .opacity(menu == nil ? 1 : 0)
                    .transition(.opacity)
            }
            VStack(alignment: .trailing, spacing: 36) {
                if let segment = player.skippable, !isOverlaid { skipButton(segment) }
                if (showsControls || showsInfo), player.resumeQuestion == nil {
                    PlayerBarTV(player: player, engine: engine, focus: $focus, infoOnly: !showsControls, menu: menu,
                                open: { menu = $0 }, togglePlayPause: togglePlayPause, onUse: { activity += 1 })
                        .background(GeometryReader { Color.clear.preference(key: ControlsHeightKey.self, value: $0.size.height) })
                        .onPreferenceChange(ControlsHeightKey.self) { controlsHeight = $0 }
                        .transition(.opacity.combined(with: .offset(y: 30)))
                }
            }
            .disabled(menu != nil)
            if let menu {
                menuView(menu)
                    .padding(.bottom, controlsHeight + 24)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottomTrailing)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: menu)
    }
    #endif

    private var pipIsPossible: Bool {
        #if os(iOS)
        pip.isPossible
        #else
        false
        #endif
    }

    private var closeButton: (() -> Void)? {
        #if os(iOS)
        { player.close() }
        #else
        nil
        #endif
    }

    private func skipButton(_ segment: Player.Segment) -> some View {
        Button { player.skip(segment) } label: {
            Label {
                switch segment.kind {
                case .op: Text("Skip opening")
                case .ed: Text("Skip ending")
                case .recap: Text("Skip recap")
                case .preview: Text("Skip preview")
                }
            } icon: { Image(systemName: "forward.end.fill") }
                #if os(iOS)
                .font(.headline)
                .padding(.horizontal, 6)
                #endif
        }
        #if os(iOS)
        .buttonStyle(PlayerButtonStyle())
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .playerGlass(cornerRadius: 24)
        #endif
        .focused($focus, equals: .skip)
        #if os(tvOS)
        .buttonStyle(TVPlateStyle())
        .onMoveCommand { direction in if direction == .left || direction == .right { remote(direction) } }
        #endif
    }

    #if os(tvOS)
    private let dialogPadding: CGFloat = 56, dialogWidth: CGFloat = 860, dialogSpacing: CGFloat = 32
    private var plateStyle: TVPlateStyle { TVPlateStyle() }
    #else
    private let dialogPadding: CGFloat = 28, dialogWidth: CGFloat = 460, dialogSpacing: CGFloat = 16
    private var plateStyle: BorderedButtonStyle { .bordered }
    #endif

    private func resumeDialog(_ position: Double) -> some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            VStack(spacing: 20) {
                Text("Resume playback?").font(.title3.bold())
                Text("You stopped at \(PlayerTimelineView.format(position)) of \(PlayerTimelineView.format(engine.duration))")
                    .multilineTextAlignment(.center)
                HStack(spacing: dialogSpacing) {
                    Button("Resume") { player.answerResume(true) }.focused($focus, equals: .resume)
                    Button("Start over") { player.answerResume(false) }
                }
                .buttonStyle(plateStyle)
                .padding(.top, dialogSpacing / 2)
            }
            .foregroundStyle(.white)
            .padding(dialogPadding)
            .frame(maxWidth: dialogWidth)
            .playerGlass(cornerRadius: 28)
            .padding()
        }
    }

    private func toast(_ text: Text) -> some View {
        VStack {
            Spacer()
            text.font(.callout).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.black.opacity(0.75), in: Capsule())
                .padding(.bottom, 80)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text("Could not open").font(.title3.bold())
            Text(message).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            HStack(spacing: dialogSpacing) {
                Button("Try again") { player.retry() }
                Button("Close") { player.close() }
            }
            .buttonStyle(plateStyle)
            .padding(.top, 12)
        }
        .foregroundStyle(.white)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.8), ignoresSafeAreaEdges: .all)
    }
}
