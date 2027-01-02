import Foundation
import Testing
@testable import DDDPlayer

/// Plays a torrent with several videos: TEST_RUNNER_SHOW=<link to .torrent or magnet> xcodebuild test ...
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["SHOW"] != nil), .timeLimit(.minutes(2)))
func playsEpisodesAndResumes() async throws {
    let link = try #require(ProcessInfo.processInfo.environment["SHOW"])
    func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
        #expect(condition(), "\(what)")
    }
    // The last position is applied at once: the default is to ask
    UserDefaults.standard.set(1, forKey: Settings.Key.resumeMode.rawValue)
    defer { UserDefaults.standard.removeObject(forKey: Settings.Key.resumeMode.rawValue) }
    let player = Player()
    player.engine.volume = 0
    /// The loudest decoded sample of the next second: the speakers are muted, the decoder is not.
    func soundPeak() async -> Float {
        var peak: Float = 0, frames = 0
        for await sound in player.engine.installAudioTap() {
            let count = Int(sound.buffer.frameLength)
            for i in 0..<count { peak = max(peak, abs(sound.buffer.floatChannelData![0][i])) }
            frames += count
            if frames >= 48_000 { break }
        }
        player.engine.removeAudioTap()
        return peak
    }
    if let old = player.history.first(where: { $0.source == .link(link) }) { player.forget(old) }
    func isPlaying(_ title: String, from position: Double) -> Bool {
        player.session?.title == title && player.engine.state == .playing && player.engine.clock.currentTime > position
    }

    player.open(link: link)
    try await wait("the first episode plays") { player.neighbour(1) != nil && player.engine.clock.currentTime > 1 }
    let first = try #require(player.session?.title)
    let next = try #require(player.neighbour(1))
    #expect(await soundPeak() > 0.001, "the first episode has sound")

    player.seek(by: 10)
    player.seek(by: 10)
    try await wait("presses add up to 20 seconds") { player.seekTarget == nil && isPlaying(first, from: 20) }

    // Impatient: a seek, the last episode and at once the second one
    player.seek(by: 10)
    player.play(try #require(player.session?.episodes.last))
    player.play(next)
    try await wait("the next episode plays") { isPlaying(next.title, from: 1) }
    #expect(player.engine.clock.currentTime < 15)
    #expect(await soundPeak() > 0.001, "the next episode has sound")
    #expect(player.engine.volume == 0)

    // Back to the first one: its files were deleted, its position was not
    player.play(try #require(player.neighbour(-1)))
    try await wait("the first episode continues") { isPlaying(first, from: 20) }

    await player.engine.seek(to: player.engine.duration - 1)
    try await wait("the end starts the next episode") { isPlaying(next.title, from: 0.5) }

    player.close()
    #expect(player.session == nil)
    player.open(link: link)
    player.open(link: link)
    try await wait("the torrent continues with the last episode") { isPlaying(next.title, from: 0.5) }
    #expect(player.failure == nil)
    player.close()
}

/// One at a time: they change the same settings.
@Suite(.serialized) struct PlaybackTests {
/// Plays a video of a playlist with what Lampa sends beside it: TEST_RUNNER_VIDEO=<link to a video of 10 s or more> xcodebuild test ...
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEO"] != nil), .timeLimit(.minutes(2)))
func playsPlaylistWithSegmentsAndAsksToResume() async throws {
    let link = try #require(ProcessInfo.processInfo.environment["VIDEO"])
    func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
        #expect(condition(), "\(what)")
    }
    let store = UserDefaults.standard
    let keys = [Settings.Key.autoSkipOpening, .autoSkipDelay, .resumeMode, .defaultSpeed]
    let before = keys.map { store.object(forKey: $0.rawValue) }
    defer { for (key, value) in zip(keys, before) { store.set(value, forKey: key.rawValue) } }
    store.set(false, forKey: Settings.Key.autoSkipOpening.rawValue)
    store.set(0, forKey: Settings.Key.autoSkipDelay.rawValue)
    store.set(0, forKey: Settings.Key.resumeMode.rawValue)
    store.set(1.0, forKey: Settings.Key.defaultSpeed.rawValue)

    func playlist(positions: String) throws -> Playlist {
        let headers = #"{"X-DDD-Segments":"{\"0\":[{\"type\":\"op\",\"startTime\":0,\"endTime\":3}]}","X-DDD-Positions":"\#(positions)"}"#
        return try #require(Playlist(json: #"{"url":"\#(link)","headers":\#(headers),"playlist":[{"url":"\#(link)","title":"One"}]}"#, link: link))
    }
    let player = Player()
    player.engine.volume = 0

    // A segment with the button, skipped by the button
    player.open(try playlist(positions: "{}")) { _ in }
    try await wait("plays") { player.engine.state == .playing && player.engine.clock.currentTime > 0 }
    try await wait("the button") { player.skippable != nil }
    #expect(player.segments == [.init(kind: .op, start: 0, end: 3)] && player.chapters.first?.title == "Opening")
    #expect(player.resumeQuestion == nil)
    player.skip(try #require(player.skippable))
    try await wait("the segment is skipped") { player.engine.clock.currentTime >= 3 && player.seekTarget == nil }
    try await wait("the button goes") { player.skippable == nil }
    player.close()

    // The same by itself, and the position the app knows is asked about
    store.set(true, forKey: Settings.Key.autoSkipOpening.rawValue)
    player.open(try playlist(positions: #"{\"0\":6000}"#)) { _ in }
    try await wait("the question") { player.resumeQuestion != nil }
    try await wait("paused for the question") { player.engine.state == .paused }
    #expect(player.resumeQuestion == 6 && player.engine.clock.currentTime < 3, "the segment is not skipped while the user is asked")
    player.answerResume(true)
    try await wait("goes on from the position") { player.engine.state == .playing && player.engine.clock.currentTime >= 6 }
    #expect(player.resumeQuestion == nil && player.failure == nil)
    player.close()

    // Started from the beginning, the segment is skipped without the button
    player.open(try playlist(positions: "{}")) { _ in }
    try await wait("auto skip") { player.engine.clock.currentTime >= 3 }
    player.close()
}

/// A folder played as a list is in the history file by file: TEST_RUNNER_FOLDER=<folder with 1.mkv and 2.mkv of 30 s or more> xcodebuild test ...
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["FOLDER"] != nil), .timeLimit(.minutes(2)))
func folderGoesToTheHistory() async throws {
    let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["FOLDER"]))
    let files = ["1.mkv", "2.mkv"].map { folder.appending(path: $0) }
    func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
        #expect(condition(), "\(what)")
    }
    UserDefaults.standard.set(1, forKey: Settings.Key.resumeMode.rawValue)
    defer { UserDefaults.standard.removeObject(forKey: Settings.Key.resumeMode.rawValue) }
    let player = Player()
    player.engine.volume = 0
    func entry(_ file: URL) -> HistoryEntry? { player.history.first { $0.source.fileURL?.standardizedFileURL == file.standardizedFileURL } }
    files.forEach { file in entry(file).map(player.forget) }
    defer { files.forEach { file in entry(file).map(player.forget) } }

    let items = files.map { Playlist.Item(url: $0.absoluteString, title: $0.lastPathComponent) }
    player.open(Playlist(items: items))
    try await wait("plays") { player.engine.state == .playing && player.engine.clock.currentTime > 0 }
    #expect(player.engine.subtitleTracks.count == 2, "the files next to the video")
    player.seek(to: 20)
    try await wait("seeks") { player.seekTarget == nil && player.engine.clock.currentTime >= 20 }
    player.play(try #require(player.neighbour(1)))
    try await wait("the next file") { player.session?.title == "2.mkv" && player.engine.state == .playing && player.engine.clock.currentTime > 0.5 }
    #expect(player.engine.clock.currentTime < 15)
    player.close()

    let saved = try #require(entry(files[0]))
    #expect((saved.positions[0] ?? 0) >= 20 && entry(files[1]) != nil)
    player.open(saved.source, title: saved.title)
    try await wait("goes on without the list") { player.engine.state == .playing && player.engine.clock.currentTime >= 20 }
    player.close()
    // The history keeps the list: the next file is there after the resume
    player.open(saved)
    try await wait("goes on with the list") { player.engine.state == .playing && player.engine.clock.currentTime >= 20 }
    #expect(player.neighbour(1)?.title == "2.mkv", "the next file of the folder")
    player.close()
    player.open(Playlist(items: items))
    try await wait("goes on in the list") { player.engine.state == .playing && player.engine.clock.currentTime >= 20 }
    player.close()
    #expect(player.failure == nil)
}
}

/// A master playlist with several voices, each in its own playlist (Collaps): TEST_RUNNER_HLS_VOICES=<its address> xcodebuild test ...
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["HLS_VOICES"] != nil), .timeLimit(.minutes(1)))
func voicesOfHLSAreListedAndSwitched() async throws {
    let player = Player()
    player.engine.volume = 0
    defer { player.close() }
    player.open(link: try #require(ProcessInfo.processInfo.environment["HLS_VOICES"]))
    while player.audioTracks.count < 2 { try await Task.sleep(for: .milliseconds(200)) }
    let other = try #require(player.audioTracks.first { $0.id != player.activeAudioTrack })
    player.selectAudio(other.id)
    try await Task.sleep(for: .seconds(1))
    #expect(player.activeAudioTrack == other.id)
    // As after the background
    let item = player.engine.currentAVPlayer?.currentItem
    try await player.engine.reloadAtCurrentPosition()
    while player.engine.currentAVPlayer?.currentItem === item || player.audioTracks.count < 2 { try await Task.sleep(for: .milliseconds(200)) }
    try await Task.sleep(for: .seconds(1))
    #expect(player.activeAudioTrack == other.id, "the voice stays")
}
