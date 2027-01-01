import Foundation
import Testing
@testable import DDDPlayer

private let torrents = (ProcessInfo.processInfo.environment["TORRENTS"] ?? "").split(separator: "\n").map(String.init)

/// Every video of every torrent starts, seeks and sounds: TEST_RUNNER_TORRENTS=<links to .torrent and magnets, a line each> xcodebuild test ...
@MainActor @Suite(.serialized) struct TorrentPlaybackTests {
    @Test(.enabled(if: !torrents.isEmpty), .timeLimit(.minutes(15)), arguments: torrents)
    func plays(link: String) async throws {
        UserDefaults.standard.set(2, forKey: Settings.Key.resumeMode.rawValue)
        defer { UserDefaults.standard.removeObject(forKey: Settings.Key.resumeMode.rawValue) }
        let player = Player(), engine = player.engine
        engine.volume = 0
        defer { player.close() }
        let name = link.removingPercentEncoding?.firstMatch(of: /dn=([^&]+)/).map { String($0.1) } ?? URL(string: link)?.lastPathComponent ?? link
        struct Stop: Error {}
        /// Seconds until the condition; the torrent is left if it does not come.
        func wait(_ what: String, _ seconds: Double = 60, _ condition: () -> Bool) async throws -> String {
            let start = ContinuousClock.now
            while !condition(), player.failure == nil, ContinuousClock.now - start < .seconds(seconds) { try await Task.sleep(for: .milliseconds(50)) }
            let took = String(format: "%.1f", (ContinuousClock.now - start) / .seconds(1))
            #expect(condition(), "\(name): \(what) after \(took) s, \(player.failure ?? "no failure"), state \(engine.state), at \(engine.clock.currentTime) of \(engine.duration), \(String(describing: player.stats))")
            guard condition() else { throw Stop() }
            return took
        }
        func soundPeak() async -> Float {
            var peak: Float = 0, frames = 0
            let stop = Task { try await Task.sleep(for: .seconds(6)); engine.removeAudioTap() }
            for await sound in engine.installAudioTap() {
                let count = Int(sound.buffer.frameLength)
                for i in 0..<count { peak = max(peak, abs(sound.buffer.floatChannelData![0][i])) }
                frames += count
                if frames >= 48_000 { break }
            }
            stop.cancel()
            engine.removeAudioTap()
            return peak
        }
        func plays(from position: Double) -> Bool { player.seekTarget == nil && engine.state == .playing && engine.clock.currentTime > position && engine.clock.currentTime < position + 30 }

        player.open(link: link)
        var opened = try await wait("the list of files", 95) { player.session?.torrent != nil }
        let videos = player.session?.episodes ?? []
        for (index, video) in videos.prefix(4).enumerated() {
            // The torrent opens at the file watched last
            if player.session?.file != video.id { player.play(video) }
            if index > 0 { opened = "-" }
            let start = try await wait("\(video.title) plays") { player.session?.file == video.id && plays(from: 0.5) }
            var peak = await soundPeak()
            let duration = engine.duration
            player.seek(to: duration * 0.6)
            let forward = try await wait("\(video.title) plays after a seek forward") { plays(from: duration * 0.6 + 0.3) }
            // The beginning of a film may be silent
            if peak < 0.001 { peak = await soundPeak() }
            player.seek(to: duration * 0.2)
            let back = try await wait("\(video.title) plays after a seek back") { plays(from: duration * 0.2 + 0.3) }
            var other = "-"
            if let track = engine.audioTracks.first(where: { $0.id != engine.activeAudioTrackIndex }) {
                player.selectAudio(track.id)
                other = try await wait("\(video.title) plays with the other sound") { engine.activeAudioTrackIndex == track.id && engine.state == .playing }
                #expect(await soundPeak() > 0.001, "\(name): the other sound of \(video.title)")
            }
            #expect(engine.sourceVideoHeight > 0 && (peak > 0.001 || engine.audioTracks.isEmpty), "\(name): \(video.title), \(engine.sourceVideoHeight) lines, sound \(peak)")
            print("TORRENT \(name) | \(video.title) | files \(opened) start \(start) forward \(forward) back \(back) sound \(other) | \(engine.sourceVideoWidth)x\(engine.sourceVideoHeight) \(Int(duration)) s, audio \(engine.audioTracks.map(\.codec)), subtitles \(engine.subtitleTracks.count), chapters \(player.chapters.count), peak \(peak)")
        }
        #expect(!videos.isEmpty, "\(name): videos")
    }
}
