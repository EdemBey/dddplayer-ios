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

/// What the TorBox plugin of Lampa does without a TorBox key.
@MainActor @Suite(.serialized) struct TorrentServerTests {
    private func ask(_ body: [String: Any], origin: String? = nil) async throws -> (code: Int, answer: [String: Any]) {
        let server = try #require(LocalServer.shared.start())
        var request = URLRequest(url: server.appending(path: "ts/torrents"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    @Test func refusesWhatIsNotATorrent() async throws {
        #expect(try await ask(["action": "add", "link": "file:///etc/passwd"]).code == 400)
        #expect(try await ask(["action": "get", "hash": "zz"]).code == 400)
        #expect(try await ask(["action": "drop"]).code == 400)
        #expect(try await ask(["action": "get", "hash": String(repeating: "a", count: 40)], origin: "https://example.com").code == 403)
    }

    @Test func addressOfAFile() throws {
        let server = try #require(LocalServer.shared.start()).absoluteString, hash = String(repeating: "aB", count: 20)
        let found = try #require(TorrentServer.reference("\(server)/ts/stream/%D0%90%20b.mkv?link=\(hash)&index=3&play"))
        #expect(found.hash == hash.lowercased() && found.file == 2)
        #expect(TorrentServer.reference("http://192.168.0.2:8090/stream/a.mkv?link=\(hash)&index=3&play") == nil)
        #expect(TorrentServer.reference("\(server)/ts/stream/a.mkv?link=x&index=3") == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aClosedPlayerDoesNotWait() async throws {
        let waiting = Task { try await TorrentServer.shared.torrent(String(repeating: "0", count: 39) + "1") }
        try await Task.sleep(for: .seconds(1))
        waiting.cancel()
        let start = ContinuousClock.now
        _ = await waiting.result
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    /// TEST_RUNNER_TORRENTS: its magnets with a hexadecimal hash.
    @Test(.enabled(if: torrents.contains { $0.hasPrefix("magnet:") }), .timeLimit(.minutes(3))) func playsForLampa() async throws {
        let link = try #require(torrents.first { $0.hasPrefix("magnet:") })
        let hash = try #require(link.firstMatch(of: /btih:([0-9a-fA-F]{40})/)).1
        #expect(try await ask(["action": "add", "link": link, "title": "", "save_to_db": false]).code == 200)
        var files: [[String: Any]] = []
        for _ in 0..<90 where files.isEmpty {
            files = try await ask(["action": "get", "hash": String(hash)]).answer["file_stats"] as? [[String: Any]] ?? []
            try await Task.sleep(for: .seconds(1))
        }
        let id = try #require(files.first?["id"] as? Int), server = try #require(LocalServer.shared.baseURL)
        let url = "\(server.absoluteString)/ts/stream/video?link=\(hash)&index=\(id)&play"
        let player = Player()
        player.engine.volume = 0
        // The second time as after a return to the list
        for _ in 0..<2 {
            player.open(try #require(Playlist(json: #"{"title":"A"}"#, link: url)))
            let start = ContinuousClock.now
            while player.engine.state != .playing || player.engine.clock.currentTime < 0.5, player.failure == nil, ContinuousClock.now - start < .seconds(40) {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(player.failure == nil && player.engine.clock.currentTime >= 0.5 && player.stats != nil)
            player.close()
        }
    }
}
