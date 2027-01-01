import Foundation
import Testing
@testable import DDDPlayer

@Test func channelsKeepTheirOwnHeaders() {
    let text = "\u{FEFF}#EXTM3U\n#EXTINF:-1,A\n#EXTVLCOPT:http-user-agent=One\nhttp://a/1\n#EXTINF:-1,B\nhttp://b/2.ts\n#EXTINF:-1,Film\nhttp://c/3.mkv\n#EXTINF:60,Clip\nhttp://d/4"
    #expect(M3uParser.isPlaylist(text))
    let entries = M3uParser.parse(text, baseURL: nil)
    #expect(entries.map(\.isLive) == [true, true, false, false])
    let playlist = Playlist.fromM3u(entries, start: 0)
    #expect(playlist.items.map { $0.headers ?? [:] } == [["User-Agent": "One"], [:], [:], [:]] && playlist.headers.isEmpty)
    #expect(!M3uParser.isPlaylist("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\na.ts"))
    #expect(M3uParser.isList("http://a/1.mp4\nhttp://a/2.mp4") && !M3uParser.isList("#EXTM3U\n#EXT-X-VERSION:3\nhttp://a/1.m3u8") && !M3uParser.isList("<html>"))
}

@Test func badNumbersDoNotCrash() throws {
    for position in ["inf", "1e999", "nan"] {
        let url = try #require(URL(string: "ddd://play?url=https://a/b.mp4&poster=https://a/p.jpg&position=\(position)"))
        #expect(PlayRequest.playlist(url, link: "https://a/b.mp4", title: nil)?.items.first?.position == 0)
    }
    #expect(SmbLogic.parseAddress("smb://nas:70000/share") == nil && SmbLogic.parseAddress("nas:445/share")?.port == 445)
    #expect(SmbAddress(url: URL(string: "smb://nas:70000/share")!) == nil)
    #expect(PlayerTimelineView.format(1e30) == "99:59:59" && PlayerTimelineView.format(.infinity) == "0:00")
}

@Test func domainInTheUserField() {
    #expect(SmbLogic.account(user: " HOME\\me ", domain: "") == ("me", "HOME"))
    #expect(SmbLogic.account(user: "HOME\\me", domain: "X") == ("HOME\\me", "X"))
    #expect(SmbLogic.account(user: "me", domain: "") == ("me", ""))
}

/// The history of the versions before the headers of the channels is still read.
@Test func oldHistoryIsRead() throws {
    let entry = HistoryEntry(source: .link("http://a/1"), title: "A")
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
    json["headers"] = nil
    json["isLive"] = nil
    #expect(try JSONDecoder().decode(HistoryEntry.self, from: JSONSerialization.data(withJSONObject: json)) == entry)
}

/// A server that is off answers nothing for a long time: the cancelled load must not wait for it.
@Test(.timeLimit(.minutes(1))) func cancelledSmbDoesNotWait() async throws {
    let address = try #require(SmbLogic.parseAddress("10.255.255.1/share/a.mkv"))
    let start = ContinuousClock.now
    let task = Task { try await SMBFiles.source(for: address) }
    try await Task.sleep(for: .milliseconds(300))
    task.cancel()
    _ = await task.result
    #expect(ContinuousClock.now - start < .seconds(2))
}

/// An error of the chosen quality brings back the one before it: TEST_RUNNER_VIDEO=<link to a video>
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEO"] != nil), .timeLimit(.minutes(1)))
func brokenQualityGoesBack() async throws {
    let link = try #require(ProcessInfo.processInfo.environment["VIDEO"])
    let player = Player()
    player.engine.volume = 0
    let json = "{\"url\":\"\(link)\",\"quality\":[{\"name\":\"1080p\",\"url\":\"\(link)x\"},{\"name\":\"720p\",\"url\":\"\(link)\"}]}"
    player.open(try #require(Playlist(json: json, link: link))) { _ in }
    for _ in 0..<200 where player.engine.state != .playing { try await Task.sleep(for: .milliseconds(100)) }
    player.setSpeed(1.5)
    player.select(try #require(player.qualities.first))
    try await Task.sleep(for: .milliseconds(300))
    for _ in 0..<200 where player.engine.state != .playing || player.item?.url != link { try await Task.sleep(for: .milliseconds(100)) }
    #expect(player.engine.state == .playing && player.item?.url == link && player.failure == nil)
    #expect(player.engine.playbackRate == 1.5, "the speed stays")
    player.close()
}

/// When neither the chosen quality nor the one before it opens, the user gets an error, not endless attempts: TEST_RUNNER_VIDEO=<link to a video>
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEO"] != nil), .timeLimit(.minutes(1)))
func aQualityThatNeverPlaysEndsInAnError() async throws {
    let link = try #require(ProcessInfo.processInfo.environment["VIDEO"])
    let player = Player()
    let json = "{\"url\":\"\(link)x\",\"quality\":[{\"name\":\"1080p\",\"url\":\"\(link)y\"},{\"name\":\"720p\",\"url\":\"\(link)x\"}]}"
    player.open(try #require(Playlist(json: json, link: link + "x"))) { _ in }
    player.select(try #require(player.qualities.first))
    for _ in 0..<200 where player.failure == nil { try await Task.sleep(for: .milliseconds(100)) }
    #expect(player.failure != nil && player.item?.url == link + "x")
    player.close()
}

/// A media server in the local network, found by the search: TEST_RUNNER_DLNA=<its name>, with more videos than it gives in one page.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DLNA"] != nil), .timeLimit(.minutes(1)))
func findsTheMediaServer() async throws {
    let name = try #require(ProcessInfo.processInfo.environment["DLNA"])
    let server = try #require(await DlnaClient.discover().first { $0.name == name })
    let entries = try #require(await DlnaClient.browse(server, objectId: DlnaLogic.rootId))
    #expect(!entries.isEmpty && Set(entries.map(\.id)).count == entries.count)
    #expect(entries.count == 7)
}
