import Foundation
import Testing
@testable import Torrent

@Test func videosAreFilteredAndInNaturalOrder() {
    let files = ["Show/e10.mkv", "Show/e2.MKV", "Show/e2.srt", "Show/cover.jpg"].enumerated()
        .map { TorrentFile(id: $0.offset, path: $0.element, size: 1) }
    #expect(TorrentLogic.videos(files).map(\.id) == [1, 0])
    #expect(files[1].title == "e2")
}

@Test func trackerListSkipsBlankLinesAndWebTorrent() {
    #expect(TorrentLogic.parseTrackerList("udp://a:1/announce\n\nwss://b\r\n https://c/announce \n") == ["udp://a:1/announce", "https://c/announce"])
}

@Test func webSeedRootIsWhereTheSeedRedirects() throws {
    let seed = try #require(URL(string: "https://archive.org/download/")), path = "My Film/Часть 1/a b.mp4"
    func root(_ url: URL) -> String? { TorrentLogic.webSeedRoot(url, path: path, seed: seed) }
    let server = try #require(URL(string: "https://dn1.archive.org/0/items/"))
    #expect(root(server.appending(path: path)) == server.absoluteString)
    #expect(root(seed.appending(path: path)) == nil) // no redirect
    #expect(root(server.appending(path: "login.html")) == nil)
    #expect(root(server.appending(path: path).appending(queryItems: [URLQueryItem(name: "token", value: "1")])) == nil)
}

@Test func badLinkIsRefused() async {
    await #expect(throws: TorrentError.self) { _ = try await Torrent.open("magnet:?dn=nothing") }
}

/// Downloads from the real network: TORRENT_NETWORK_TEST=1 swift test
@Test(.enabled(if: ProcessInfo.processInfo.environment["TORRENT_NETWORK_TEST"] != nil), .timeLimit(.minutes(2)))
func streamsARealTorrent() async throws {
    // Sintel, Blender Foundation, CC BY
    let torrent = try await Torrent.open("magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10&dn=Sintel")
    let video = try #require(torrent.videos.first)
    let stream = try torrent.stream(video)
    func bytes(at position: Int64, count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count), got = 0
        while got < count {
            let n = out.withUnsafeMutableBytes { stream.read(at: position + Int64(got), into: $0.baseAddress! + got, size: count - got) }
            if n <= 0 { break }
            got += n
        }
        return Array(out.prefix(got))
    }
    // An MP4 begins with a box size and "ftyp"
    #expect(bytes(at: 0, count: 8).suffix(4) == Array("ftyp".utf8))
    // A jump to the middle and the very end
    #expect(bytes(at: video.size / 2, count: 300_000).count == 300_000)
    #expect(bytes(at: video.size - 10, count: 100).count == 10)
    // Cancel wakes a waiting read and blocks new ones until resume
    stream.cancel()
    #expect(bytes(at: 0, count: 8).isEmpty)
    stream.resume()
    #expect(bytes(at: 0, count: 8).count == 8)
    #expect(torrent.stats(position: 0, duration: 0, speed: 1).downloaded > 0)
}
