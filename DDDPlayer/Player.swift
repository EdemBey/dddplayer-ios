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
        /// Of the torrent or the playlist.
        var file = 0

        var episodes: [Episode] {
            if let torrent { return torrent.videos.map { Episode(id: $0.id, title: $0.title) } }
            return playlist?.items.enumerated().map { Episode(id: $0.offset, title: $0.element.title) } ?? []
        }
    }

    struct Episode: Identifiable, Equatable {
        let id: Int
        let title: String
    }

    /// Times are in seconds of the video.
    struct Chapter: Identifiable, Equatable { let id: Int, title: String, start: Double }
    struct Segment: Equatable {
        enum Kind: String { case op, ed, recap, preview }
        let kind: Kind, start: Double, end: Double
    }
    /// The same video with another sound, each in its own stream.
    struct Voiceover: Identifiable, Equatable { let id: String, name: String }

    let engine = AetherEngine()
    @Published var session: Session?
    @Published private(set) var failure: String?
    @Published private(set) var stats: Torrent.Stats?
    @Published private(set) var history = Library.history
    /// Where the user is seeking to, until the picture is there.
    @Published private(set) var seekTarget: Double?

    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var segments: [Segment] = []
    /// The segment the "Skip" button is shown for.
    @Published private(set) var skippable: Segment?
    @Published private(set) var voiceovers: [Voiceover] = []
    @Published private(set) var voiceover: String?
    @Published private(set) var poster: URL?
    /// The saved position while the user is asked whether to go on from it.
    @Published private(set) var resumeQuestion: Double?
    @Published var audioDelay = 0.0
    @Published var subtitleDelay = 0.0

    private var loading: Task<Void, Never>?
    private var seeking: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var scopedFile: URL?
    /// Who gets the positions of a playlist: they are not in the history here.
    private var onWatched: ((Playlist.Item) -> Void)?
    private var subscriptions: Set<AnyCancellable> = []

    init() {
        // The picture is a bare layer without AVPlayerViewController, so the engine owns the audio session
        engine.nativeAudioSessionActivationEnabled = true
        engine.deactivatesAudioSessionOnStop = true
        // In the background the video is released, on the return it is paused at the same place
        engine.backgroundPlaybackEnabled = false
        engine.automaticallyRestoresForegroundVideo = true
        #if DEBUG
        // -mute 1: test runs make no sound on the Mac's speakers
        if UserDefaults.standard.bool(forKey: "mute") { engine.volume = 0 }
        #endif
        engine.$state.sink { [weak self] state in
            // The property gets its new value after this call
            Task { @MainActor in self?.changed(to: state) }
        }.store(in: &subscriptions)
    }

    // MARK: - Opening

    /// A link or a file from another app.
    func open(url: URL) {
        if url.isFileURL { return open(file: url) }
        guard let request = PlayRequest(url) else { return }
        open(link: request.link, title: request.title)
    }

    func open(link: String, title: String? = nil) {
        guard let source = Source(link: link) else { return fail(String(localized: "This link is not supported")) }
        let name = URL(string: link).map { TorrentLogic.title($0.path) } ?? ""
        open(source, title: title ?? name)
    }

    func open(file: URL) {
        do {
            // Two bookmarks of one file may differ, the history knows the file by the first one
            let known = history.first { $0.source.fileURL?.standardizedFileURL == file.standardizedFileURL }
            open(try known?.source ?? Source(file: file), title: TorrentLogic.title(file.path))
        } catch { fail(error.localizedDescription) }
    }

    /// `file` of a torrent, by default the last watched one.
    func open(_ source: Source, title: String, file: Int? = nil) {
        close()
        let file = file ?? history.first { $0.source == source }?.file
        session = Session(source: source, title: title, file: file ?? 0)
        run { [self] in
            let opened = try await openTorrent(source)
            // Another source may be on the screen already
            try Task.checkCancellation()
            guard let torrent = opened else { return try await play(source) }
            guard let video = torrent.videos.first(where: { $0.id == file }) ?? torrent.videos.first else {
                throw TorrentError(errorDescription: String(localized: "There are no videos in this torrent"))
            }
            session?.torrent = torrent
            try await play(video, of: torrent, title: torrent.videos.count == 1 && !title.isEmpty ? title : nil)
        }
    }

    /// Videos from Lampa, its links live too short for the history.
    func open(_ playlist: Playlist, onWatched: @escaping (Playlist.Item) -> Void) {
        close()
        self.onWatched = onWatched
        let item = playlist.items[playlist.start]
        session = Session(source: .link(item.url), title: item.title, playlist: playlist, file: playlist.start)
        run { [self] in try await playItem(playlist.start) }
    }

    func play(_ episode: Episode) {
        guard let session else { return }
        savePosition()
        if let video = session.torrent?.videos.first(where: { $0.id == episode.id }), let torrent = session.torrent {
            run { [self] in try await play(video, of: torrent, title: nil) }
        } else if session.playlist != nil {
            run { [self] in try await playItem(episode.id) }
        }
    }

    /// The links of the playing video in other qualities.
    var qualities: [Playlist.Quality] { item?.qualities ?? [] }
    var item: Playlist.Item? { session.flatMap { $0.playlist?.items[$0.file] } }

    func select(_ quality: Playlist.Quality) {
        guard let session, item?.url != quality.url else { return }
        savePosition()
        self.session?.playlist?.items[session.file].url = quality.url
        run { [self] in try await playItem(session.file) }
    }

    /// The next quality below the one playing, when the list has it.
    private var lowerQuality: Playlist.Quality? {
        guard let item, item.qualities.count > 1,
              let at = item.qualities.firstIndex(where: { $0.url == item.url }), at + 1 < item.qualities.count else { return nil }
        return item.qualities[at + 1]
    }

    func retry() {
        guard let session else { return }
        if session.playlist != nil { return run { [self] in try await playItem(session.file) } }
        open(session.source, title: session.title, file: session.file)
    }

    func close() {
        savePosition()
        loading?.cancel()
        seeking?.cancel()
        ticker?.cancel()
        seekTarget = nil
        stats = nil
        failure = nil
        // The torrent's files are deleted when the engine and the session release it
        engine.stop()
        session = nil
        onWatched = nil
        scopedFile?.stopAccessingSecurityScopedResource()
        scopedFile = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func fail(_ message: String?) {
        failure = message ?? String(localized: "Playback failed")
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func clearFailure() { failure = nil }

    /// One at a time: two files of a torrent opened together would delete each other's data.
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        let previous = loading
        previous?.cancel()
        // Ends the previous load, which may be waiting for data
        engine.stop(resetDisplayCriteria: false)
        // A seek meant for the previous video
        seeking?.cancel()
        seekTarget = nil
        failure = nil
        UIApplication.shared.isIdleTimerDisabled = true
        loading = Task {
            await previous?.value
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { fail(engine.errorInfo?.message ?? error.localizedDescription) }
            }
        }
    }

    /// nil if the source is not a torrent.
    private func openTorrent(_ source: Source) async throws -> Torrent? {
        switch source {
        case .file: return nil
        case .torrentFile(let name): return try await Torrent.open(Library.torrentFiles.appending(path: name).path)
        case .link(let link):
            if TorrentLogic.isMagnet(link) { return try await Torrent.open(link) }
            guard let url = URL(string: link), TorrentLogic.isTorrentFile(url) else { return nil }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw URLError(.badServerResponse) }
            return try await Torrent.open(Library.torrentFiles.appending(path: Library.keepTorrentFile(data)).path)
        }
    }

    private func play(_ source: Source) async throws {
        switch source {
        case .link(let link):
            guard let url = URL(string: link) else { throw URLError(.badURL) }
            try await load(.url(url))
        case .file(let bookmark):
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
            if url.startAccessingSecurityScopedResource() { scopedFile = url }
            try await load(.url(url))
        case .torrentFile: break // opened as a torrent
        }
    }

    private func play(_ video: TorrentFile, of torrent: Torrent, title: String?) async throws {
        session?.file = video.id
        session?.title = title ?? video.title
        watch(torrent)
        let stream = try await Task.detached { try torrent.stream(video) }.value
        try Task.checkCancellation()
        try await load(.custom(TorrentReader(stream: stream)))
    }

    private func playItem(_ index: Int) async throws {
        session?.file = index
        guard let playlist = session?.playlist, let item, let url = URL(string: item.url) else { throw URLError(.badURL) }
        session?.title = item.title
        var options = LoadOptions()
        options.httpHeaders = playlist.headers
        options.externalSubtitles = item.subtitles.compactMap { subtitles in
            URL(string: subtitles.url).map { ExternalSubtitleTrack(url: $0, name: subtitles.name) }
        }
        try await load(.url(url), options: options)
    }

    private func load(_ source: MediaSource, options: LoadOptions = LoadOptions()) async throws {
        var options = options
        options.generatesBackgroundScrubPreviews = false // not shown
        #if os(tvOS)
        options.matchContentEnabled = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? true
        #endif
        let entry = history.first { $0.source == session?.source }
        let position = item?.position ?? entry?.positions[session?.file ?? 0] ?? 0
        try await engine.load(source: source, startPosition: position > 0 ? position : nil, options: options)
    }

    // MARK: - Features

    func skip(_ segment: Segment) { seek(to: segment.end) }
    func select(_ voiceover: Voiceover) {}
    func answerResume(_ goOn: Bool) { resumeQuestion = nil }
    /// By the user: remembered, unlike `engine.selectAudioTrack`.
    func selectAudio(_ index: Int) { engine.selectAudioTrack(index: index) }
    /// nil turns them off.
    func selectSubtitles(_ index: Int?) {
        if let index { engine.selectSubtitleTrack(index: index) } else { engine.clearSubtitle() }
    }

    // MARK: - Playback

    private func changed(to state: PlaybackState) {
        // By now it may be the state of the previous video
        guard session != nil, engine.state == state else { return }
        switch state {
        case .playing: UIApplication.shared.isIdleTimerDisabled = true
        case .paused: UIApplication.shared.isIdleTimerDisabled = false
        case .error:
            let info = engine.errorInfo
            // A quality the device cannot decode (4K in the simulator, Dolby Vision without hardware): try the next one down
            if failure == nil, let info, [.nativeItemFailed, .softwarePipelineFailed, .dolbyVisionRequiresHardware].contains(info.kind),
               let lower = lowerQuality {
                select(lower)
            } else if failure == nil {
                fail(session?.torrent?.error ?? info?.message)
            }
        case .ended:
            savePosition()
            if let next = neighbour(1) { play(next) } else { close() }
        default: break
        }
    }

    /// The next (1) or previous (-1) video of the torrent or the playlist.
    func neighbour(_ step: Int) -> Episode? {
        guard let episodes = session?.episodes, let index = episodes.firstIndex(where: { $0.id == session?.file }),
              episodes.indices.contains(index + step) else { return nil }
        return episodes[index + step]
    }

    /// Presses in a row add up, the engine seeks once they stop: a seek in a torrent is expensive.
    func seek(by seconds: Double) { seek(to: (seekTarget ?? engine.clock.currentTime) + seconds, after: .milliseconds(500)) }

    func seek(to seconds: Double, after delay: Duration = .zero) {
        guard engine.duration > 0 else { return }
        let target = min(max(0, seconds), engine.duration)
        seekTarget = target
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
        seeking?.cancel()
        seekTarget = seconds
    }

    func savePosition() {
        guard let session, engine.duration > 0, engine.clock.currentTime > 0 else { return }
        if var item {
            (item.position, item.duration) = (engine.clock.currentTime, engine.duration)
            onWatched?(item)
            // Watched to the end: the next time from the beginning
            if item.position > item.duration * 0.95 { item.position = 0 }
            self.session?.playlist?.items[session.file] = item
            return
        }
        var entry = history.first { $0.source == session.source } ?? HistoryEntry(source: session.source, title: session.title)
        entry.watched(file: session.file, title: session.title, position: engine.clock.currentTime, duration: engine.duration)
        history.removeAll { $0.source == session.source }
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
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                // Waits for the network thread, so not on the main one
                let (stats, error) = await Task.detached { (torrent.stats, torrent.error) }.value
                guard !Task.isCancelled, let self else { return }
                self.stats = stats
                // A full disk: a waiting read would otherwise end in an unclear error
                if let error, failure == nil { fail(error) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
