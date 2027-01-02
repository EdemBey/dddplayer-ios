import AetherEngine
import SwiftUI

/// The pages of the menu. A button of the panel opens its own page, the gear opens `main`.
enum PlayerMenuPage: Hashable, Identifiable {
    case main, speed, customSpeed, audio, audioDelay, subtitles, subtitleDelay, quality, scale, zoom, aspect, playlist, playlistGroups, chapters
    var id: Self { self }
}

/// Speed, audio, subtitles, quality, picture and the playlist. Choosing closes it, as the Android side menu does.
struct PlayerMenuView: View {
    let first: PlayerMenuPage
    @ObservedObject var player: Player
    @ObservedObject var engine: AetherEngine
    @Binding var picture: PictureSettings
    let pipIsPossible: Bool
    let close: () -> Void
    /// Of the phone: they are not buttons of the panel in portrait.
    let onPictureInPicture: () -> Void
    let onRotate: () -> Void
    let onFindSubtitles: () -> Void
    let onGlobalSettings: () -> Void

    @State private var path: [PlayerMenuPage]
    #if os(tvOS)
    @FocusState private var focused: AnyHashable?
    /// The row the remote goes to; a long page scrolls there first, its other rows do not exist.
    @State private var target: AnyHashable?
    #else
    private let target: AnyHashable? = nil
    #endif
    @AppStorage(Settings.Key.showPlaylistIndex.rawValue) private var showsIndex = true
    /// The group of an M3U list that the playlist page shows; nil is all of them.
    @State private var group: String?
    #if os(iOS)
    @State private var isPickingSubtitles = false
    @State private var subtitleFileFailed = false
    #endif

    init(first: PlayerMenuPage, player: Player, engine: AetherEngine, picture: Binding<PictureSettings>, pipIsPossible: Bool,
         close: @escaping () -> Void, onPictureInPicture: @escaping () -> Void, onRotate: @escaping () -> Void,
         onFindSubtitles: @escaping () -> Void, onGlobalSettings: @escaping () -> Void) {
        self.first = first
        self.player = player
        self.engine = engine
        _picture = picture
        self.pipIsPossible = pipIsPossible
        self.close = close
        self.onPictureInPicture = onPictureInPicture
        self.onRotate = onRotate
        self.onFindSubtitles = onFindSubtitles
        self.onGlobalSettings = onGlobalSettings
        _path = State(initialValue: first == .main ? [] : [first])
        _group = State(initialValue: player.item?.group)
    }

    #if os(tvOS)
    /// A plate over the picture, as the menus of the system player. Back goes to the page before, then closes it.
    var body: some View {
        let current = path.last ?? .main
        VStack(alignment: .leading, spacing: 8) {
            Text(title(of: current)).font(.system(size: 25, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 24)
            page(current)
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .frame(width: 640)
        .foregroundStyle(.white)
        .tvGlass(RoundedRectangle(cornerRadius: 40, style: .continuous))
        .focusSection()
        .onAppear { focus(selected(on: current)) }
        .onExitCommand {
            let left = path.popLast()
            if left == nil || (path.isEmpty && first != .main) { return close() }
            focus(left.map { AnyHashable($0) })
        }
    }

    private func focus(_ row: AnyHashable?) {
        target = row
        Task {
            // The rows of the page are not there yet
            try? await Task.sleep(for: .milliseconds(80))
            focused = row
        }
    }

    /// The chosen row of a page; the remote starts from it.
    private func selected(on page: PlayerMenuPage) -> AnyHashable? {
        switch page {
        case .main: player.audioTracks.count > 1 || player.voiceovers.count > 1 ? PlayerMenuPage.audio : PlayerMenuPage.subtitles
        case .speed: PlayerLogic.speeds.first { abs($0 - engine.playbackRate) < 0.001 }.map { AnyHashable($0) } ?? AnyHashable(PlayerMenuPage.customSpeed)
        case .audio: player.voiceovers.count > 1 ? player.voiceover.map { AnyHashable($0) } : player.activeAudioTrack.map { AnyHashable($0) }
        case .subtitles: engine.isSubtitleActive ? engine.activeSubtitleTrackIndex.map { AnyHashable($0) } : AnyHashable(-1)
        case .quality: player.item?.url
        case .scale: picture.resize == .scale ? AnyHashable(PlayerMenuPage.zoom) : AnyHashable(picture.resize)
        case .aspect: picture.aspect
        case .playlist: player.session?.file
        case .playlistGroups: group ?? ""
        case .chapters: (player.chapters.last { $0.start <= engine.clock.currentTime } ?? player.chapters.first)?.id
        case .customSpeed, .audioDelay, .subtitleDelay, .zoom: nil
        }
    }
    #else
    var body: some View {
        NavigationStack(path: $path) {
            page(.main)
                .navigationDestination(for: PlayerMenuPage.self) { page($0) }
        }
        .presentationDetents([.medium, .large])
    }
    #endif

    // MARK: - Pages

    @ViewBuilder private func page(_ page: PlayerMenuPage) -> some View {
        Group {
            switch page {
            case .main: main
            case .speed: speed
            case .customSpeed: CustomSpeedPage(player: player, engine: engine, close: close)
            case .audio: audio
            case .audioDelay: DelayPage(value: $player.audioDelay, limit: 2, scale: -2...2)
            case .subtitles: subtitles
            case .subtitleDelay: DelayPage(value: $player.subtitleDelay, limit: 3600, scale: PlayerLogic.delayScale)
            case .quality: quality
            case .scale: scale
            case .zoom: ZoomPage(picture: $picture)
            case .aspect: aspect
            case .playlist: playlist
            case .playlistGroups: groups
            case .chapters: chapters
            }
        }
        #if os(iOS)
        .navigationTitle(title(of: page))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if page == .main { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) } } }
        #endif
    }

    private func title(of page: PlayerMenuPage) -> LocalizedStringKey {
        switch page {
        case .main: "Settings"
        case .speed, .customSpeed: "Speed"
        case .audio: "Audio"
        case .audioDelay: "Audio delay"
        case .subtitles: "Subtitles"
        case .subtitleDelay: "Subtitle delay"
        case .quality: "Quality"
        case .scale, .zoom: "Scale"
        case .aspect: "Aspect ratio"
        case .playlist: "Playlist"
        case .playlistGroups: "Group"
        case .chapters: "Chapters"
        }
    }

    private var main: some View {
        MenuList(selected: target) {
            Section {
                if player.audioTracks.count > 1 || player.voiceovers.count > 1 {
                    link(.audio, "Audio", detail: player.audioTracks.first { $0.id == player.activeAudioTrack }.map(player.audioName))
                }
                link(.subtitles, "Subtitles", detail: engine.isSubtitleActive ? engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }.map(PlayerLogic.trackName) : String(localized: "Off"))
                if !player.chapters.isEmpty { link(.chapters, "Chapters", detail: nil) }
                link(.speed, "Speed", detail: PlayerLogic.speedText(engine.playbackRate))
                link(.scale, "Scale", detail: nil)
                link(.aspect, "Aspect ratio", detail: picture.aspect.label ?? String(localized: "Original"))
                if player.qualities.count > 1 { link(.quality, "Quality", detail: player.qualities.first { $0.url == player.item?.url }?.name) }
                if (player.session?.episodes.count ?? 0) > 1 { link(.playlist, "Playlist", detail: nil) }
            }
            #if os(iOS)
            Section {
                if pipIsPossible { Button { close(); onPictureInPicture() } label: { Label("Picture in picture", systemImage: "pip.enter") } }
                Button { close(); onRotate() } label: { Label("Rotate screen", systemImage: "rotate.right") }
            }
            #endif
            Section {
                #if os(tvOS)
                Button("Global settings", action: onGlobalSettings).menuRow()
                #else
                Button { onGlobalSettings() } label: { Label("Global settings", systemImage: "gearshape") }
                #endif
            }
        }
        .foregroundStyle(.primary)
    }

    private var speed: some View {
        let defaultSpeed = Float(Settings.double(.defaultSpeed))
        return MenuList(selected: target) {
            ForEach(PlayerLogic.speeds, id: \.self) { value in
                row(PlayerLogic.speedText(value), detail: abs(defaultSpeed - value) < 0.001 ? String(localized: "Default") : nil, id: value,
                    isOn: abs(engine.playbackRate - value) < 0.001) {
                    player.setSpeed(value)
                    close()
                }
                .disabled(value > engine.maxSupportedRate)
                .contextMenu { Button("Use as default speed") { UserDefaults.standard.set(Double(value), forKey: Settings.Key.defaultSpeed.rawValue) } }
            }
            let isCustom = !PlayerLogic.isPreset(engine.playbackRate)
            let custom = isCustom ? engine.playbackRate : Float(Settings.double(.customSpeed))
            link(.customSpeed, "Custom speed", detail: PlayerLogic.speedText(custom) + (!PlayerLogic.isPreset(defaultSpeed) ? " · " + String(localized: "Default") : ""), isOn: isCustom)
        }
    }

    private var audio: some View {
        MenuList(selected: target) {
            if player.voiceovers.count > 1 {
                ForEach(player.voiceovers) { voiceover in
                    row(voiceover.name, id: voiceover.id, isOn: voiceover.id == player.voiceover) { player.select(voiceover); close() }
                }
            } else {
                ForEach(player.audioTracks) { track in
                    row(player.audioName(track), id: track.id, isOn: track.id == player.activeAudioTrack) { player.selectAudio(track.id); close() }
                }
                link(.audioDelay, "Audio delay", detail: PlayerLogic.delayText(player.audioDelay))
            }
        }
    }

    private var subtitles: some View {
        MenuList(selected: target) {
            row(String(localized: "Off"), id: -1, isOn: !engine.isSubtitleActive) { player.selectSubtitles(nil); close() }
            ForEach(engine.subtitleTracks) { track in
                row(PlayerLogic.trackParts(track).title, detail: PlayerLogic.trackParts(track).detail, id: track.id, isOn: engine.isSubtitleActive && track.id == engine.activeSubtitleTrackIndex) {
                    player.selectSubtitles(track.id)
                    close()
                }
                .contextMenu {
                    if engine.isSubtitleActive, track.id != engine.activeSubtitleTrackIndex {
                        Button(track.id == player.secondarySubtitles ? "Hide the second subtitles" : "Show as second subtitles") { player.toggleSecondarySubtitles(track.id); close() }
                    }
                }
            }
            Section {
                #if os(tvOS)
                Button("Find subtitles…", action: onFindSubtitles).menuRow()
                #else
                Button(action: onFindSubtitles) { Label("Find subtitles…", systemImage: "magnifyingglass") }
                // Apple TV has no file picker
                Button { isPickingSubtitles = true } label: { Label("Load from file…", systemImage: "doc.badge.plus") }
                #endif
                link(.subtitleDelay, "Subtitle delay", detail: PlayerLogic.delayText(player.subtitleDelay))
            }
        }
        .foregroundStyle(.primary)
        #if os(iOS)
        .fileImporter(isPresented: $isPickingSubtitles, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            Task {
                if let file = await Task.detached(operation: { SubtitleFile.importFile(url) }).value {
                    player.addSubtitles(file: file)
                    close()
                } else {
                    subtitleFileFailed = true
                }
            }
        }
        .alert("Unsupported subtitle format", isPresented: $subtitleFileFailed) { Button("OK") {} }
        #endif
    }

    private var quality: some View {
        MenuList(selected: target) {
            ForEach(player.qualities, id: \.url) { quality in row(quality.name, id: quality.url, isOn: quality.url == player.item?.url) { player.select(quality); close() } }
        }
    }

    private var scale: some View {
        MenuList(selected: target) {
            Section {
                row(String(localized: "Fit"), detail: String(localized: "Default"), id: PictureSettings.Resize.fit, isOn: picture.resize == .fit) { picture.choose(.fit); close() }
                row(String(localized: "Zoom to fill"), detail: String(localized: "Crops black bars"), id: PictureSettings.Resize.crop, isOn: picture.resize == .crop) { picture.choose(.crop); close() }
                link(.zoom, "Scale up", detail: picture.resize == .scale ? "\(picture.zoom)%" : nil, isOn: picture.resize == .scale) { picture.setZoom(picture.zoom) }
                row(String(localized: "Stretch"), detail: String(localized: "Full screen (ignores aspect ratio)"), id: PictureSettings.Resize.stretch, isOn: picture.resize == .stretch) { picture.choose(.stretch); close() }
            }
            Section { link(.aspect, "Aspect ratio", detail: picture.aspect.label ?? String(localized: "Original")) }
        }
    }

    private var aspect: some View {
        MenuList(selected: target) {
            ForEach(PictureSettings.Aspect.allCases, id: \.self) { aspect in row(aspect.label ?? String(localized: "Original"), id: aspect, isOn: picture.aspect == aspect) { picture.aspect = aspect; close() } }
        }
    }

    private var playlist: some View {
        let all = Array((player.session?.episodes ?? []).enumerated())
        let shown = group == nil ? all : all.filter { $0.element.group == group }
        return MenuList(selected: target ?? player.session.map { AnyHashable($0.file) }) {
            if all.contains(where: { $0.element.group != nil }) {
                link(.playlistGroups, "Group", detail: "\(group ?? String(localized: "All")) [\(shown.count)]")
            }
            ForEach(shown, id: \.element.id) { index, episode in
                row(showsIndex ? "\(index + 1). \(episode.title)" : episode.title, id: episode.id, isOn: episode.id == player.session?.file, poster: episode.poster) {
                    player.play(episode)
                    close()
                }
            }
        }
    }

    /// The groups in the order of the list, with the number of their channels.
    private var groups: some View {
        let episodes = player.session?.episodes ?? []
        var counts: [String: Int] = [:], order: [String] = []
        for name in episodes.compactMap(\.group) {
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        return MenuList(selected: target) {
            row(String(localized: "All"), detail: "\(episodes.count)", id: "", isOn: group == nil) { choose(group: nil) }
            ForEach(order, id: \.self) { name in
                row(name, detail: "\(counts[name] ?? 0)", id: name, isOn: group == name) { choose(group: name) }
            }
        }
    }

    private func choose(group name: String?) {
        group = name
        path.removeLast()
        #if os(tvOS)
        focus(selected(on: .playlist))
        #endif
    }

    private var chapters: some View {
        let current = (player.chapters.last { $0.start <= engine.clock.currentTime } ?? player.chapters.first)?.id
        return MenuList(selected: target) {
            ForEach(player.chapters) { chapter in
                row(chapter.title, detail: PlayerTimelineView.format(chapter.start), id: chapter.id, isOn: chapter.id == current) { player.seek(to: chapter.start); close() }
            }
        }
    }

    // MARK: - Rows

    #if os(tvOS)
    private static let rowSpacing: CGFloat = 18
    #else
    private static let rowSpacing: CGFloat = 8
    #endif

    private func row(_ title: String, detail: String? = nil, id: some Hashable, isOn: Bool, poster: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Self.rowSpacing) {
                if let poster { PlaylistPoster(link: poster) }
                Text(verbatim: title).menuText(lines: 2)
                Spacer(minLength: 0)
                if let detail { Text(verbatim: detail).foregroundStyle(.secondary).menuText(lines: 1, priority: 0) }
                if isOn { Image(systemName: "checkmark") }
            }
        }
        #if os(tvOS)
        .buttonStyle(TVRowStyle())
        .focused($focused, equals: AnyHashable(id))
        .id(AnyHashable(id))
        #else
        .foregroundStyle(.primary)
        #endif
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A row that opens another page. `onOpen` runs first, it is how the scale page switches the mode.
    private func link(_ page: PlayerMenuPage, _ title: LocalizedStringKey, detail: String?, isOn: Bool = false, onOpen: (() -> Void)? = nil) -> some View {
        Button {
            onOpen?()
            path.append(page)
            #if os(tvOS)
            focus(selected(on: page))
            #endif
        } label: {
            HStack(spacing: Self.rowSpacing) {
                Text(title).menuText(lines: 1)
                Spacer(minLength: 0)
                if let detail { Text(verbatim: detail).foregroundStyle(.secondary).menuText(lines: 1, priority: 0) }
                if isOn { Image(systemName: "checkmark") }
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
        }
        #if os(tvOS)
        .buttonStyle(TVRowStyle())
        .focused($focused, equals: AnyHashable(page))
        .id(AnyHashable(page))
        #else
        .foregroundStyle(.primary)
        #endif
    }
}

/// The rows of a page: a list on the phone, on Apple TV a stack as high as its rows.
private struct MenuList<Content: View>: View {
    /// The row of a long list to begin from.
    var selected: AnyHashable?
    @ViewBuilder let content: Content
    #if os(tvOS)
    /// With the half of a row: it shows that there are more.
    private static var maxHeight: CGFloat { 620 }
    @State private var isLong = false
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            #if os(tvOS)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) { content }
                    .background(GeometryReader { proxy in Color.clear.onChange(of: proxy.size.height, initial: true) { isLong = $1 > Self.maxHeight } })
            }
            .contentMargins(.vertical, isLong ? 24 : 0, for: .scrollContent)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [isLong ? .clear : .black, .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
                    Color.black
                    LinearGradient(colors: [.black, isLong ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 48)
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selected, initial: true) { if let selected { proxy.scrollTo(selected, anchor: .center) } }
            #else
            List { content }
                .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
            #endif
        }
    }
}

private extension View {
    /// The phone shows a name whole, as high as it is.
    @ViewBuilder func menuText(lines: Int, priority: Double = 1) -> some View {
        #if os(tvOS)
        lineLimit(lines).layoutPriority(priority)
        #else
        self
        #endif
    }

    @ViewBuilder func menuRow() -> some View {
        #if os(tvOS)
        buttonStyle(TVRowStyle())
        #else
        self
        #endif
    }
}

// MARK: - Levels

/// A value with a slider on the phone and buttons everywhere: the Apple TV has no Slider.
private struct LevelControl: View {
    @Binding var value: Double
    let scale: ClosedRange<Double>
    /// The buttons may go past the scale, up to this.
    let limit: ClosedRange<Double>
    let step: Double
    let bigStep: Double
    let text: String
    let onCommit: () -> Void

    #if os(tvOS)
    @State private var hold = PlayerLogic.HoldCounter()

    /// One row: left and right change the value, a held key goes faster.
    var body: some View {
        Button {} label: {
            HStack {
                Image(systemName: "minus")
                Text(verbatim: text).monospacedDigit().frame(maxWidth: .infinity)
                Image(systemName: "plus")
            }
        }
        .buttonStyle(TVRowStyle())
        .onMoveCommand { direction in
            guard direction == .left || direction == .right else { return }
            let delta = (hold.press() > 5 ? bigStep : step) * (direction == .left ? -1 : 1)
            value = min(max(((value + delta) / step).rounded() * step, limit.lowerBound), limit.upperBound)
            onCommit()
        }
        .accessibilityAdjustableAction { value = min(max(value + ($0 == .increment ? step : -step), limit.lowerBound), limit.upperBound); onCommit() }
    }
    #else
    var body: some View {
        VStack(spacing: 24) {
            Text(verbatim: text).font(.largeTitle.monospacedDigit().bold())
            Slider(value: $value, in: scale, step: step, onEditingChanged: { if !$0 { onCommit() } })
            HStack(spacing: 12) {
                button("backward.fill", -bigStep, label: "Much less")
                button("minus", -step, label: "Less")
                button("plus", step, label: "More")
                button("forward.fill", bigStep, label: "Much more")
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func button(_ icon: String, _ delta: Double, label: LocalizedStringKey) -> some View {
        Button {
            value = min(max(((value + delta) / step).rounded() * step, limit.lowerBound), limit.upperBound)
            onCommit()
        } label: { Label(label, systemImage: icon).labelStyle(.iconOnly).frame(minWidth: 44) }
    }
    #endif
}

private struct CustomSpeedPage: View {
    let player: Player
    @ObservedObject var engine: AetherEngine
    let close: () -> Void
    @State private var speed = Double(PlayerLogic.normalized(speed: 1))

    var body: some View {
        LevelControl(value: $speed, scale: Double(PlayerLogic.customSpeeds.lowerBound)...Double(PlayerLogic.customSpeeds.upperBound),
                     limit: Double(PlayerLogic.customSpeeds.lowerBound)...Double(PlayerLogic.customSpeeds.upperBound),
                     step: Double(PlayerLogic.customSpeedStep), bigStep: 0.25,
                     text: String(localized: "Custom: \(PlayerLogic.speedText(Float(speed)))")) {
            // The engine silences the sound for a moment at every change: only the final value goes to it
            let value = PlayerLogic.normalized(speed: Float(speed))
            player.setSpeed(value)
            UserDefaults.standard.set(Double(value), forKey: Settings.Key.customSpeed.rawValue)
        }
        .onAppear {
            let current = PlayerLogic.isPreset(engine.playbackRate) ? Float(Settings.double(.customSpeed)) : engine.playbackRate
            speed = Double(PlayerLogic.normalized(speed: current))
            // Opening the row applies the saved custom speed, as in the Android menu
            player.setSpeed(PlayerLogic.normalized(speed: current))
        }
    }
}

private struct DelayPage: View {
    @Binding var value: Double
    let limit: Double
    let scale: ClosedRange<Double>

    var body: some View {
        VStack {
            LevelControl(value: $value, scale: scale, limit: -limit...limit, step: PlayerLogic.delayStep, bigStep: 1,
                         text: PlayerLogic.delayText(value)) {}
            #if os(tvOS)
            Button("Reset") { value = 0 }.menuRow()
            #else
            Button("Reset") { value = 0 }.buttonStyle(.bordered)
            Spacer()
            #endif
        }
    }
}

private struct ZoomPage: View {
    @Binding var picture: PictureSettings

    var body: some View {
        LevelControl(value: Binding(get: { Double(picture.zoom) }, set: { picture.setZoom(Int($0.rounded())) }),
                     scale: 100...200, limit: 100...200, step: 1, bigStep: 10, text: String(localized: "Scale \(picture.zoom)%")) {}
    }
}
