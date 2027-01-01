import Foundation
import Testing
@testable import DDDPlayer

/// The samples are those of server/turbo.test.mjs.
@Suite struct TurboTests {
    let base = "http://127.0.0.1:8790"

    @Test func playlistOfThePage() throws {
        let json = #"{"lang":"en","file":[{"title":"Season 1","folder":[{"title":"Episode 1","folder":[{"title":"(RU) DUB","file":"[720p]https://cdn-x.obrut.show/stream/a"}]}]}]}"#
        var text = Data(json.utf8).base64EncodedString()
        for (c, at) in [("r", 90), ("b", 50), ("t", 20)] {
            text.insert(contentsOf: "//" + Data("\(c)/\(c)/\(c)".utf8).base64EncodedString(), at: text.index(text.startIndex, offsetBy: at))
        }
        let file = try #require(Turbo.decodePlaylist("<script>new Player(\"H2wqmz4r3rISX\(text)\");</script>"))
        let episodes = try #require(file[0]["folder"] as? [[String: Any]])
        let voices = try #require(episodes[0]["folder"] as? [[String: Any]])
        #expect(voices[0]["title"] as? String == "(RU) DUB")
        #expect(Turbo.decodePlaylist("<html>verify</html>") == nil)
    }

    @Test func voices() {
        let file = { (name: String) in "[480p]https://cdn-x.obrut.show/\(name)1,[1080p]https://cdn-x.obrut.show/\(name)2,[Auto]https://cdn-x.obrut.show/\(name)3" }
        let voices = [["title": "TVShows", "file": file("a")], ["title": "TVShows", "file": file("b")]]
        let link = { (name: String) in base + "/turbo/stream.m3u8?u=https%3A%2F%2Fcdn-x.obrut.show%2F\(name)&s=0" }
        let out = Turbo.voiceovers(voices, playing: "https://cdn-x.obrut.show/b1", base: base, tail: "&s=0")
        #expect(out.map { $0["id"] as? String } == ["TVShows", "TVShows 2"])
        #expect(out.map { $0["selected"] as? Bool } == [false, true])
        #expect(out[1]["url"] as? String == link("b3"))
        #expect(out[1]["qualities"] as? [[String: String]] == [["name": "1080p", "url": link("b2")], ["name": "480p", "url": link("b1")]])
        let other = Turbo.voiceovers(voices, playing: "https://nope", base: base, tail: "")
        #expect(other.map { $0["selected"] as? Bool } == [true, false])
    }

    @Test func linksOfThePlaylistGoThroughTheServer() throws {
        let folder = "https://lucky.z.superdupercdn.com/t/h/s:1/"
        let playlist = try #require(URL(string: folder + "hls-v1-a3.m3u8?x=1"))
        let own = base + "/turbo/cdn/lucky.z.superdupercdn.com/t/h/s:1/"
        let text = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4,\n./seg1.ts\nhttps://other.example/x.m3u8\n\(folder)seg2.ts\n1080.mp4:hls:manifest-v1-a3.m3u8?t=1\n"
        #expect(Turbo.proxyPlaylist(text, of: playlist, base: base)
            == "#EXTM3U\n#EXT-X-MAP:URI=\"\(own)init.mp4\"\n#EXTINF:4,\n\(own)seg1.ts\nhttps://other.example/x.m3u8\n\(own)seg2.ts\n\(own)1080.mp4:hls:manifest-v1-a3.m3u8?t=1\n")
        #expect(Turbo.proxied(playlist, base: base) == own + "hls-v1-a3.m3u8?x=1")
        #expect(Turbo.unproxied("/turbo/cdn/lucky.z.superdupercdn.com/t/h/s:1/hls-v1-a3.m3u8?x=1") == playlist)
        for bad in ["/turbo/cdn/evil.com/x", "/turbo/cdn/superdupercdn.com.evil.com/x", "/turbo/cdn/evil.com#.superdupercdn.com/x",
                    "/turbo/cdn/a@evil.com/x", "/turbo/x"] {
            #expect(Turbo.unproxied(bad) == nil, "\(bad)")
        }
    }

    @Test func ownLink() {
        let own = { (domain: String?, id: String?, kp: String?, imdb: String?) in Turbo.ownEmbed(domain: domain, id: id, kinopoisk: kp, imdb: imdb) }
        #expect(own("abc.obrut.show", "x1", "123", nil) == "https://abc.obrut.show/embed/x1/kinopoisk/123")
        #expect(own("https://abc.obrut.show/", "x1", nil, "tt0816692") == "https://abc.obrut.show/embed/x1/imdb/tt0816692")
        #expect(own("abc", "x1", "1", nil) == "https://abc.obrut.show/embed/x1/kinopoisk/1")
        for (domain, id) in [("evil.com", "x1"), ("abc.obrut.show", ""), ("abc.obrut.show", "x/../y"), ("", "x1")] {
            #expect(own(domain, id, "1", nil) == nil)
        }
        #expect(own("abc.obrut.show", "x1", nil, "nope") == nil)
    }

    /// The address of the check, which is also open to the home network, gives nothing else.
    @Test func addressOfTheCheck() async throws {
        let address = try #require(LocalServer.shared.openCheck(at: "127.0.0.1"))
        defer { LocalServer.shared.closeCheck() }
        #expect(address != LocalServer.shared.baseURL?.absoluteString)
        for path in ["/", "/search?kinopoisk=1", "/ts/torrents", "/turbo/status", "/turbo/verify", "/embed/x/kinopoisk/1"] {
            let (_, answer) = try await URLSession.shared.data(from: URL(string: address + path)!)
            #expect((answer as? HTTPURLResponse)?.statusCode == 404, "\(path)")
        }
    }

    @Test func otherSitesAreRefused() async {
        let status = { (headers: [String: String]) in
            await Turbo.shared.route(path: "/turbo/status", target: "/turbo/status", params: [:], headers: headers, base: base)?.status
        }
        #expect(await status(["host": "127.0.0.1:8790"]) == 200)
        #expect(await status(["host": "127.0.0.1:8790", "origin": base]) == 200)
        #expect(await status(["host": "127.0.0.1:8790", "origin": "https://evil.com"]) == 403)
        #expect(await status(["host": "127.0.0.1:8790", "sec-fetch-site": "cross-site"]) == 403)
        #expect(await status(["host": "evil.com:8790"]) == 403)
    }
}
