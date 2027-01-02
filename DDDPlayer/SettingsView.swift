import SwiftUI
import Torrent

private enum SettingsCategory: String, Hashable {
    case playback, interface, video, audio, subtitles, segments, controls, application, subtitleStyle

    var icon: String {
        switch self {
        case .playback: "play.circle.fill"
        case .interface: "rectangle.on.rectangle"
        case .video: "film.fill"
        case .audio: "speaker.wave.2.fill"
        case .subtitles: "captions.bubble.fill"
        case .subtitleStyle: "textformat"
        case .segments: "forward.end.fill"
        case .controls: "av.remote.fill"
        case .application: "info.circle.fill"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .playback: "Playback"
        case .interface: "Interface"
        case .video: "Video"
        case .audio: "Audio"
        case .subtitles: "Subtitles"
        case .subtitleStyle: "Subtitle style"
        case .segments: "Segments"
        case .controls: "Controls"
        case .application: "Application"
        }
    }
}

/// The global settings screen.
struct SettingsView: View {
    @State private var path: [SettingsCategory] = []
    @Environment(\.dismiss) private var dismiss

    private func link(_ category: SettingsCategory, _ icon: String) -> some View {
        NavigationLink(value: category) {
            #if os(tvOS)
            HStack(spacing: 24) {
                Image(systemName: category.icon).frame(width: 52)
                Text(category.title)
            }
            #else
            Label(category.title, systemImage: icon)
            #endif
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    link(.playback, "play.circle")
                    link(.interface, "rectangle.on.rectangle")
                    link(.video, "film")
                    link(.audio, "speaker.wave.2")
                    link(.subtitles, "captions.bubble")
                    link(.segments, "forward.end")
                    link(.controls, "av.remote")
                    link(.application, "info.circle")
                }
            }
            #if os(tvOS)
            .page(Text("Settings"), icon: "gearshape.fill")
            #else
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            #endif
            .navigationDestination(for: SettingsCategory.self) { category in
                switch category {
                case .playback: PlaybackSettings()
                case .interface: InterfaceSettings()
                case .video: VideoSettings()
                case .audio: AudioSettings()
                case .subtitles: SubtitleSettingsView()
                case .segments: SegmentSettings()
                case .controls: ControlSettings()
                case .application: AppSettings()
                case .subtitleStyle: SubtitleStyleView()
                }
            }
        }
        .onAppear {
            #if DEBUG
            // simctl launch <device> <bundle> -openSettingsPath subtitles,subtitleStyle
            if let raw = UserDefaults.standard.string(forKey: "openSettingsPath") {
                path = raw.split(separator: ",").compactMap { SettingsCategory(rawValue: String($0)) }
            }
            #endif
        }
    }
}

extension Settings {
    /// Defaults every setting, keeping user data (history, playlists, servers).
    static func resetAll() {
        for key in Key.allCases { UserDefaults.standard.removeObject(forKey: key.rawValue) }
    }
}

// MARK: - Shared rows

private struct SettingsIconKey: EnvironmentKey { static let defaultValue = "gearshape.fill" }

private extension EnvironmentValues {
    /// Of the page, for the pages its rows open.
    var settingsIcon: String {
        get { self[SettingsIconKey.self] }
        set { self[SettingsIconKey.self] = newValue }
    }
}

private extension View {
    func page(_ category: SettingsCategory) -> some View {
        page(Text(category.title), icon: category.icon).environment(\.settingsIcon, category.icon)
    }
}

private struct ChoiceRow<Value: Hashable>: View {
    let title: LocalizedStringKey
    let options: [(String, Value)]
    @Binding var value: Value

    #if os(tvOS)
    @Environment(\.settingsIcon) private var icon

    var body: some View {
        NavigationLink { ChoiceList(title: title, icon: icon, options: options, value: $value) } label: {
            LabeledContent { Text(LocalizedStringKey(options.first { $0.1 == value }?.0 ?? "—")) } label: { Text(title) }
        }
    }
    #else
    var body: some View {
        Picker(title, selection: $value) {
            ForEach(options.indices, id: \.self) { index in
                Text(LocalizedStringKey(options[index].0)).tag(options[index].1)
            }
        }
    }
    #endif
}

#if os(tvOS)
/// The choices of a row, with a tick at the current one; choosing goes back.
private struct ChoiceList<Value: Hashable>: View {
    let title: LocalizedStringKey
    let icon: String
    let options: [(String, Value)]
    @Binding var value: Value
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Int?

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(options.indices, id: \.self) { index in
                    Button { value = options[index].1; dismiss() } label: {
                        HStack {
                            Text(LocalizedStringKey(options[index].0))
                            Spacer()
                            if options[index].1 == value { Image(systemName: "checkmark") }
                        }
                    }
                    .focused($focused, equals: index)
                    .accessibilityAddTraits(options[index].1 == value ? .isSelected : [])
                }
            }
            .task {
                guard let index = options.firstIndex(where: { $0.1 == value }) else { return }
                proxy.scrollTo(index, anchor: .center)
                try? await Task.sleep(for: .milliseconds(100))
                focused = index
            }
        }
        .page(Text(title), icon: icon)
    }
}
#endif

private struct ToggleRow: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    @Binding var value: Bool

    var body: some View {
        Toggle(isOn: $value) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Comma-separated list of keys selected from a list.
private struct MultiChoiceList: View {
    let title: LocalizedStringKey
    let options: [(String, String)]
    @Binding var value: String
    /// The value lists what is off: a tick is for the rest.
    var isInverted = false

    private var checkmark: some View {
        #if os(tvOS)
        // The focused row is white
        Image(systemName: "checkmark")
        #else
        Image(systemName: "checkmark").foregroundStyle(.tint)
        #endif
    }

    private var selected: Set<String> {
        Set(value.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    var body: some View {
        List {
            ForEach(options, id: \.1) { label, key in
                Button {
                    var keys = selected
                    if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
                    // Those chosen elsewhere (the search of the player has more languages) stay
                    let known = options.map(\.1)
                    value = (known.filter(keys.contains) + keys.subtracting(known).sorted()).joined(separator: ",")
                } label: {
                    HStack {
                        Text(LocalizedStringKey(label)).foregroundStyle(.primary)
                        Spacer()
                        if selected.contains(key) != isInverted { checkmark }
                    }
                }
            }
        }
        .page(Text(title), icon: "checklist")
    }
}

private let hideableButtons: [(String, String)] = {
    let all = [
        ("Speed", "speed"), ("Zoom", "resize"), ("Picture-in-picture", "pip"),
        ("Quality", "quality"), ("Audio", "audio"), ("Subtitles", "subtitles"),
        ("Rotate", "rotate"), ("Previous chapter", "chapter_prev"), ("Next chapter", "chapter_next"),
    ]
    #if os(tvOS)
    // These two are the buttons of the playlist there
    return all.filter { !["pip", "rotate", "chapter_prev", "chapter_next"].contains($0.1) } + [("Previous video", "chapter_prev"), ("Next video", "chapter_next")]
    #else
    return all
    #endif
}()

#if os(iOS)
private let portraitButtons: [(String, String)] = Array(hideableButtons.prefix(6)) + [
    ("Rotate", "rotate"), ("Playlist", "playlist"),
]
#endif

private let playbackSpeeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3.0]

private let trackLanguageCodes = [
    "", "device", "en", "ru", "uk", "be", "kk", "uz", "az", "hy", "ka", "ky", "tg", "tk", "ro",
    "de", "fr", "es", "it", "ja", "ko", "zh",
]

private var trackLanguages: [(String, String)] {
    trackLanguageCodes.map { code in
        let name = code.isEmpty ? String(localized: "Default (from file)") : code == "device" ? String(localized: "Device languages") : HomeLogic.languageName(code)
        return (name, code)
    }
}

private func seconds(_ value: Double) -> String { String(localized: "\(value.formatted()) s") }

private func speedLabel(_ value: Double) -> String { String(format: "%.2fx", value) }

// MARK: - Playback

private struct PlaybackSettings: View {
    @AppStorage(Settings.Key.resumeMode.rawValue) private var resumeMode = 0
    @AppStorage(Settings.Key.seekStep.rawValue) private var seekStep = 5000
    @AppStorage(Settings.Key.seekPreview.rawValue) private var seekPreview = false
    @AppStorage(Settings.Key.seekPreviewStyle.rawValue) private var previewStyle = 0
    @AppStorage(Settings.Key.defaultSpeed.rawValue) private var defaultSpeed = 1.0
    @AppStorage(Settings.Key.customSpeed.rawValue) private var customSpeed = 1.1
    @AppStorage(Settings.Key.torrentWait.rawValue) private var torrentWait = -1
    @AppStorage(Settings.Key.torrentPeers.rawValue) private var torrentPeers = 60

    private static let waits: [(String, Int)] = [("Until smooth playback", -1), ("Do not wait", 0)] + [10, 20, 30, 60, 120, 300].map {
        (String(localized: "No longer than \(Duration.seconds($0).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))"), $0)
    }

    private let seekSteps: [Int] = [500] + (1...60).map { $0 * 1000 }

    var body: some View {
        Form {
            Section {
                ChoiceRow(title: "Resume playback", options: [
                    ("Ask", 0), ("Always resume", 1), ("Always start from beginning", 2),
                ], value: $resumeMode)
                ChoiceRow(title: "Seek step", options: seekSteps.map { (seconds(Double($0) / 1000), $0) }, value: $seekStep)
                ToggleRow(title: "Preview while seeking", detail: "Shows a film strip of frames around the moment you seek to", value: $seekPreview)
                if seekPreview {
                    ChoiceRow(title: "Preview look", options: [("Single frame", 0), ("Three frames", 1), ("Sliding strip", 2)], value: $previewStyle)
                }
            } header: {
                #if os(iOS)
                Text("Playback")
                #endif
            }
            Section {
                ChoiceRow(title: "Default speed", options: speedOptions.map { (speedLabel($0), $0) }, value: $defaultSpeed)
                customSpeedRow
            } footer: {
                SectionNote("Playback starts at this speed; live streams always play at 1.00x.")
            }
            Section {
                ChoiceRow(title: "Wait before the start", options: Self.waits, value: $torrentWait)
            } header: {
                SectionTitle(title: Text("Torrents"))
            } footer: {
                SectionNote("The speed of a torrent is compared with the bitrate of the film. \"Until smooth playback\" waits until the rest can play without stops: with a slow torrent or a heavy film it may take minutes. Otherwise the film starts sooner, but may stop to load.")
            }
            Section {
                ChoiceRow(title: "Maximum peers", options: TorrentLogic.maxPeersOptions.map { ($0 == 0 ? "Auto" : "\($0)", $0) }, value: $torrentPeers)
            } footer: {
                SectionNote("More peers are not always faster: slow ones hold the pieces the player waits for. \"Auto\" starts with 60 and adds more while the speed is too low for the film and they help. Applies to the next torrent you open.")
            }
        }
        .page(.playback)
    }

    private var speedOptions: [Double] {
        var options = playbackSpeeds
        for extra in [customSpeed, defaultSpeed] where !options.contains(where: { abs($0 - extra) < 0.001 }) {
            options.append(extra)
        }
        return options
    }

    @ViewBuilder private var customSpeedRow: some View {
        #if os(iOS)
        VStack(alignment: .leading) {
            HStack {
                Text("Custom speed")
                Spacer()
                Text(speedLabel(customSpeed)).foregroundStyle(.secondary)
            }
            Slider(value: $customSpeed, in: 0.25...4.0, step: 0.05)
        }
        #else
        ChoiceRow(title: "Custom speed", options: (5...80).map { ($0 == 20 ? "1.00x" : String(format: "%.2fx", Double($0) * 0.05), Double($0) * 0.05) }, value: $customSpeed)
        #endif
    }
}

// MARK: - Interface

private struct InterfaceSettings: View {
    @AppStorage(Settings.Key.hiddenButtons.rawValue) private var hiddenButtons = ""
    @AppStorage(Settings.Key.portraitButtons.rawValue) private var portraitButtonsValue = "rotate"
    @AppStorage(Settings.Key.showInfoOnChange.rawValue) private var showInfoOnChange = false
    @AppStorage(Settings.Key.showPlaylistIndex.rawValue) private var showPlaylistIndex = true
    @AppStorage(Settings.Key.clockTransparency.rawValue) private var clockTransparency = -1
    @AppStorage(Settings.Key.pauseDim.rawValue) private var pauseDim = 60

    var body: some View {
        Form {
            Section {
                ToggleRow(title: "Info on track change", detail: "Show top info panel when track changes", value: $showInfoOnChange)
                ToggleRow(title: "Playlist index", detail: "Display the sequence number over the video thumbnail", value: $showPlaylistIndex)
                ChoiceRow(title: "Clock & Transparency", options: [
                    ("Off", -1), ("0%", 0), ("20%", 20), ("40%", 40), ("60%", 60), ("80%", 80),
                ], value: $clockTransparency)
                pauseDimRow
            } header: { SectionTitle(title: Text("On screen")) }
            Section {
                NavigationLink {
                    MultiChoiceList(title: "Control bar buttons", options: hideableButtons, value: $hiddenButtons, isInverted: true)
                } label: {
                    let hidden = Set(hiddenButtons.split(separator: ",").map(String.init))
                    LabeledContent("Control bar buttons", value: "\(hideableButtons.filter { !hidden.contains($0.1) }.count)/\(hideableButtons.count)")
                }
                #if os(iOS)
                NavigationLink {
                    MultiChoiceList(title: "Portrait panel buttons", options: portraitButtons, value: $portraitButtonsValue)
                } label: {
                    LabeledContent("Portrait panel buttons", value: portraitButtonsValue.isEmpty ? "—" : "\(portraitButtonsValue.split(separator: ",").count)")
                }
                #endif
            } footer: {
                #if os(iOS)
                SectionNote("Buttons next to playback in portrait on a phone; the rest are in the ⚙ menu")
                #endif
            }
        }
        .page(.interface)
    }

    @ViewBuilder private var pauseDimRow: some View {
        #if os(iOS)
        VStack(alignment: .leading) {
            HStack {
                Text("Dim screen on pause")
                Spacer()
                Text(pauseDim == 0 ? String(localized: "Off") : "\(pauseDim)%").foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(pauseDim) }, set: { pauseDim = Int($0) }), in: 0...100, step: 10)
        }
        #else
        ChoiceRow(title: "Dim screen on pause", options: [("Off", 0)] + stride(from: 10, through: 100, by: 10).map { ("\($0)%", $0) }, value: $pauseDim)
        #endif
    }
}

// MARK: - Video

private struct VideoSettings: View {
    @AppStorage(Settings.Key.resizeMode.rawValue) private var resizeMode = 0
    @AppStorage(Settings.Key.zoomScale.rawValue) private var zoomScale = 115
    @AppStorage(Settings.Key.rememberZoom.rawValue) private var rememberZoom = false

    var body: some View {
        Form {
            Section {
                ChoiceRow(title: "Zoom mode", options: [
                    ("Fit", 0), ("Zoom to fill (crops black bars)", 1), ("Scale up", 2), ("Stretch (ignores aspect ratio)", 3),
                ], value: $resizeMode)
                zoomScaleRow
                ToggleRow(title: "Remember zoom", detail: "Apply the last selected zoom mode to all videos", value: $rememberZoom)
            }
        }
        .page(.video)
    }

    @ViewBuilder private var zoomScaleRow: some View {
        #if os(iOS)
        VStack(alignment: .leading) {
            HStack {
                Text("Zoom scale")
                Spacer()
                Text("\(zoomScale)%").foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(zoomScale) }, set: { zoomScale = Int($0) }), in: 100...200, step: 5)
        }
        #else
        ChoiceRow(title: "Zoom scale", options: stride(from: 100, through: 200, by: 5).map { ("\($0)%", $0) }, value: $zoomScale)
        #endif
    }
}

// MARK: - Audio

private struct AudioSettings: View {
    @AppStorage(Settings.Key.voiceBoost.rawValue) private var voiceBoost = 0
    @AppStorage(Settings.Key.outputChannels.rawValue) private var outputChannels = 0
    @AppStorage(Settings.Key.loudnessBoost.rawValue) private var loudnessBoost = 0
    @AppStorage(Settings.Key.nightMode.rawValue) private var nightMode = false
    @AppStorage(Settings.Key.lfeMix.rawValue) private var lfeMix = 0
    @AppStorage(Settings.Key.audioMemory.rawValue) private var audioMemory = 1
    @AppStorage(Settings.Key.audioLanguage.rawValue) private var audioLanguage = ""

    var body: some View {
        Form {
            Section {
                ChoiceRow(title: "Voice boost", options: [
                    ("Off", 0), ("+3 dB", 3), ("+6 dB", 6), ("+9 dB", 9), ("+12 dB", 12),
                ], value: $voiceBoost)
                ChoiceRow(title: "Output channels", options: [
                    ("As source", 0), ("7.1", 1), ("5.1", 2), ("4.0", 3), ("2.0", 4),
                ], value: $outputChannels)
                ChoiceRow(title: "Volume boost", options: [("Off", 0)] + stride(from: 200, through: 1000, by: 200).map { ("+\($0 / 100) dB", $0) }, value: $loudnessBoost)
                ToggleRow(title: "Night mode", detail: "Quiet speech louder, loud scenes quieter", value: $nightMode)
                ChoiceRow(title: "Subwoofer in downmix", options: [("Off", 0), ("-6 dB", 1), ("-3 dB", 2), ("0 dB", 3), ("+3 dB", 4), ("+6 dB", 5)], value: $lfeMix)
            } footer: {
                SectionNote("The subwoofer is heard when Output channels is 4.0 or 2.0")
            }
            Section {
                ChoiceRow(title: "Remember audio track", options: [
                    ("Off", 0), ("Within playlist", 1), ("Playlist and all videos (experimental)", 2),
                ], value: $audioMemory)
                ChoiceRow(title: "Default audio track", options: trackLanguages, value: $audioLanguage)
            } footer: {
                SectionNote("Preferred track when starting a video")
            }
        }
        .page(.audio)
    }
}

// MARK: - Subtitles

private struct SubtitleSettingsView: View {
    @AppStorage(Settings.Key.subtitleLanguage.rawValue) private var subtitleLanguage = ""
    @AppStorage(Settings.Key.subtitleAuto.rawValue) private var subtitleAuto = 0
    @AppStorage(Settings.Key.subtitleSearchLanguages.rawValue) private var searchLanguages = ""

    private let searchCodes = ["en", "ru", "uk", "be", "de", "fr", "es", "it", "ja", "ko", "zh-cn", "zh-tw"]

    var body: some View {
        Form {
            Section {
                ChoiceRow(title: "Default subtitle language", options: trackLanguages, value: $subtitleLanguage)
                ChoiceRow(title: "Auto-enable subtitles", options: [
                    ("Player default", 0), ("Off", 1), ("Forced only", 2), ("Full", 3),
                ], value: $subtitleAuto)
            } footer: {
                SectionNote("Subtitles saved for the video and a manual choice take priority")
            }
            Section {
                NavigationLink("Subtitle style", value: SettingsCategory.subtitleStyle)
            } footer: {
                SectionNote("Font, size, colors, background and outline with preview")
            }
            Section {
                NavigationLink {
                    MultiChoiceList(
                        title: "Subtitle languages",
                        options: searchCodes.map { (SubtitleLanguages.find($0)?.displayName() ?? $0, $0) },
                        value: $searchLanguages
                    )
                } label: {
                    let count = searchLanguages.split(separator: ",").count
                    LabeledContent("Subtitle languages", value: count == 0 ? String(localized: "Not set") : "\(count)")
                }
            } footer: {
                SectionNote("Languages ticked in Find subtitles; when not set, preferred and system languages plus English")
            }
        }
        .page(.subtitles)
    }
}

private struct SubtitleStyleView: View {
    @AppStorage(Settings.Key.subtitleFont.rawValue) private var font = 0
    @AppStorage(Settings.Key.subtitleSize.rawValue) private var size = 100
    @AppStorage(Settings.Key.subtitleColor.rawValue) private var textColor = 0xFFFFFFFF
    @AppStorage(Settings.Key.subtitleBackground.rawValue) private var background = 0
    @AppStorage(Settings.Key.subtitleEdge.rawValue) private var edge = 1
    @AppStorage(Settings.Key.subtitleEdgeColor.rawValue) private var edgeColor = 0xFF000000
    @AppStorage(Settings.Key.subtitleBottom.rawValue) private var bottom = 6
    @AppStorage(Settings.Key.subtitleEmbedded.rawValue) private var embedded = true

    private let fonts = ["Default", "Sans", "Sans bold", "Condensed", "Serif", "Monospace"]
    private let sizes = [50, 60, 70, 80, 90, 100, 110, 120, 130, 150, 175, 200]
    private let textColors: [(String, Int)] = [
        ("White", 0xFFFFFFFF), ("Yellow", 0xFFFFFF3B), ("Green", 0xFF76FF03), ("Cyan", 0xFF18FFFF),
        ("Red", 0xFFFF5252), ("Gray", 0xFFBDBDBD), ("Black", 0xFF000000),
    ]
    private let backgrounds: [(String, Int)] = [
        ("None", 0x00000000), ("Black 25%", 0x40000000), ("Black 50%", 0x80000000),
        ("Black 75%", 0xC0000000), ("Black 100%", 0xFF000000),
    ]
    private let edges = ["None", "Outline", "Drop shadow", "Raised", "Depressed"]
    private let edgeColors: [(String, Int)] = [("Black", 0xFF000000), ("Dark gray", 0xFF424242), ("White", 0xFFFFFFFF)]
    private let bottoms = [0, 2, 5, 6, 8, 10, 15, 20, 25]

    var body: some View {
        Form {
            Section {
                SubtitlePreview(
                    font: font, sizePercent: size, textColor: textColor, background: background,
                    edge: edge, edgeColor: edgeColor, bottomPercent: bottom
                )
                #if os(tvOS)
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
                .listRowBackground(Color.clear)
                #else
                .frame(height: 180)
                #endif
                .listRowInsets(EdgeInsets())
            }
            Section {
                ChoiceRow(title: "Font", options: fonts.enumerated().map { ($0.element, $0.offset) }, value: $font)
                ChoiceRow(title: "Size", options: sizes.map { ("\($0)%", $0) }, value: $size)
                ChoiceRow(title: "Text color", options: textColors, value: $textColor)
                ChoiceRow(title: "Background", options: backgrounds, value: $background)
                ChoiceRow(title: "Text edge", options: edges.enumerated().map { ($0.element, $0.offset) }, value: $edge)
                ChoiceRow(title: "Outline color", options: edgeColors, value: $edgeColor)
                ChoiceRow(title: "Bottom offset", options: bottoms.map { ("\($0)%", $0) }, value: $bottom)
                Toggle("Styles from file (ASS/SSA)", isOn: $embedded)
            }
            Section {
                Button("Reset to default") {
                    font = 0; size = 100; textColor = 0xFFFFFFFF; background = 0
                    edge = 1; edgeColor = 0xFF000000; bottom = 6; embedded = true
                }
            }
        }
        .page(.subtitleStyle)
    }
}

private struct SubtitlePreview: View {
    let font: Int
    let sizePercent: Int
    let textColor: Int
    let background: Int
    let edge: Int
    let edgeColor: Int
    let bottomPercent: Int

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(white: 0.18), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
                styled
                    .font(previewFont)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.bottom, proxy.size.height * CGFloat(bottomPercent) / 100 + 8)
            }
        }
        .clipped()
    }

    private var text: String { String(localized: "Subtitle preview\nThe quick brown fox jumps over the lazy dog") }

    private var previewFont: Font {
        #if os(tvOS)
        let base: CGFloat = 32
        #else
        let base: CGFloat = 20
        #endif
        let pointSize = max(8, base * CGFloat(sizePercent) / 100)
        switch font {
        case 1: return .system(size: pointSize)
        case 2: return .system(size: pointSize, weight: .bold)
        case 3: return .system(size: pointSize).width(.condensed)
        case 4: return .system(size: pointSize, design: .serif)
        case 5: return .system(size: pointSize, design: .monospaced)
        default: return .system(size: pointSize)
        }
    }

    private var styled: AnyView {
        let base = Text(text).foregroundColor(colorFromARGB(textColor))
        let outline = colorFromARGB(edgeColor)
        // Outline/drop shadow are approximated with layered shadows.
        switch edge {
        case 1: return AnyView(base.shadow(color: outline, radius: 1).shadow(color: outline, radius: 0.5))
        case 2: return AnyView(base.shadow(color: outline, radius: 0, x: 1.5, y: 2))
        case 3: return AnyView(base.shadow(color: outline, radius: 0, x: 1, y: 1).shadow(color: outline, radius: 0, x: -1, y: -1))
        case 4: return AnyView(base.shadow(color: outline, radius: 0, x: -1, y: 1).shadow(color: outline, radius: 0, x: 1, y: -1))
        default: return AnyView(base)
        }
    }
}

func colorFromARGB(_ value: Int) -> Color {
    let u = UInt64(bitPattern: Int64(value)) & 0xFFFFFFFF
    return Color(
        .sRGB,
        red: Double((u >> 16) & 0xFF) / 255,
        green: Double((u >> 8) & 0xFF) / 255,
        blue: Double(u & 0xFF) / 255,
        opacity: Double((u >> 24) & 0xFF) / 255
    )
}

// MARK: - Segments

private struct SegmentSettings: View {
    @AppStorage(Settings.Key.autoSkipOpening.rawValue) private var autoSkipOpening = false
    @AppStorage(Settings.Key.autoSkipEnding.rawValue) private var autoSkipEnding = false
    @AppStorage(Settings.Key.autoSkipRecap.rawValue) private var autoSkipRecap = false
    @AppStorage(Settings.Key.autoSkipPreview.rawValue) private var autoSkipPreview = false
    @AppStorage(Settings.Key.autoSkipDelay.rawValue) private var autoSkipDelay = 0
    @AppStorage(Settings.Key.segmentMarks.rawValue) private var segmentMarks = true
    @AppStorage(Settings.Key.segmentButtonSeconds.rawValue) private var segmentButtonSeconds = 0
    @AppStorage(Settings.Key.openingColor.rawValue) private var openingColor = 0
    @AppStorage(Settings.Key.endingColor.rawValue) private var endingColor = 2
    @AppStorage(Settings.Key.recapColor.rawValue) private var recapColor = 4
    @AppStorage(Settings.Key.previewColor.rawValue) private var previewColor = 5

    private let colors: [(String, Int)] = [
        ("Yellow", 0), ("White", 1), ("Red", 2), ("Green", 3), ("Blue", 4), ("Purple", 5),
    ]

    var body: some View {
        Form {
            Section {
                Toggle("Skip openings", isOn: $autoSkipOpening)
                Toggle("Skip endings", isOn: $autoSkipEnding)
                Toggle("Skip recaps", isOn: $autoSkipRecap)
                Toggle("Skip previews", isOn: $autoSkipPreview)
                ChoiceRow(title: "Auto-skip delay", options: [0, 1, 2, 3, 5, 10].map { (seconds(Double($0)), $0) }, value: $autoSkipDelay)
            } footer: {
                SectionNote("How long a segment plays before auto-skip")
            }
            Section {
                ToggleRow(title: "Segments on the seek bar", detail: "Mark openings, endings and recaps on the seek bar", value: $segmentMarks)
                ChoiceRow(title: "Opening color", options: colors, value: $openingColor)
                ChoiceRow(title: "Ending color", options: colors, value: $endingColor)
                ChoiceRow(title: "Recap color", options: colors, value: $recapColor)
                ChoiceRow(title: "Preview color", options: colors, value: $previewColor)
            }
            Section {
                ChoiceRow(title: "Skip button", options: [("Whole segment", 0)] + [1, 2, 3, 4, 5, 10, 15, 20, 30].map { (seconds(Double($0)), $0) }, value: $segmentButtonSeconds)
            } footer: {
                SectionNote("How long the button stays after a segment starts; OK still skips the whole segment")
            }
        }
        .page(.segments)
    }
}

// MARK: - Controls

private struct ControlSettings: View {
    @AppStorage(Settings.Key.upAction.rawValue) private var upAction = 3
    @AppStorage(Settings.Key.okAction.rawValue) private var okAction = 1
    @AppStorage(Settings.Key.seekConfirm.rawValue) private var seekConfirm = false
    @AppStorage(Settings.Key.liveMode.rawValue) private var liveMode = false
    @AppStorage(Settings.Key.swipeAction.rawValue) private var swipeAction = 2
    @AppStorage(Settings.Key.volumeBrightness.rawValue) private var volumeBrightness = true
    @AppStorage(Settings.Key.confirmExit.rawValue) private var confirmExit = true
    @AppStorage(Settings.Key.autoPip.rawValue) private var autoPip = false

    var body: some View {
        Form {
            Section {
                #if os(tvOS)
                ChoiceRow(title: "'Up' Button Action", options: [
                    ("Nothing", 0), ("Quick Settings Panel", 1), ("Settings Menu (Side)", 2), ("Info panel, then side menu", 3),
                ], value: $upAction)
                ChoiceRow(title: "'OK' Button Action", options: [
                    ("Toggle Pause", 0), ("Pause + Panel", 1), ("Show Panel", 2),
                ], value: $okAction)
                ToggleRow(title: "Seek after confirmation", detail: "On the remote ←/→ only choose the moment: OK goes there, Back cancels. Handy with previews", value: $seekConfirm)
                ToggleRow(title: "Live Mode Controls", detail: "For playlists with a live stream: OK - playlist, Left/Right - switch channels, Up - info panel", value: $liveMode)
                #endif
                #if os(iOS)
                ChoiceRow(title: "Horizontal swipe", options: [
                    ("None", 0), ("Seek", 1), ("Exit or Prev/Next", 2), ("Exit or Next", 3),
                ], value: $swipeAction)
                ToggleRow(title: "Volume and brightness gestures", detail: "Swipe up/down on the right side for volume, on the left side for brightness", value: $volumeBrightness)
                #endif
            }
            Section {
                ToggleRow(title: "Confirm exit", detail: "Press BACK twice to close the player", value: $confirmExit)
                #if os(iOS)
                ToggleRow(title: "Picture-in-picture", detail: "Automatically open a small video window when minimizing during playback.", value: $autoPip)
                #endif
            }
        }
        .page(.controls)
    }
}

// MARK: - Application

private struct AppSettings: View {
    @State private var confirmingReset = false
    @State private var resetDone = false
    @State private var torBoxKey = TorBox.key ?? ""
    @State private var torBoxStatus: (text: String, isValid: Bool)?
    @AppStorage(Settings.Key.torBoxOpenTorrents.rawValue) private var torBoxOpens = true
    @State private var openSubtitlesKey = OpenSubtitles.key ?? ""

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                SecureField("TorBox", text: $torBoxKey).onChange(of: torBoxKey) { TorBox.key = $1.trimmingCharacters(in: .whitespacesAndNewlines) }.fieldRow()
                    // A second of quiet after the last character: no request for each one
                    .task(id: torBoxKey) {
                        torBoxStatus = nil
                        let key = torBoxKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                        let status = await TorBox.status(of: key)
                        if !Task.isCancelled { torBoxStatus = status }
                    }
                if let torBoxStatus {
                    Text(torBoxStatus.text).foregroundStyle(torBoxStatus.isValid ? .green : .red)
                }
                if !torBoxKey.isEmpty {
                    ToggleRow(title: "Open torrents through TorBox", detail: "Send opened magnet links and .torrent files to TorBox instead of the built-in torrent client", value: $torBoxOpens)
                }
                SecureField("OpenSubtitles.com", text: $openSubtitlesKey).onChange(of: openSubtitlesKey) { OpenSubtitles.key = $1.trimmingCharacters(in: .whitespacesAndNewlines) }.fieldRow()
            } header: {
                SectionTitle(title: Text("API keys"))
            } footer: {
                SectionNote("With a TorBox key torrents play through TorBox. The keys are kept in the Keychain of this device.")
            }
            Section {
                NavigationLink("Device diagnostics") { DeviceInfoView() }
                NavigationLink("Licenses") { LicensesView() }
                LabeledContent("Version", value: version)
                UpdateRow()
            }
            Section {
                Button("Reset all settings", role: .destructive) { confirmingReset = true }
            } footer: {
                SectionNote("Restore default values. History, playlists, network folders and per-video settings are kept")
            }
        }
        .page(.application)
        .alert("Reset all settings?", isPresented: $confirmingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                Settings.resetAll()
                resetDone = true
            }
        } message: {
            Text("All settings return to their defaults. History, playlists and servers are kept.")
        }
        .alert("Settings reset", isPresented: $resetDone) {
            Button("OK", role: .cancel) {}
        }
    }
}

private struct LicensesView: View {
    var body: some View {
        List(OpenSourceLicenses.components, id: \.name) { component in
            VStack(alignment: .leading, spacing: 4) {
                Text(component.name).font(.headline)
                if let parts = component.parts {
                    Text(parts).font(.caption).foregroundStyle(.secondary)
                }
                Text("\(component.license) · \(component.url)").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            #if os(tvOS)
            // The remote scrolls only from row to row
            .focusable()
            #endif
        }
        .page(Text("Licenses"), icon: "doc.text.fill")
    }
}
