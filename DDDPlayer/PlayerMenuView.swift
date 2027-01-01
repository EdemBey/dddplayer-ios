import AetherEngine
import SwiftUI

/// The pages of the menu. A button of the panel opens its own page, the gear opens `main`.
enum PlayerMenuPage: Hashable, Identifiable {
    case main, speed, customSpeed, audio, audioDelay, subtitles, subtitleDelay, quality, scale, zoom, aspect, playlist, chapters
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
    @AppStorage(Settings.Key.showPlaylistIndex.rawValue) private var showsIndex = true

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
    }

    var body: some View {
        NavigationStack(path: $path) {
            page(.main)
                .navigationDestination(for: PlayerMenuPage.self) { page($0) }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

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
            case .chapters: chapters
            }
        }
        .navigationTitle(title(of: page))
        #if os(iOS)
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
        case .chapters: "Chapters"
        }
    }

    private var main: some View {
        List {
            Section {
                if engine.audioTracks.count > 1 || player.voiceovers.count > 1 {
                    link(.audio, "Audio", detail: engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }.map(player.audioName))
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
                Button { onGlobalSettings() } label: { Label("Global settings", systemImage: "gearshape") }
            }
        }
        .foregroundStyle(.primary)
    }

    private var speed: some View {
        let defaultSpeed = Float(Settings.double(.defaultSpeed))
        return List {
            ForEach(PlayerLogic.speeds, id: \.self) { value in
                row(PlayerLogic.speedText(value), detail: abs(defaultSpeed - value) < 0.001 ? String(localized: "Default") : nil,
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
        List {
            if player.voiceovers.count > 1 {
                ForEach(player.voiceovers) { voiceover in
                    row(voiceover.name, isOn: voiceover.id == player.voiceover) { player.select(voiceover); close() }
                }
            } else {
                ForEach(engine.audioTracks) { track in
                    row(player.audioName(track), isOn: track.id == engine.activeAudioTrackIndex) { player.selectAudio(track.id); close() }
                }
                link(.audioDelay, "Audio delay", detail: PlayerLogic.delayText(player.audioDelay))
            }
        }
    }

    private var subtitles: some View {
        List {
            row(String(localized: "Off"), isOn: !engine.isSubtitleActive) { player.selectSubtitles(nil); close() }
            ForEach(engine.subtitleTracks) { track in
                row(PlayerLogic.trackName(track), isOn: engine.isSubtitleActive && track.id == engine.activeSubtitleTrackIndex) {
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
                Button(action: onFindSubtitles) { Label("Find subtitles…", systemImage: "magnifyingglass") }
                link(.subtitleDelay, "Subtitle delay", detail: PlayerLogic.delayText(player.subtitleDelay))
            }
        }
        .foregroundStyle(.primary)
    }

    private var quality: some View {
        List(player.qualities, id: \.name) { quality in
            row(quality.name, isOn: quality.url == player.item?.url) { player.select(quality); close() }
        }
    }

    private var scale: some View {
        List {
            Section {
                row(String(localized: "Fit"), detail: String(localized: "Default"), isOn: picture.resize == .fit) { picture.choose(.fit); close() }
                row(String(localized: "Zoom to fill"), detail: String(localized: "Crops black bars"), isOn: picture.resize == .crop) { picture.choose(.crop); close() }
                link(.zoom, "Scale up", detail: picture.resize == .scale ? "\(picture.zoom)%" : nil, isOn: picture.resize == .scale) { picture.setZoom(picture.zoom) }
                row(String(localized: "Stretch"), detail: String(localized: "Full screen (ignores aspect ratio)"), isOn: picture.resize == .stretch) { picture.choose(.stretch); close() }
            }
            Section { link(.aspect, "Aspect ratio", detail: picture.aspect.label ?? String(localized: "Original")) }
        }
    }

    private var aspect: some View {
        List(PictureSettings.Aspect.allCases, id: \.self) { aspect in
            row(aspect.label ?? String(localized: "Original"), isOn: picture.aspect == aspect) { picture.aspect = aspect; close() }
        }
    }

    private var playlist: some View {
        ScrollViewReader { proxy in
            List(player.session?.episodes ?? []) { episode in
                let number = (player.session?.episodes.firstIndex(of: episode) ?? 0) + 1
                row(showsIndex ? "\(number). \(episode.title)" : episode.title, isOn: episode.id == player.session?.file) { player.play(episode); close() }
                    .id(episode.id)
            }
            .onAppear { if let file = player.session?.file { proxy.scrollTo(file, anchor: .center) } }
        }
    }

    private var chapters: some View {
        List(player.chapters) { chapter in
            row(chapter.title, detail: PlayerTimelineView.format(chapter.start), isOn: false) { player.seek(to: chapter.start); close() }
        }
    }

    // MARK: - Rows

    private func row(_ title: String, detail: String? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(verbatim: title)
                Spacer()
                if let detail { Text(verbatim: detail).foregroundStyle(.secondary) }
                if isOn { Image(systemName: "checkmark") }
            }
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A row that opens another page. `onOpen` runs first, it is how the scale page switches the mode.
    private func link(_ page: PlayerMenuPage, _ title: LocalizedStringKey, detail: String?, isOn: Bool = false, onOpen: (() -> Void)? = nil) -> some View {
        Button {
            onOpen?()
            path.append(page)
        } label: {
            HStack {
                Text(title)
                Spacer()
                if let detail { Text(verbatim: detail).foregroundStyle(.secondary) }
                if isOn { Image(systemName: "checkmark") }
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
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

    var body: some View {
        VStack(spacing: 24) {
            Text(verbatim: text).font(.largeTitle.monospacedDigit().bold())
            #if os(iOS)
            Slider(value: $value, in: scale, step: step, onEditingChanged: { if !$0 { onCommit() } })
            #endif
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
            Button("Reset") { value = 0 }.buttonStyle(.bordered)
            Spacer()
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
