import Foundation

/// Global settings. Keys, defaults and meanings are those of the Android player (docs/ru/settings.md there).
/// In views: `@AppStorage(Settings.Key.seekStep.rawValue) private var seekStep = 5000`; the registered default wins.
enum Settings {
    enum Key: String, CaseIterable {
        // Playback
        case resumeMode = "resume_mode"                     // 0 ask, 1 always, 2 never
        case seekStep = "seek_step_ms"
        case seekPreview = "seek_preview"
        case seekPreviewStyle = "seek_preview_style"        // 0 single frame, 1 three frames, 2 sliding strip
        case defaultSpeed = "default_playback_speed"
        case customSpeed = "custom_playback_speed"
        case torrentWait = "torrent_start_wait"             // seconds, -1 until smooth playback
        case torrentPeers = "torrent_max_peers"             // 0 auto
        // Interface
        case hiddenButtons = "hidden_control_buttons"       // comma-separated: speed,resize,pip,quality,audio,subtitles,rotate
        case portraitButtons = "portrait_control_buttons"   // the same names
        case showInfoOnChange = "show_info_on_change"
        case showPlaylistIndex = "show_playlist_index"
        case clockTransparency = "clock_transparency"       // -1 off, 0...80 %
        case pauseDim = "pause_dim_level"                   // %
        // Picture
        case resizeMode = "global_resize_mode"              // 0 fit, 1 zoom (crop), 2 scale, 3 fill (stretch)
        case zoomScale = "video_zoom_scale"                 // %
        case rememberZoom = "remember_zoom"
        // Sound
        case voiceBoost = "voice_boost_db"                  // 0, 3, 6, 9, 12
        case outputChannels = "audio_output_channels"       // 0 as in the source, 1 7.1, 2 5.1, 3 4.0, 4 2.0
        case loudnessBoost = "loudness_boost"
        case nightMode = "night_mode"
        case lfeMix = "audio_lfe_mix"                       // the subwoofer when downmixing: 0 off, then -6, -3, 0, +3, +6 dB
        case audioMemory = "audio_track_memory"             // 0 off, 1 in the playlist, 2 between videos too
        case audioLanguage = "pref_audio_lang"              // "" as in the file, "device", or a code
        // Subtitles
        case subtitleLanguage = "pref_sub_lang"
        case subtitleAuto = "subtitle_auto_mode"            // 0 by the player, 1 off, 2 forced only, 3 full
        case subtitleFont = "sub_font"
        case subtitleSize = "sub_size"                      // %
        case subtitleColor = "sub_text_color"               // ARGB
        case subtitleBackground = "sub_bg_color"            // ARGB
        case subtitleEdge = "sub_edge_type"                 // 0 none, 1 outline, 2 drop shadow
        case subtitleEdgeColor = "sub_edge_color"           // ARGB
        case subtitleBottom = "sub_bottom"                  // % of the height
        case subtitleEmbedded = "sub_embedded"
        case subtitleSearchLanguages = "subtitle_search_languages"
        // Segments
        case autoSkipOpening = "auto_skip_op"
        case autoSkipEnding = "auto_skip_ed"
        case autoSkipRecap = "auto_skip_recap"
        case autoSkipPreview = "auto_skip_preview"
        case autoSkipDelay = "auto_skip_delay_seconds"
        case segmentMarks = "skip_segments_marks"
        case segmentButtonSeconds = "skip_segments_button_seconds" // 0 the whole segment
        case openingColor = "skip_color_op"                 // 0 yellow, 1 white, 2 red, 3 green, 4 blue, 5 purple
        case endingColor = "skip_color_ed"
        case recapColor = "skip_color_recap"
        case previewColor = "skip_color_preview"
        // Control
        case upAction = "up_button_action"                  // 0 nothing, 1 and 2 settings, 3 info panel
        case okAction = "ok_button_action"                  // 0 pause, 1 pause and panel, 2 panel
        case seekConfirm = "seek_confirm"                   // Apple TV: left/right only choose the moment, OK goes there
        case liveMode = "live_mode_control"                 // Apple TV: in a list with a live stream OK opens the list, left/right switch channels
        case swipeAction = "horizontal_swipe_action"        // 0 none, 1 seek, 2 exit or previous/next, 3 right exit, left next
        case volumeBrightness = "gesture_volume_brightness"
        case confirmExit = "confirm_exit"
        case autoPip = "auto_pip"
        // Application
        case torBoxOpenTorrents = "torbox_open_torrents"
    }

    static let defaults: [Key: Any] = [
        .resumeMode: 0, .seekStep: 5000, .seekPreview: false, .seekPreviewStyle: 0, .defaultSpeed: 1.0, .customSpeed: 1.1,
        .torrentWait: -1, .torrentPeers: 60,
        .hiddenButtons: "", .portraitButtons: "rotate", .showInfoOnChange: false, .showPlaylistIndex: true,
        .clockTransparency: -1, .pauseDim: 60,
        .resizeMode: 0, .zoomScale: 115, .rememberZoom: false,
        .voiceBoost: 0, .outputChannels: 0, .loudnessBoost: 0, .nightMode: false, .lfeMix: 0, .audioMemory: 1, .audioLanguage: "",
        .subtitleLanguage: "", .subtitleAuto: 0, .subtitleFont: 0, .subtitleSize: 100,
        .subtitleColor: 0xFFFFFFFF, .subtitleBackground: 0, .subtitleEdge: 1, .subtitleEdgeColor: 0xFF000000,
        .subtitleBottom: 6, .subtitleEmbedded: true, .subtitleSearchLanguages: "",
        .autoSkipOpening: false, .autoSkipEnding: false, .autoSkipRecap: false, .autoSkipPreview: false, .autoSkipDelay: 0,
        .segmentMarks: true, .segmentButtonSeconds: 0, .openingColor: 0, .endingColor: 2, .recapColor: 4, .previewColor: 5,
        .upAction: 3, .okAction: 1, .seekConfirm: false, .liveMode: false, .swipeAction: 2, .volumeBrightness: true, .confirmExit: true, .autoPip: false,
        .torBoxOpenTorrents: true,
    ]

    static func register() {
        UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: defaults.map { ($0.key.rawValue, $0.value) }))
    }

    static func bool(_ key: Key) -> Bool { UserDefaults.standard.bool(forKey: key.rawValue) }
    static func int(_ key: Key) -> Int { UserDefaults.standard.integer(forKey: key.rawValue) }
    static func double(_ key: Key) -> Double { UserDefaults.standard.double(forKey: key.rawValue) }
    static func string(_ key: Key) -> String { UserDefaults.standard.string(forKey: key.rawValue) ?? "" }
}
