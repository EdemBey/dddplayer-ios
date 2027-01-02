import AetherEngine
import AVFoundation
import Combine
import SwiftUI
import Torrent

/// Opens sources, keeps the playlist and the history. Playback itself is `engine`.
@MainActor
final class Player: ObservableObject {
    /// What is on the player screen.
    struct Session: Identifiable {
        let id = UUID()
        let source: Source
        var title: String
        var torrent: Torrent?
        var playlist: Playlist?
        /// The names of the torrent's videos: the caller's heading of an episode, else the file names.
        var titles: [Int: String] = [:]
        /// Of the torrent or the playlist.
        var file = 0
        /// The playlist is the files of a torrent that TorBox gives: the positions go to the history, not to Lampa.
        var isTorBox = false

        var episodes: [Episode] {
            if let torrent { return torrent.videos.map { Episode(id: $0.id, title: titles[$0.id] ?? $0.title) } }
            return playlist?.items.enumerated().map { Episode(id: $0.offset, title: $0.element.title, poster: $0.element.poster, group: $0.element.group) } ?? []
        }
    }

    struct Episode: Identifiable, Equatable {
        let id: Int
        let title: String
        var poster: String?
        var group: String?
    }

    /// Times are in seconds of the video.
    struct Chapter: Identifiable, Equatable { let id: Int, title: String, start: Double }
    struct Segment: Hashable {
        enum Kind: String { case op, ed, recap, preview }
        let kind: Kind, start: Double, end: Double
    }
    /// The same video with another sound, each in its own stream.
    struct Voiceover: Identifiable, Equatable { let id: String, name: String }

    let engine = AetherEngine()
    @Published var session: Session?
    @Published private(set) var failure: String?
    /// A link or a file that is a list of channels: the start screen shows it.
    @Published var channels: ChannelSelection?
    /// What is going on before the picture: TorBox adds the torrent and waits for its files.
    @Published private(set) var status: String?
    @Published private(set) var stats: Torrent.Stats?
    /// The start of a torrent is held back until the loading can keep up with the film; `seconds` are left, if it is known.
    struct TorrentHold: Equatable { var percent: Int, seconds: Int?, isLimited: Bool }
    @Published private(set) var torrentHold: TorrentHold?
    private var torrentStart: TorrentStart?
    /// The engine pauses a moment later than it is told to.
    private var isHeld = false
    @Published private(set) var history = Library.history
    /// Where the user is seeking to, until the picture is there.
    @Published private(set) var seekTarget: Double?
    /// "Seek after confirmation": the moment is chosen, the video stays where it is until OK.
    @Published private(set) var isChoosing = false
    /// A list in which a live stream has played: its videos are channels.
    @Published private(set) var isChannelList = false
    /// The channel that left/right chose, shown until it starts.
    @Published private(set) var zapTarget: Episode?
    /// Of Alloha: the server closes the session of a viewer who asks for pieces of the episode from all over it.
    private(set) var previewsBlocked = false
    private var zapping: Task<Void, Never>?

    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var segments: [Segment] = []
    /// The segment the "Skip" button is shown for.
    @Published private(set) var skippable: Segment?
    @Published private(set) var voiceovers: [Voiceover] = []
    @Published private(set) var voiceover: String?
    @Published private(set) var poster: URL?
    /// The second track of the subtitles shown at the same time (two languages): the overlay draws `engine.secondarySubtitleCues`.
    @Published private(set) var secondarySubtitles: Int?
    /// The saved position while the user is asked whether to go on from it.
    @Published private(set) var resumeQuestion: Double?
    @Published var audioDelay = 0.0 {
        didSet { if audioDelay != oldValue { engine.setAudioDelay(audioDelay) } }
    }
    /// The overlay moves the subtitles by it: the engine only decodes them, it has no offset of its own.
    @Published var subtitleDelay = 0.0

    private var loading: Task<Void, Never>?
    private var seeking: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var sources: [Task<Void, Never>] = []
    private var scopedFile: URL?
    /// Who gets the positions of a playlist: they are not in the history here.
    private var onWatched: ((Playlist.Item) -> Void)?
    private var subscriptions: Set<AnyCancellable> = []
    private lazy var music = AudioOverlay(engine: engine)

    // What the user chose in this playlist goes on to its next videos
    private var preferredQuality: String?
    private var preferredVoiceover: String?
    private var sessionAudio: String?
    private var sessionSubtitles: String?
    private var sessionSpeed: Float?
    /// The quality before the user's choice: it is back if the new one does not start.
    private var qualityBefore: Playlist.Quality?
    private var audioResolved = false, subtitlesResolved = false, audioByUser = false
    private var videoLoaded = false
    private var autoSkipped: Set<Segment> = []
    /// Those of the page and of the addresses it gave.
    private var externalSegments: [Segment] = []
    private var addedSubtitles: [ExternalSubtitleTrack] = []
    private var torBoxRetried = false
    private var playingURL: URL?
    /// Of the session, or of an item of Lampa's playlist (`TorrentServer`).
    private weak var playing: Torrent?
    /// How many times in a row the position was seen to move: `.playing` alone comes before the first frame.
    private var movedSteps = 0, lastPosition = 0.0
    /// The video of the last load: a reload of it (another quality) keeps the delays.
    private var loadedVideo: String?

    init() {
        // The picture is a bare layer without AVPlayerViewController, so the engine owns the audio session
        engine.nativeAudioSessionActivationEnabled = true
        engine.deactivatesAudioSessionOnStop = true
        // In the background the video is released, on the return it is paused at the same place
        engine.backgroundPlaybackEnabled = false
        engine.automaticallyRestoresForegroundVideo = true
        // The card of the system with the poster, and the keys of the remote: next, previous, pause, seek
        engine.ownsVideoNowPlayingSession = true
        engine.ownsVideoNowPlayingCommands = true
        engine.ownsSoftwareNowPlaying = true
        #if DEBUG
        // -mute 1: test runs make no sound on the Mac's speakers
        if UserDefaults.standard.bool(forKey: "mute") { engine.volume = 0 }
        #endif
        engine.$state.sink { [weak self] state in
            // The property gets its new value after this call
            Task { @MainActor in self?.changed(to: state) }
        }.store(in: &subscriptions)
        // The tracks come after the load, and in HLS one by one
        Publishers.Merge(engine.$audioTracks.map { _ in }, engine.$subtitleTracks.map { _ in }).sink { [weak self] in
            Task { @MainActor in
                await self?.readHLSAudio()
                self?.applyTracks()
            }
        }.store(in: &subscriptions)
        // A cover in the file (a Matroska attachment) is the picture of the card when Lampa gave no poster
        engine.$metadata.compactMap { $0?.artworkData }.sink { [weak self] data in
            Task { @MainActor in
                guard let self, self.session != nil, self.poster == nil else { return }
                self.engine.setNowPlayingMetadata(MediaMetadata(title: self.session?.title, artist: nil, album: nil, artworkData: data))
            }
        }.store(in: &subscriptions)
        Publishers.Merge3(engine.$mediaChapters.map { _ in }, engine.$discChapters.map { _ in }, engine.$duration.map { _ in }).sink { [weak self] in
            Task { @MainActor in self?.publishSegments() }
        }.store(in: &subscriptions)
    }

    // MARK: - Opening

    /// A link or a file from another app.
    func open(url: URL) {
        if url.isFileURL { return open(file: url) }
        guard let request = PlayRequest(url) else { return }
        // The keys of the Intent API besides the link (position, headers, subtitles, qualities) are for a link to a video
        if let playlist = PlayRequest.playlist(url, link: request.link, title: request.title) { return open(playlist) { _ in } }
        open(link: request.link, title: request.title)
    }

    func open(link: String, title: String? = nil) {
        guard let source = Source(link: link) else { return fail(String(localized: "This link is not supported")) }
        let name = URL(string: link).map { TorrentLogic.title($0.path) } ?? ""
        open(source, title: title ?? name)
    }

    func open(file: URL) {
        if FileBrowserLogic.isPlaylist(file.lastPathComponent) {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            // A file of HLS is a video
            if let data = try? Data(contentsOf: file), data.count < 32_000_000, case let text = String(decoding: data, as: UTF8.self), M3uParser.isList(text) {
                return openList(text, at: file, title: TorrentLogic.title(file.path))
            }
        }
        do {
            // Two bookmarks of one file may differ, the history knows the file by the first one
            let known = history.first { $0.source.fileURL?.standardizedFileURL == file.standardizedFileURL }
            open(try known?.source ?? Source(file: file), title: TorrentLogic.title(file.path))
        } catch { fail(error.localizedDescription) }
    }

    /// A torrent of Lampa whose address does not look like one: Jackett gives links like `/dl/…?file=…`, some lead to a magnet.
    func open(torrentAt link: String, title: String) {
        guard let url = URL(string: link), Playlist.isWeb(link), !TorrentLogic.isTorrentFile(url) else { return open(link: link, title: title) }
        close()
        session = Session(source: .link(link), title: title, file: 0)
        run { [self] in
            let target = TorrentLink()
            let source: Source
            do {
                source = .torrentFile(try await keepTorrentFile(url, delegate: target))
            } catch {
                guard let magnet = target.magnet else { throw error }
                source = .link(magnet)
            }
            try Task.checkCancellation()
            Task { self.open(source, title: title) }
        }
    }

    /// From the history: with the list it was watched in, when that is kept.
    func open(_ entry: HistoryEntry) {
        var stale = false
        let folder = entry.folder.flatMap { try? URL(resolvingBookmarkData: $0, bookmarkDataIsStale: &stale) }
        if let folder { FolderScope.keep(folder) }
        guard let playlist = entry.playlist(folder: folder) else { return open(entry.source, title: entry.title, file: entry.file) }
        open(playlist)
    }

    /// `file` of a torrent, by default the last watched one.
    func open(_ source: Source, title: String, file: Int? = nil) {
        close()
        // `so=` of a magnet link is the file that Lampa means; else the last watched one
        var magnetFile: Int?
        if case .link(let link) = source { magnetFile = TorrentNames.magnetFileIndex(link) }
        let file = file ?? magnetFile ?? history.first { $0.source == source }?.file
        session = Session(source: source, title: title, file: file ?? 0)
        run { [self] in
            if TorBox.opensTorrents, let torrent = try await torBoxInput(source) {
                return try await openTorBox(torrent, title: title, file: file)
            }
            // A link to a list of channels; one that played before is a video
            if case .link(let link) = source, let url = URL(string: link), M3uParser.mayBeList(url), !history.contains(where: { $0.source == source }),
               let content = try? await M3uParser.download(url), M3uParser.isList(content) {
                return openList(content, at: url, title: title)
            }
            try Task.checkCancellation()
            // As a list of one: only those have qualities
            if case .link(let link) = source, HlsVariants.mayBeMaster(link) {
                let entry = history.first { $0.source == source }
                var item = Playlist.Item(url: link, title: title)
                (item.headers, item.isLive) = (entry?.headers, entry?.isLive ?? false)
                return open(Playlist(items: [item]))
            }
            let opened = try await openTorrent(source)
            // Another source may be on the screen already
            try Task.checkCancellation()
            guard let torrent = opened else { return try await play(source) }
            guard let video = torrent.videos.first(where: { $0.id == file }) ?? torrent.videos.first else {
                throw TorrentError(errorDescription: String(localized: "There are no videos in this torrent"))
            }
            session?.torrent = torrent
            let names = TorrentNames.titles(caller: title, files: torrent.videos.map { ($0.path as NSString).lastPathComponent })
            session?.titles = Dictionary(uniqueKeysWithValues: zip(torrent.videos.map(\.id), names))
            try await play(video, of: torrent, title: session?.titles[video.id])
        }
    }

    /// The channels of an M3U list are chosen on the start screen; a list of one channel plays.
    private func openList(_ content: String, at url: URL, title: String) {
        close()
        var entries = M3uParser.parse(content, baseURL: url)
        // A list from the network must not lead to the files of the device or to the user's network folders
        if !url.isFileURL { entries = entries.filter { !["file", "smb"].contains(URL(string: $0.url)?.scheme?.lowercased()) } }
        guard !entries.isEmpty else { return fail(String(localized: "Playlist is empty")) }
        if entries.count == 1 { return open(Playlist.fromM3u(entries, start: 0)) }
        channels = ChannelSelection(title: title, entries: entries)
    }

    /// Videos from Lampa (its links live too short for the history: `onWatched` gets the positions) or from a folder, M3U, SMB, DLNA.
    func open(_ playlist: Playlist, onWatched: ((Playlist.Item) -> Void)? = nil) {
        close()
        self.onWatched = onWatched
        let item = playlist.items[playlist.start]
        session = Session(source: .link(item.url), title: item.title, playlist: playlist, file: playlist.start)
        run { [self] in try await playItem(playlist.start) }
    }

    func play(_ episode: Episode) {
        guard let session else { return }
        savePosition()
        addedSubtitles = []
        // They are about the previous video
        (qualityBefore, torBoxRetried) = (nil, false)
        if let video = session.torrent?.videos.first(where: { $0.id == episode.id }), let torrent = session.torrent {
            run { [self] in try await play(video, of: torrent, title: nil) }
        } else if session.playlist != nil {
            run { [self] in try await playItem(episode.id) }
        }
    }

    /// The links of the playing video in other qualities, the highest first.
    var qualities: [Playlist.Quality] { PlayerLogic.sorted(item?.qualities ?? []) }
    var item: Playlist.Item? { session.flatMap { $0.playlist?.items.indices.contains($0.file) == true ? $0.playlist?.items[$0.file] : nil } }

    /// By the user: the next videos of the playlist get this quality too.
    func select(_ quality: Playlist.Quality) {
        guard item?.url != quality.url else { return }
        qualityBefore = item?.qualities.first { $0.url == item?.url }
        preferredQuality = quality.name
        switchQuality(quality)
    }

    private func switchQuality(_ quality: Playlist.Quality) {
        guard let session, item?.url != quality.url else { return }
        savePosition()
        self.session?.playlist?.items[session.file].url = quality.url
        run { [self] in try await playItem(session.file) }
    }

    /// The next quality below the one playing, when the list has it.
    private var lowerQuality: Playlist.Quality? {
        let list = qualities
        guard let at = list.firstIndex(where: { $0.url == item?.url }), at + 1 < list.count else { return nil }
        return list[at + 1]
    }

    func retry() {
        guard let session else { return }
        if let item, session.playlist != nil {
            if let reference = TorBox.reference(item.url) { TorBox.forget(torrent: reference.torrent, file: reference.file) }
            return run { [self] in try await playItem(session.file) }
        }
        // Before the torrent is known, `file` is not a choice yet
        open(session.source, title: session.title, file: session.torrent == nil ? nil : session.file)
    }

    func close() {
        savePosition()
        loading?.cancel()
        seeking?.cancel()
        ticker?.cancel()
        watching?.cancel()
        cancelSources()
        music.stop()
        seekTarget = nil
        isChoosing = false
        stopZap()
        isChannelList = false
        stats = nil
        (torrentStart, torrentHold, isHeld) = (nil, nil, false)
        failure = nil
        status = nil
        // The torrent's files are deleted when the engine and the session release it
        engine.stop()
        session = nil
        onWatched = nil
        (preferredQuality, preferredVoiceover, sessionAudio, sessionSubtitles, sessionSpeed, qualityBefore, loadedVideo) = (nil, nil, nil, nil, nil, nil, nil)
        addedSubtitles = []
        resetVideo()
        scopedFile?.stopAccessingSecurityScopedResource()
        scopedFile = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func fail(_ message: String?) {
        PlayLog.add("error \(PlayLog.host(logTarget)): \(message ?? "unknown")")
        failure = message ?? String(localized: "Playback failed")
        status = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func clearFailure() { failure = nil }

    /// What the log says about the video: a link, of which only the host is written.
    private var logTarget: String {
        if let item { return item.url }
        if case .link(let link) = session?.source { return link }
        return "file:///"
    }

    /// One at a time: two files of a torrent opened together would delete each other's data.
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        let previous = loading
        previous?.cancel()
        // Ends the previous load, which may be waiting for data
        engine.stop(resetDisplayCriteria: false)
        (torrentStart, torrentHold, isHeld) = (nil, nil, false)
        // A seek meant for the previous video
        seeking?.cancel()
        seekTarget = nil
        isChoosing = false
        failure = nil
        cancelSources()
        music.stop()
        UIApplication.shared.isIdleTimerDisabled = true
        ticker?.cancel()
        playing = nil
        loading = Task {
            await previous?.value
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                // The engine throws before its new state gets to `changed(to:)`
                if case .error = engine.state, recover() { return }
                fail(playing?.error ?? engine.errorInfo.map(PlayerLogic.text(of:)) ?? error.localizedDescription)
            }
        }
    }

    /// nil if the source is not a torrent.
    private func openTorrent(_ source: Source) async throws -> Torrent? {
        await TorrentServer.shared.release()
        Torrent.maxPeers = Settings.int(.torrentPeers)
        switch source {
        case .file: return nil
        case .torrentFile(let name): return try await Torrent.open(Library.torrentFiles.appending(path: name).path)
        case .link(let link):
            if TorrentLogic.isMagnet(link) { return try await TorrentServer.open(magnet: link) }
            guard let url = URL(string: link), TorrentLogic.isTorrentFile(url) else { return nil }
            return try await Torrent.open(Library.torrentFiles.appending(path: try await keepTorrentFile(url)).path)
        }
    }

    private func keepTorrentFile(_ url: URL, delegate: URLSessionTaskDelegate? = nil) async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: url, delegate: delegate)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard code == 200 else {
            throw TorrentError(errorDescription: PlayerLogic.text(of: PlaybackErrorInfo(kind: .sourceRefused, message: "", underlyingCode: code)))
        }
        return try Library.keepTorrentFile(data)
    }

    private func play(_ source: Source) async throws {
        switch source {
        case .link(let link):
            guard let url = URL(string: link) else { throw URLError(.badURL) }
            var options = plainOptions(of: url)
            // A channel of a list, opened from the history
            options.httpHeaders = entryOfLink?.headers ?? [:]
            options.isLive = Self.isLive(url, entryOfLink?.isLive)
            try await load(Self.media(url), options: options)
        case .file(let bookmark):
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
            if url.startAccessingSecurityScopedResource() { scopedFile = url }
            try await load(.url(url), options: plainOptions(of: url))
        case .torrentFile: break // opened as a torrent
        }
    }

    /// What the history knows about a link opened from it without its playlist.
    private var entryOfLink: HistoryEntry? { session?.playlist == nil ? history.first { $0.source == session?.source } : nil }

    /// HLS tells by itself whether it is live, a list may be wrong about it.
    private static func isLive(_ url: URL?, _ hint: Bool?) -> Bool { hint == true && url?.pathExtension.lowercased() != "m3u8" }

    private static func media(_ url: URL) async throws -> MediaSource {
        guard let address = SmbAddress(url: url) else { return .url(url) }
        return try await SMBFiles.source(for: address)
    }

    private func play(_ video: TorrentFile, of torrent: Torrent, title: String?) async throws {
        session?.file = video.id
        session?.title = title ?? session?.titles[video.id] ?? video.title
        try await load(video, of: torrent, options: plainOptions(of: nil))
    }

    private func load(_ video: TorrentFile, of torrent: Torrent, options: LoadOptions) async throws {
        torrentStart = TorrentStart(limit: Settings.int(.torrentWait))
        watch(torrent)
        let stream = try await Task.detached { try torrent.stream(video) }.value
        try Task.checkCancellation()
        var options = options
        // MPEG-PS has no list of tracks: the engine reads 50 MB before the first frame to find them.
        // shortcut: a track that first appears later is missing; VOB gets more as it may have subtitles
        switch (video.path as NSString).pathExtension.lowercased() {
        case "mpg", "mpeg": (options.probesize, options.maxAnalyzeDuration) = (8 << 20, 5_000_000)
        case "vob": (options.probesize, options.maxAnalyzeDuration) = (24 << 20, 30_000_000)
        default: break
        }
        try await load(.custom(TorrentReader(stream: stream)), options: options)
    }

    /// The video of the playlist: its own headers and subtitles, the quality and the voiceover of the earlier videos.
    private func playItem(_ index: Int) async throws {
        session?.file = index
        guard session?.playlist?.items.indices.contains(index) == true, let playlist = session?.playlist else { throw URLError(.badURL) }
        carryOver(to: index)
        guard let item, playlist.isOwn || Playlist.isWeb(item.url) || TorBox.reference(item.url) != nil else { throw URLError(.badURL) }
        session?.title = item.title
        refreshItem()
        if isChannelList { rememberChannel() }
        var url = URL(string: item.url)
        var options = plainOptions(of: url)
        options.httpHeaders = item.headers ?? playlist.headers
        options.isLive = Self.isLive(url, item.isLive)
        if let reference = TorBox.reference(item.url) {
            url = try await TorBox.downloadURL(torrent: reference.torrent, file: reference.file, refresh: torBoxRetried)
            // The link of the CDN is for the video alone: the key of the account is not sent there
            options.httpHeaders = [:]
        }
        guard let url else { throw URLError(.badURL) }
        playingURL = url
        var subtitles: [ExternalSubtitleTrack] = []
        for entry in item.subtitles {
            var link = URL(string: entry.url)
            if let reference = TorBox.reference(entry.url) { link = try? await TorBox.downloadURL(torrent: reference.torrent, file: reference.file) }
            else if let address = link.flatMap(SmbAddress.init(url:)) {
                let asked = Date()
                link = try? await SMBFiles.subtitleFile(address)
                // The server is off: no wait for each of the files. A missing file is known at once
                if link == nil, asked.timeIntervalSinceNow < -3 { break }
            }
            if let link { subtitles.append(ExternalSubtitleTrack(url: link, name: entry.name.isEmpty ? nil : entry.name, language: Self.language(of: entry.name))) }
        }
        // `plainOptions` has those next to a file and the added ones
        options.externalSubtitles = subtitles + options.externalSubtitles
        if let reference = TorrentServer.reference(item.url) {
            let torrent = try await TorrentServer.shared.torrent(reference.hash)
            try Task.checkCancellation()
            guard let video = torrent.videos.first(where: { $0.id == reference.file }) else { throw URLError(.badURL) }
            return try await load(video, of: torrent, options: options)
        }
        try await load(Self.media(url), options: options)
    }

    /// The quality and the voiceover chosen earlier in this playlist, when the video has them in its list.
    private func carryOver(to index: Int) {
        guard var item = session?.playlist?.items[index] else { return }
        if let id = preferredVoiceover, let chosen = item.voiceovers.first(where: { $0.id == id }), !chosen.selected {
            Self.apply(chosen, to: &item)
        }
        if let name = preferredQuality, let quality = item.qualities.first(where: { $0.name == name }) { item.url = quality.url }
        session?.playlist?.items[index] = item
    }

    /// "Rus" or "eng" in the name of a subtitle file is its language.
    private static func language(of name: String) -> String? {
        name.split(whereSeparator: { !$0.isLetter }).lazy.compactMap { TrackLogic.primaryLanguage(String($0)) }.first { SubtitleLanguages.find($0) != nil }
    }

    private func load(_ source: MediaSource, options: LoadOptions = LoadOptions()) async throws {
        PlayLog.add("load \(PlayLog.host(logTarget))")
        var options = options
        if case .url(let url) = source { previewsBlocked = SeekPreviewLogic.isProtected(url) } else { previewsBlocked = false }
        // The optional side reader of the still ladder is a second request for the video
        options.generatesBackgroundScrubPreviews = Settings.bool(.seekPreview) && !previewsBlocked
        #if os(tvOS)
        options.matchContentEnabled = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? true
        #endif
        resetVideo()
        // The delays are of one video: another quality of it keeps them
        let video = "\(session?.id.uuidString ?? "")/\(session?.file ?? 0)"
        if video != loadedVideo { (audioDelay, subtitleDelay, loadedVideo) = (0, 0, video) }
        options.audioDelaySeconds = audioDelay
        let (position, question) = resumePoint()
        try await engine.load(source: source, startPosition: position > 0 ? position : nil, options: options)
        try Task.checkCancellation()
        videoLoaded = true
        // 0 would pause: the setting is not there yet
        let speed = sessionSpeed ?? Float(Settings.double(.defaultSpeed))
        engine.setRate(speed > 0 && item?.isLive != true && entryOfLink?.isLive != true ? speed : 1)
        if let question, ResumeRule.isMeaningful(question, duration: engine.duration) {
            engine.pause()
            resumeQuestion = question
        }
        applyTracks()
        publishSegments()
        startWatching()
        announce()
        resolveSources()
    }

    /// The options of a video that has no playlist: the languages, the subtitles next to a file, the sound.
    private func plainOptions(of file: URL?) -> LoadOptions {
        var options = LoadOptions()
        options.preferredAudioLanguages = TrackLogic.preferredLanguages(Settings.string(.audioLanguage))
        // The other modes are decided when the tracks are known
        if Settings.int(.subtitleAuto) == 0 { options.preferredSubtitleLanguages = TrackLogic.preferredLanguages(Settings.string(.subtitleLanguage)) }
        options.audioShaping = Self.shaping()
        options.externalSubtitles = (file.map(SubtitleFinder.sidecars) ?? []) + addedSubtitles
        return options
    }

    /// The sound of the settings: the voice, the number of channels, the loudness, the night mode, the subwoofer of a downmix.
    /// shortcut: the loudness boost of the Android player is a fixed gain; the engine raises the quiet sources to a target, 1 dB of boost is 1 LUFS up from -26
    static func shaping() -> AudioShaping {
        var shaping = AudioShaping()
        shaping.dialogueGainDB = Double(min(12, max(0, Settings.int(.voiceBoost))))
        // 0 is as in the source, 1 is 7.1, 2 is 5.1, 3 is 4.0, 4 is 2.0
        shaping.maxChannels = [nil, 8, 6, 4, 2][min(4, max(0, Settings.int(.outputChannels)))]
        let boost = Settings.int(.loudnessBoost) / 100
        if boost > 0 { shaping.loudnessTargetLUFS = -26 + Double(min(10, boost)) }
        if Settings.bool(.nightMode) { shaping.compressor = .night }
        shaping.lfeMixDB = [nil, -6, -3, 0, 3, 6][min(5, max(0, Settings.int(.lfeMix)))]
        return shaping
    }

    /// By the user: the next videos and the other qualities play at this speed too.
    func setSpeed(_ speed: Float) {
        sessionSpeed = speed
        engine.setRate(speed)
    }

    // MARK: - Where to start

    /// Where the video starts and the position to ask about. A position that Lampa (or the link) gives is applied at once;
    /// one of the player's own (the history) or known to the app goes by the setting "continue watching".
    private func resumePoint() -> (position: Double, question: Double?) {
        if let item, item.position > 0 { return (item.position, nil) }
        var saved = 0.0, duration = 0.0
        if let item, session?.playlist?.isOwn != true, session?.isTorBox != true {
            saved = item.knownPosition
        } else if let session, let entry = historyEntry {
            (saved, duration) = (entry.positions[historyFile] ?? 0, entry.duration)
        }
        guard ResumeRule.isMeaningful(saved, duration: duration) else { return (0, nil) }
        switch Settings.int(.resumeMode) {
        case 1: return (saved, nil)
        case 2: return (0, nil)
        default: return (0, saved)
        }
    }

    /// The record of what is playing. A video of an own playlist has one of its own, to be opened again without the list.
    private var historyEntry: HistoryEntry? {
        guard let item, session?.playlist?.isOwn == true else { return history.first { $0.source == session?.source } }
        guard let url = URL(string: item.url), url.isFileURL else { return history.first { $0.source == .link(item.link) } }
        // Two bookmarks of one file may differ
        return history.first { $0.source.fileURL?.standardizedFileURL == url.standardizedFileURL }
    }

    /// The number of the playing video in its record: the file of the torrent (TorBox gives its own numbers), 0 in an own playlist.
    private var historyFile: Int {
        guard let session else { return 0 }
        if session.playlist?.isOwn == true { return 0 }
        return item.flatMap { TorBox.reference($0.url)?.file } ?? session.file
    }

    /// By the user: a position to go on from, or the beginning.
    func answerResume(_ goOn: Bool) {
        let position = resumeQuestion
        resumeQuestion = nil
        // HLS may not know its duration yet, and `seek(to:)` needs it; the engine itself keeps an early seek
        if goOn, let position { startSeek(to: position, after: .zero) }
        engine.play()
    }

    // MARK: - TorBox

    /// What TorBox gets: a magnet link or the bytes of a .torrent file; nil for a video that is no torrent.
    private func torBoxInput(_ source: Source) async throws -> (magnet: String?, file: (name: String, data: Data)?)? {
        switch source {
        case .file: return nil
        case .torrentFile(let name): return (nil, (name, try Data(contentsOf: Library.torrentFiles.appending(path: name))))
        case .link(let link):
            if TorrentLogic.isMagnet(link) { return (link, nil) }
            guard let url = URL(string: link), TorrentLogic.isTorrentFile(url) else { return nil }
            let name = try await keepTorrentFile(url)
            return (nil, (url.lastPathComponent, try Data(contentsOf: Library.torrentFiles.appending(path: name))))
        }
    }

    private func openTorBox(_ input: (magnet: String?, file: (name: String, data: Data)?), title: String, file: Int?) async throws {
        try await playTorBox(try await TorBox.open(magnet: input.magnet, file: input.file) { [self] in status = $0 }, title: title, file: file)
    }

    /// A torrent of the TorBox library (its files are in the account already); the last watched file unless one is chosen.
    func open(torBox torrent: TorBox.Torrent, file: Int? = nil) {
        close()
        let source = Source.link("magnet:?xt=urn:btih:\(torrent.hash)")
        let file = file ?? history.first { $0.source == source }?.file
        session = Session(source: source, title: torrent.name, file: file ?? 0)
        run { [self] in try await playTorBox(torrent, title: torrent.name, file: file) }
    }

    private func playTorBox(_ torrent: TorBox.Torrent, title: String, file: Int?) async throws {
        status = nil
        try Task.checkCancellation()
        let videos = torrent.videos
        guard !videos.isEmpty else { throw TorrentError(errorDescription: String(localized: "There are no videos in this torrent")) }
        let names = TorrentNames.titles(caller: title, files: videos.map(\.displayName))
        let items = zip(videos, names).map { video, name in
            Playlist.Item(url: TorBox.link(torrent: torrent.id, file: video), title: name,
                          subtitles: torrent.subtitles(of: video).map { .init(name: $0.displayName, url: TorBox.link(torrent: torrent.id, file: $0)) })
        }
        let start = videos.firstIndex { $0.id == file } ?? 0
        session?.playlist = Playlist(items: items, start: start)
        // The history has the torrent, not its files
        session?.playlist?.isOwn = false
        session?.isTorBox = true
        try await playItem(start)
    }

    // MARK: - Features

    /// To the end of the segment; at the end of the episode it is the end of the episode.
    func skip(_ segment: Segment) { seek(to: SkipSegments.target(end: segment.end, duration: engine.duration)) }

    /// By the user: the next videos of the playlist get this voiceover too.
    func select(_ voiceover: Voiceover) {
        guard let session, var item, let chosen = item.voiceovers.first(where: { $0.id == voiceover.id }) else { return }
        preferredVoiceover = chosen.id
        guard !chosen.selected else { return }
        switchVoiceover(chosen, of: &item, at: session.file)
    }

    /// The position stays, and so does the quality when the new voiceover has it.
    private func switchVoiceover(_ chosen: Playlist.Voiceover, of item: inout Playlist.Item, at index: Int) {
        savePosition()
        // `savePosition` wrote the position to the item that is in the session
        let position = session?.playlist?.items[index].position ?? 0
        item.position = position
        Self.apply(chosen, to: &item)
        session?.playlist?.items[index] = item
        run { [self] in try await playItem(index) }
    }

    /// Each voiceover has its own stream and its own qualities: the link of the video is replaced, the quality stays
    /// when the voiceover has one of that name, else the link of the voiceover plays and the menu has "Auto".
    static func apply(_ chosen: Playlist.Voiceover, to item: inout Playlist.Item) {
        let name = item.qualities.first { $0.url == item.url }?.name
        let quality = chosen.qualities.first { $0.name == name }
        item.url = quality?.url ?? chosen.url
        item.qualities = quality != nil ? chosen.qualities : [Playlist.Quality(name: "Auto", url: chosen.url)] + chosen.qualities
        item.voiceovers = item.voiceovers.map { var voiceover = $0; voiceover.selected = $0.url == chosen.url; return voiceover }
    }

    /// The voices of an HLS stream with separate audio playlists. AVPlayer plays it, and the engine lists only the voice it plays.
    private struct HLSAudio {
        let item: AVPlayerItem
        var group: AVMediaSelectionGroup?
        var tracks: [TrackInfo] = []
    }
    @Published private var hlsAudio: HLSAudio?
    /// The chosen one: the engine opens the stream anew after the background, and AVPlayer starts with its own.
    private var hlsVoice: Int?

    /// Of the playing stream, when it has several voices.
    private var hlsVoices: HLSAudio? {
        guard engine.videoRoute == .remoteBypass, let hlsAudio, hlsAudio.item === engine.currentAVPlayer?.currentItem, hlsAudio.tracks.count > 1 else { return nil }
        return hlsAudio
    }

    var audioTracks: [TrackInfo] { hlsVoices?.tracks ?? engine.audioTracks }

    var activeAudioTrack: Int? {
        guard let voices = hlsVoices, let group = voices.group else { return engine.activeAudioTrackIndex }
        return voices.item.currentMediaSelection.selectedMediaOption(in: group)
            .flatMap { group.options.firstIndex(of: $0) }.map { voices.tracks[$0].id }
    }

    private func readHLSAudio() async {
        guard engine.videoRoute == .remoteBypass, let item = engine.currentAVPlayer?.currentItem, hlsAudio?.item !== item,
              let played = engine.audioTracks.first else { return }
        let group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        var tracks: [TrackInfo] = []
        for (index, option) in (group?.options ?? []).enumerated() {
            let title = option.commonMetadata.first { $0.commonKey == .commonKeyTitle }
            let name = try? await title?.load(.stringValue)
            tracks.append(TrackInfo(id: played.id + index, name: name ?? option.displayName, codec: played.codec,
                                    language: option.extendedLanguageTag, isDefault: option == group?.defaultOption))
        }
        guard item === engine.currentAVPlayer?.currentItem else { return }
        hlsAudio = HLSAudio(item: item, group: group, tracks: tracks)
        if let hlsVoice, hlsVoice != activeAudioTrack { selectTrack(audio: hlsVoice) }
    }

    private func selectTrack(audio id: Int) {
        guard let voices = hlsVoices, let group = voices.group else { return engine.selectAudioTrack(index: id) }
        guard let index = voices.tracks.firstIndex(where: { $0.id == id }) else { return }
        objectWillChange.send()
        hlsVoice = id
        voices.item.select(group.options[index], in: group)
    }

    /// By the user: remembered, unlike `selectTrack`.
    func selectAudio(_ index: Int) {
        guard let track = audioTracks.first(where: { $0.id == index }) else { return engine.selectAudioTrack(index: index) }
        audioByUser = true
        audioResolved = true
        sessionAudio = TrackLogic.audioSignature(track)
        // Once per video, the last choice: not every track that was tried on the way
        if Settings.int(.audioMemory) == 2 { TrackLogic.recordAudioChoice(sessionAudio!, label: audioName(track)) }
        remember(audio: index)
        selectTrack(audio: index)
    }

    /// nil turns them off.
    func selectSubtitles(_ index: Int?) {
        subtitlesResolved = true
        let tracks = engine.subtitleTracks
        let chosen = index.flatMap { index in tracks.first { $0.id == index } }
        sessionSubtitles = TrackLogic.subtitleSignature(chosen.map { .track($0) } ?? .off, in: tracks)
        remember(subtitles: index ?? -1)
        if index == nil || index == secondarySubtitles { toggleSecondarySubtitles(nil) }
        if let index { engine.selectSubtitleTrack(index: index) } else { engine.clearSubtitle() }
    }

    /// Shows a second track together with the chosen one; the same track again, or nil, takes it off.
    func toggleSecondarySubtitles(_ index: Int?) {
        if let index, index != secondarySubtitles {
            engine.selectSecondarySubtitleTrack(index: index)
            secondarySubtitles = index
        } else if secondarySubtitles != nil {
            engine.clearSecondarySubtitle()
            secondarySubtitles = nil
        }
    }

    /// The name of an audio track: the app knows the names of the tracks of its streams (X-DDD-Audio), the file often does not.
    func audioName(_ track: TrackInfo) -> String {
        let position = audioTracks.firstIndex { $0.id == track.id } ?? -1
        let hint = item?.audioNames.indices.contains(position) == true ? item?.audioNames[position] : nil
        return hint.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? PlayerLogic.trackName(track)
    }

    /// Selects the audio and the subtitles a video starts with, when they are known. Run again when the tracks change:
    /// in HLS they come one by one. Each is decided once per video.
    private func applyTracks() {
        guard session != nil, videoLoaded else { return }
        let audio = audioTracks, subtitles = engine.subtitleTracks
        let memory = remembered()
        // Of HLS only the playing voice is known until the others are read
        let voicesAreKnown = engine.videoRoute != .remoteBypass || hlsAudio?.item === engine.currentAVPlayer?.currentItem
        if !audioResolved, !audio.isEmpty, voicesAreKnown {
            audioResolved = true
            let mode = Settings.int(.audioMemory)
            let signatures = (sessionAudio.map { [$0] } ?? []) + (mode == 2 ? TrackLogic.audioStats.map(\.signature) : [])
            // The track of this video is kept unless the playlist has its own choice (and the setting is not "do not remember")
            let saved = sessionAudio == nil || mode == 0 ? memory.audio.flatMap { id in audio.first { $0.id == id } } : nil
            let pick = item?.audioPick.flatMap { audio.indices.contains($0) ? audio[$0] : nil }
            let target = saved ?? (sessionAudio == nil ? pick : nil) ?? (mode == 0 ? nil : TrackLogic.rememberedAudio(audio, signatures: signatures))
            if let target, target.id != activeAudioTrack { selectTrack(audio: target.id) }
        }
        if !subtitlesResolved, voicesAreKnown, !subtitles.isEmpty || sessionSubtitles == TrackLogic.subtitlesOffSignature {
            subtitlesResolved = true
            var target: TrackLogic.Subtitles?
            if let signature = sessionSubtitles {
                target = TrackLogic.findSubtitles(subtitles, signature: signature)
            } else if let id = memory.subtitles {
                target = id < 0 ? .off : subtitles.first { $0.id == id }.map { .track($0) }
            }
            if target == nil, sessionSubtitles != nil || memory.subtitles == nil {
                let language = audio.first { $0.id == activeAudioTrack }?.language
                target = TrackLogic.autoSubtitles(subtitles, mode: Settings.int(.subtitleAuto),
                                                  preferred: TrackLogic.preferredLanguages(Settings.string(.subtitleLanguage)), audioLanguage: language)
            }
            switch target {
            case .off: if engine.isSubtitleActive { engine.clearSubtitle() }
            case .track(let track): if track.id != engine.activeSubtitleTrackIndex || !engine.isSubtitleActive { engine.selectSubtitleTrack(index: track.id) }
            case nil: break
            }
        }
    }

    // MARK: - Tracks of a video that was watched

    private static let memoryKey = "video_tracks", memoryLimit = 200

    /// The audio and the subtitles the user chose for this video (a key of the app where the links are signed, else the link).
    private func remembered() -> (audio: Int?, subtitles: Int?) {
        guard let key = memoryKey, let entry = (UserDefaults.standard.dictionary(forKey: Self.memoryKey)?[key]) as? [String: Int] else { return (nil, nil) }
        return (entry["audio"], entry["subtitles"])
    }

    private func remember(audio: Int? = nil, subtitles: Int? = nil) {
        guard let key = memoryKey else { return }
        var all = UserDefaults.standard.dictionary(forKey: Self.memoryKey) ?? [:]
        var entry = all[key] as? [String: Int] ?? [:]
        if let audio { entry["audio"] = audio }
        if let subtitles { entry["subtitles"] = subtitles }
        entry["time"] = Int(Date.now.timeIntervalSince1970)
        all[key] = entry
        // The oldest go first
        if all.count > Self.memoryLimit {
            for old in all.sorted(by: { (($0.value as? [String: Int])?["time"] ?? 0) < (($1.value as? [String: Int])?["time"] ?? 0) }).prefix(all.count - Self.memoryLimit) { all[old.key] = nil }
        }
        UserDefaults.standard.set(all, forKey: Self.memoryKey)
    }

    private var memoryKey: String? {
        guard let session else { return nil }
        if let key = item?.key { return "key:\(key)" }
        if let item, !session.isTorBox { return item.url }
        switch session.source {
        case .link(let link): return "\(link)#\(historyFile)"
        case .torrentFile(let name): return "\(name)#\(historyFile)"
        case .file: return session.source.fileURL?.absoluteString
        }
    }

    // MARK: - Segments and chapters

    /// The chapters of the file, of the disc first; and the segments to skip with them.
    private func publishSegments() {
        guard session != nil else { return }
        let container = (engine.discChapters.isEmpty ? engine.mediaChapters : engine.discChapters).enumerated()
            .map { Chapter(id: $0.offset, title: $0.element.name, start: $0.element.startSeconds) }
        let duration = engine.duration
        // The segments of the chapters of the file are ahead of the others when they overlap, like the own ones
        let merged = SkipSegments.combine(SkipSegments.fromChapters(container, duration: duration), externalSegments)
        if merged != segments { segments = merged }
        let list = SkipSegments.mergeChapters(container, merged, duration: duration, title: Self.chapterTitle, episode: String(localized: "Episode"))
        if list != chapters { chapters = list; updateTrackCommands() }
    }

    private static func chapterTitle(_ kind: Segment.Kind) -> String {
        switch kind {
        case .op: return String(localized: "Opening")
        case .ed: return String(localized: "Ending")
        case .recap: return String(localized: "Recap")
        case .preview: return String(localized: "Preview")
        }
    }

    /// The segments of the page come at once, those of an address when the duration is known (they are chosen by it).
    private func loadSegments() {
        let item = item
        externalSegments = item?.segments ?? []
        publishSegments()
        guard let item, !item.segmentURLs.isEmpty || !item.aniskipURLs.isEmpty else { return }
        let index = session?.file, id = session?.id
        sources.append(Task { [weak self] in
            // Up to 20 seconds for the duration
            var duration = 0.0
            for _ in 0..<80 where duration <= 0 {
                guard let self, !Task.isCancelled, self.session?.id == id, self.session?.file == index else { return }
                duration = self.engine.duration
                if duration <= 0 { try? await Task.sleep(for: .milliseconds(250)) }
            }
            // AniSkip: the episode and its neighbours, only the results of the length of this video
            var matched: [[Segment]] = []
            for address in item.aniskipURLs {
                matched.append(await SiteAPI.fetch(address).map { SkipSegments.parseAniSkipMatching($0, duration: duration) } ?? [])
            }
            let listed = await SkipSegments.fromURLs(item.segmentURLs) { address in
                await SiteAPI.fetch(SkipSegments.url(address, duration: duration)).map { SkipSegments.parse($0, duration: duration) } ?? []
            }
            guard let self, !Task.isCancelled, self.session?.id == id, self.session?.file == index else { return }
            // The own ones are ahead of AniSkip when they overlap
            externalSegments = SkipSegments.combine(SkipSegments.combine(item.segments, SkipSegments.mergeByType(matched)), listed)
            publishSegments()
        })
    }

    /// Every quarter of a second: the segment for the button, and the one to skip by itself.
    private func startWatching() {
        watching?.cancel()
        watching = Task { [weak self] in
            while !Task.isCancelled {
                self?.watchPosition()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func watchPosition() {
        guard session != nil, engine.state == .playing || engine.state == .paused else { return skippableChanged(nil) }
        if !isChannelList, (session?.playlist?.items.count ?? 0) > 1, engine.isLive || item?.isLive == true {
            isChannelList = true
            rememberChannel()
        }
        let position = engine.clock.currentTime
        if position > lastPosition { movedSteps += 1 }
        lastPosition = position
        // Three seconds of playback: the video works, its next error starts the attempts anew
        if movedSteps == 12 { (qualityBefore, torBoxRetried) = (nil, false) }
        // While the user seeks, the position is on its way; while the user is asked about the position, nothing is skipped
        if seekTarget == nil, resumeQuestion == nil {
            let enabled = Set(zip([Settings.Key.autoSkipOpening, .autoSkipEnding, .autoSkipRecap, .autoSkipPreview], [Segment.Kind.op, .ed, .recap, .preview]).filter { Settings.bool($0.0) }.map(\.1))
            let delay = Double(SkipSegments.normalizeDelay(Settings.int(.autoSkipDelay)))
            if let next = SkipSegments.autoSkip(segments, at: position, skipped: autoSkipped, enabled: enabled, delay: delay) {
                autoSkipped.insert(next)
                return skip(next)
            }
        }
        // The button may go out before the end of the segment (the setting), and OK on the remote still skips all of it
        skippableChanged(SkipSegments.button(segments, at: position, buttonSeconds: SkipSegments.normalizeButtonSeconds(Settings.int(.segmentButtonSeconds))))
    }

    private func skippableChanged(_ segment: Segment?) { if skippable != segment { skippable = segment } }

    // MARK: - Qualities and voiceovers of the playlist

    /// The addresses that Lampa gave for the playing video: its qualities and its voiceovers are asked for once,
    /// and the choice of the earlier videos is applied when the list arrives.
    private func resolveSources() {
        guard let item, let index = session?.file else { return }
        let id = session?.id
        if item.qualities.isEmpty, let address = item.qualitySource {
            sources.append(Task { [weak self] in
                guard let body = await SiteAPI.fetch(address) else { return }
                let list = SiteAPI.qualities(descriptor: address, body: body)
                guard !list.isEmpty, let self, !Task.isCancelled, self.session?.id == id else { return }
                self.session?.playlist?.items[index].qualities = [Playlist.Quality(name: "Auto", url: item.url)] + list
                refreshItem()
                if self.session?.file == index, let name = preferredQuality, let quality = list.first(where: { $0.name == name }) { switchQuality(quality) }
            })
        }
        // A master playlist that Lampa gave no qualities for
        if item.qualities.isEmpty, item.qualitySource == nil, HlsVariants.mayBeMaster(item.url), let master = URL(string: item.url) {
            let headers = item.headers ?? session?.playlist?.headers ?? [:]
            sources.append(Task { [weak self] in
                guard let body = await SiteAPI.fetch(item.url, headers: headers) else { return }
                let list = HlsVariants.qualities(body, master: master)
                guard !list.isEmpty, let self, !Task.isCancelled, self.session?.id == id, self.session?.playlist?.items[index].url == item.url else { return }
                self.session?.playlist?.items[index].qualities = list
                refreshItem()
                if self.session?.file == index, let name = preferredQuality, let quality = list.first(where: { $0.name == name }) { switchQuality(quality) }
            })
        }
        if item.voiceovers.isEmpty, let address = item.voiceoverSource {
            sources.append(Task { [weak self] in
                guard let body = await SiteAPI.fetch(address) else { return }
                let list = SiteAPI.voiceovers(body)
                guard !list.isEmpty, let self, !Task.isCancelled, self.session?.id == id else { return }
                self.session?.playlist?.items[index].voiceovers = list
                refreshItem()
                // The voiceover of the earlier episodes: the video has played a second or two with its own until now
                if self.session?.file == index, var current = self.item, let preferred = preferredVoiceover,
                   let chosen = list.first(where: { $0.id == preferred }), !chosen.selected {
                    switchVoiceover(chosen, of: &current, at: index)
                }
            })
        }
    }

    private func cancelSources() {
        sources.forEach { $0.cancel() }
        sources = []
    }

    /// The lists of the playing video of the playlist, for the screen.
    private func refreshItem() {
        voiceovers = item?.voiceovers.map { Voiceover(id: $0.id, name: $0.name) } ?? []
        voiceover = item?.voiceovers.first { $0.selected }?.id
        poster = item?.poster.flatMap(URL.init)
    }

    /// What belongs to one video only.
    private func resetVideo() {
        (movedSteps, lastPosition) = (0, 0)
        videoLoaded = false
        audioResolved = false
        hlsVoice = nil
        subtitlesResolved = false
        audioByUser = false
        autoSkipped = []
        externalSegments = []
        secondarySubtitles = nil
        resumeQuestion = nil
        skippable = nil
        if !segments.isEmpty { segments = [] }
        if !chapters.isEmpty { chapters = [] }
        refreshItem()
    }

    // MARK: - Now Playing

    /// The card of the system: the title, the poster, and the keys for the next and the previous video.
    private func announce() {
        guard let session else { return }
        engine.setNowPlayingMetadata(MediaMetadata(title: session.title, artist: nil, album: nil, artworkData: nil))
        updateTrackCommands()
        loadSegments()
        music.start(item?.overlay)
        guard let poster else { return }
        let id = session.id
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: poster), data.count < 5_000_000 else { return }
            guard let self, self.session?.id == id, self.poster == poster else { return }
            self.engine.setNowPlayingMetadata(MediaMetadata(title: self.session?.title, artist: nil, album: nil, artworkData: data))
        }
    }

    /// The keys of the remote: the chapters when the video has them (the last one goes on to the next video), else the neighbour videos.
    private func updateTrackCommands() {
        var onNext: (@MainActor () -> Void)?, onPrevious: (@MainActor () -> Void)?
        if !chapters.isEmpty {
            onNext = { [weak self] in self?.nextChapter() }
            onPrevious = { [weak self] in self?.previousChapter() }
        } else {
            if let next = adjacent(1) { onNext = { [weak self] in self?.play(next) } }
            if let previous = adjacent(-1) { onPrevious = { [weak self] in self?.play(previous) } }
        }
        engine.setNowPlayingTrackCommands(next: onNext, previous: onPrevious)
    }

    // MARK: - Subtitles of the search

    /// What to search for, nil if the names of the video say nothing. `typed` is the user's own title.
    func subtitleQuery(typed: String? = nil) -> SubtitleSearch.Query? {
        guard let session else { return nil }
        let playing: SubtitleSearch.Query? = item?.tmdb.map { SubtitleSearch.Query(session.title, season: $0.season, episode: $0.episode, tmdb: $0.id) } ?? nameQuery
        return typed.map { SubtitleSearch.typedQuery($0, playing: playing, videoTitle: session.title) } ?? playing
    }

    private var nameQuery: SubtitleSearch.Query? {
        guard let session else { return nil }
        // The last part of a link is rarely the name ("720.mp4"), the one of a file usually is
        let fileName = item.flatMap { URL(string: $0.url)?.lastPathComponent } ?? session.source.fileURL?.lastPathComponent
        return session.source.fileURL != nil ? SubtitleSearch.query(fileName, session.title) : SubtitleSearch.query(session.title, fileName)
    }

    /// The title shown before the search, for the user to correct.
    var subtitleSearchTitle: String {
        guard let named = nameQuery else { return session?.title.trimmingCharacters(in: .whitespaces) ?? "" }
        return named.episode == nil && named.year != nil ? "\(named.title) (\(named.year!))" : named.title
    }

    /// The languages of the search: the chosen ones, else those of the settings and of the device, and English.
    var subtitleSearchLanguages: [String] {
        get {
            let chosen = Settings.string(.subtitleSearchLanguages).split(separator: ",").map(String.init)
            if !chosen.isEmpty { return chosen }
            let own = TrackLogic.preferredLanguages(Settings.string(.subtitleLanguage))
            var result: [String] = []
            for code in (own.isEmpty ? Locale.preferredLanguages.compactMap { TrackLogic.primaryLanguage($0) } : own) + ["en"] {
                for language in SubtitleLanguages.fromDevice(code) where !result.contains(language) { result.append(language) }
            }
            return result
        }
        set { UserDefaults.standard.set(newValue.joined(separator: ","), forKey: Settings.Key.subtitleSearchLanguages.rawValue) }
    }

    /// By TMDB's number if the app gave it; by the name if there is none or nothing was found for it.
    func searchSubtitles(_ query: SubtitleSearch.Query) async -> SubtitleSearch.Result? {
        let languages = subtitleSearchLanguages, key = OpenSubtitles.key ?? ""
        let byName = query.tmdb == nil ? nil : SubtitleSearch.byName(query, nameQuery)
        let found = await SubtitleSearch.search(query, languages: languages, key: key)
        guard let byName, found?.hits.isEmpty ?? true else { return found }
        return await SubtitleSearch.search(byName, languages: languages, key: key).flatMap { $0.hits.isEmpty ? nil : $0 } ?? found
    }

    func downloadSubtitles(_ hit: SubtitleSearch.Hit) async throws -> URL? {
        try await SubtitleSearch.download(hit, into: URL.cachesDirectory.appending(path: "subtitles"), key: OpenSubtitles.key ?? "")
    }

    /// Adds the file to the playing video and turns it on. It stays for the reloads of this video (another quality).
    func addSubtitles(file: URL, language: String? = nil) {
        let track = ExternalSubtitleTrack(url: file, name: file.deletingPathExtension().lastPathComponent, language: language)
        addedSubtitles.append(track)
        let info = engine.addExternalSubtitleTrack(track)
        selectSubtitles(info.id)
    }

    // MARK: - Playback

    private func changed(to state: PlaybackState) {
        // By now it may be the state of the previous video
        guard session != nil, engine.state == state else { return }
        switch state {
        case .playing:
            UIApplication.shared.isIdleTimerDisabled = true
            // The user has started it during the wait
            if isHeld { startTorrentNow() }
        case .paused:
            isHeld = torrentHold != nil
            UIApplication.shared.isIdleTimerDisabled = isHeld
        case .error:
            PlayLog.add("engine \(engine.errorInfo.map { "\($0.kind) \($0.underlyingCode ?? 0)" } ?? "error")")
            if failure == nil, !recover() { fail(playing?.error ?? engine.errorInfo.map(PlayerLogic.text(of:))) }
        case .ended:
            // A channel has no end: the connection is gone
            if engine.isLive || (item?.isLive == true && engine.duration <= 0) { return fail(nil) }
            savePosition()
            if let next = neighbour(1) { play(next) } else { close() }
        default: break
        }
    }

    /// After an error of the engine: another way to play the same video, false if there is none.
    private func recover() -> Bool {
        if let before = qualityBefore {
            // The quality of the user did not start: the one before it, from the same place
            qualityBefore = nil
            preferredQuality = before.name
            switchQuality(before)
        } else if let reference = item.flatMap({ TorBox.reference($0.url) }), !torBoxRetried, let index = session?.file {
            // The link of TorBox may have expired, or its node is out of reach: another link, another node
            torBoxRetried = true
            if let host = playingURL?.host?.lowercased() { TorBox.failedHosts.insert(host) }
            TorBox.forget(torrent: reference.torrent, file: reference.file)
            savePosition()
            run { [self] in try await playItem(index) }
        } else if let info = engine.errorInfo, [.nativeItemFailed, .softwarePipelineFailed, .dolbyVisionRequiresHardware].contains(info.kind), let lower = lowerQuality {
            // A quality the device cannot decode (4K in the simulator, Dolby Vision without hardware): try the next one down
            // The quality the user chose would be put back by `carryOver`
            if preferredQuality != nil { preferredQuality = lower.name }
            switchQuality(lower)
        } else {
            return false
        }
        return true
    }

    /// The next (1) or previous (-1) video of the torrent or the playlist.
    func neighbour(_ step: Int) -> Episode? {
        guard let episodes = session?.episodes, let index = episodes.firstIndex(where: { $0.id == session?.file }),
              episodes.indices.contains(index + step) else { return nil }
        return episodes[index + step]
    }

    /// The next or previous video; in a list of channels round the list.
    func adjacent(_ step: Int) -> Episode? {
        guard isChannelList, let episodes = session?.episodes, episodes.count > 1,
              let index = episodes.firstIndex(where: { $0.id == session?.file }) else { return neighbour(step) }
        return episodes[LiveChannels.wrapped(index, step, count: episodes.count)]
    }

    /// Left/right on a list of channels: the chosen one is shown, and it starts when the presses stop. OK starts it at once.
    func zap(_ step: Int) {
        guard let episodes = session?.episodes, episodes.count > 1,
              let index = episodes.firstIndex(where: { $0.id == (zapTarget?.id ?? session?.file) }) else { return }
        zapTarget = episodes[LiveChannels.wrapped(index, step, count: episodes.count)]
        zapping?.cancel()
        zapping = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { confirmZap() }
        }
    }

    @discardableResult func confirmZap() -> Bool {
        guard let target = zapTarget else { return false }
        stopZap()
        play(target)
        return true
    }

    func stopZap() {
        zapping?.cancel()
        if zapTarget != nil { zapTarget = nil }
    }

    /// The last channel of each list is the one it starts from the next time.
    private func rememberChannel() {
        guard let items = session?.playlist?.items, let file = session?.file, items.indices.contains(file) else { return }
        LiveChannels.remember(items[file].link, in: items.map(\.link))
    }

    /// The whole video, or the window of a live stream that the engine can rewind.
    var seekSpan: ClosedRange<Double>? {
        if engine.isLive { return engine.seekableLiveRange }
        return engine.duration > 0 ? 0...engine.duration : nil
    }

    /// The next chapter; after the last one, the next video.
    func nextChapter() {
        if let start = PlayerLogic.nextChapterStart(chapters, at: seekTarget ?? engine.clock.currentTime) { seek(to: start) }
        else if let next = neighbour(1) { play(next) }
    }

    func previousChapter() {
        if let start = PlayerLogic.previousChapterStart(chapters, at: seekTarget ?? engine.clock.currentTime) { seek(to: start) }
    }

    /// Presses in a row add up, the engine seeks once they stop: a seek in a torrent is expensive.
    func seek(by seconds: Double) { seek(to: (seekTarget ?? engine.clock.currentTime) + seconds, after: .milliseconds(500)) }

    func seek(to seconds: Double, after delay: Duration = .zero) {
        guard let span = seekSpan else { return }
        startSeek(to: min(max(span.lowerBound, seconds), span.upperBound), after: delay)
    }

    /// A press of left/right on the bar: with "seek after confirmation" only the moment is chosen.
    func press(by seconds: Double) {
        if Settings.bool(.seekConfirm) { choose(by: seconds) } else { seek(by: seconds) }
    }

    /// Only the moment moves; `confirmChoice` goes there. A forgotten choice is dropped after 15 s.
    private func choose(by seconds: Double) {
        guard let span = seekSpan else { return }
        preview(min(max(span.lowerBound, (seekTarget ?? engine.clock.currentTime) + seconds), span.upperBound))
        isChoosing = true
        seeking = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { cancelChoice() }
        }
    }

    func confirmChoice() {
        isChoosing = false
        if let target = seekTarget { startSeek(to: target, after: .zero) }
    }

    func cancelChoice() {
        guard isChoosing else { return }
        isChoosing = false
        seeking?.cancel()
        seekTarget = nil
    }

    private func startSeek(to target: Double, after delay: Duration) {
        seekTarget = target
        isChoosing = false
        seeking?.cancel()
        seeking = Task {
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return }
            await engine.seek(to: target)
            if !Task.isCancelled { seekTarget = nil }
        }
    }

    /// Moves the thumb while it is dragged, without seeking.
    func preview(_ seconds: Double) {
        guard seekSpan != nil else { return }
        seeking?.cancel()
        seekTarget = seconds
    }

    func savePosition() {
        // While the user is asked about the saved position, it must not be lost
        guard let session, videoLoaded, resumeQuestion == nil, engine.duration > 0, engine.clock.currentTime > 0 else { return }
        if var item {
            (item.position, item.duration) = (engine.clock.currentTime, engine.duration)
            onWatched?(item)
            // Watched to the end: the next time from the beginning
            if item.position > item.duration * 0.95 { item.position = 0 }
            self.session?.playlist?.items[session.file] = item
            // The files of TorBox and the own playlists are in the history, those of Lampa are not
            guard session.isTorBox || session.playlist?.isOwn == true else { return }
        }
        var source = session.source
        if let item, session.playlist?.isOwn == true {
            source = .link(item.link)
            // The path of a file means nothing after a restart, the bookmark does
            if let url = URL(string: item.url), url.isFileURL {
                guard let own = try? historyEntry?.source ?? Source(file: url) else { return }
                source = own
            }
        }
        var entry = history.first { $0.source == source } ?? HistoryEntry(source: source, title: session.title)
        if let item, session.playlist?.isOwn == true { (entry.headers, entry.isLive) = (item.headers, item.isLive ? true : nil) }
        if let playlist = session.playlist, playlist.isOwn {
            entry.keep(playlist.items, at: session.file)
            if let url = item.flatMap({ URL(string: $0.url) }), url.isFileURL, entry.folder == nil { entry.folder = try? url.deletingLastPathComponent().bookmarkData() }
        }
        entry.watched(file: historyFile, title: session.title, position: engine.clock.currentTime, duration: engine.duration)
        history.removeAll { $0.source == source }
        history.insert(entry, at: 0)
        Library.history = history
    }

    func forget(_ entry: HistoryEntry) {
        history.removeAll { $0 == entry }
        Library.history = history
        if case .torrentFile(let name) = entry.source {
            try? FileManager.default.removeItem(at: Library.torrentFiles.appending(path: name))
        }
    }

    private func watch(_ torrent: Torrent) {
        playing = torrent
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                // Waits for the network thread, so not on the main one
                guard let place = self.map({ ($0.engine.clock.currentTime, $0.engine.duration, Double($0.engine.playbackRate)) }) else { return }
                let (stats, error) = await Task.detached {
                    (torrent.stats(position: place.0, duration: place.1, speed: place.2), torrent.error)
                }.value
                guard !Task.isCancelled, let self else { return }
                self.stats = stats
                holdStart(torrent, stats)
                // A full disk: a waiting read would otherwise end in an unclear error
                if let error, failure == nil { fail(error) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// Notes the magnet link that an address leads to: URLSession does not follow such a redirect.
private final class TorrentLink: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private(set) var magnet: String?

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let link = request.url?.absoluteString, TorrentLogic.isMagnet(link) else { return completionHandler(request) }
        magnet = link
        completionHandler(nil)
    }
}

extension Player {
    private func holdStart(_ torrent: Torrent, _ stats: Torrent.Stats) {
        guard videoLoaded, resumeQuestion == nil, failure == nil, let decision = torrentStart?.decide(
            now: ProcessInfo.processInfo.systemUptime, position: engine.clock.currentTime, duration: engine.duration,
            buffered: engine.bufferedPosition, speed: Double(engine.playbackRate), stats: stats) else { return }
        guard case .wait(let percent, let seconds, let preload) = decision else { return startTorrentNow() }
        if torrentHold == nil {
            // The user has paused it: not ours to start
            guard engine.state == .playing else { return }
            engine.pause()
        }
        torrentHold = TorrentHold(percent: percent, seconds: seconds, isLimited: Settings.int(.torrentWait) >= 0)
        if let preload { Task.detached { torrent.preload(preload) } }
    }

    /// Ends the wait, whoever asks. Does nothing without one.
    func startTorrentNow() {
        torrentStart = nil
        if let playing { Task.detached { playing.preload(0) } }
        guard torrentHold != nil else { return }
        (torrentHold, isHeld) = (nil, false)
        engine.play()
    }
}

/// The rule of "continue watching": less than 5 seconds or more than 95 % is not worth a question.
enum ResumeRule {
    static func isMeaningful(_ position: Double, duration: Double) -> Bool {
        position >= 5 && (duration <= 0 || position / duration <= 0.95)
    }
}
