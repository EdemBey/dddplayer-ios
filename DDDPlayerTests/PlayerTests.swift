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
