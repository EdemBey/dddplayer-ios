import Foundation
import Testing
import UIKit
@testable import DDDPlayer

@Test func allohaBorthMatchesThePlayer() {
    // Captured from a live player page together with the Borth it sent (server/alloha-sign.test.mjs).
    let viewport = "GrQENotW5DxG1cVJ52p1B1LlmVkUT2W2GGXc1tMw1tUhZtl68w3HRyWqaaZdWGWk2TTTX30HceQVVWVcNMOaMMNW"
    let signed = "cGlWWW16NkQ1M2t8MTc5NTMwMTE5OXw3a3pDc01HeHNLQmtRVVVxVkUyWUo2VThWc21GaWZqa2tBZGtGdGJ1WXlr"
    #expect(AllohaSign.borthFor(viewport) == AllohaSign.yb + "|" + signed)
    for viewport in ["a", "abc", viewport, String(repeating: "x", count: 64)] {
        let out = String(AllohaSign.borthFor(viewport).dropFirst(AllohaSign.yb.count + 1))
        #expect(out.count == viewport.count)
        #expect(out.sorted() == viewport.sorted())
    }
}

@Test func allohaPickQuality() throws {
    let have = ["360": "a", "720": "b"]
    #expect(try AllohaSign.pickQuality(have, "1080") == "720")
    #expect(try AllohaSign.pickQuality(have, "500") == "360")
    #expect(try AllohaSign.pickQuality(have, "360") == "360")
    #expect(try AllohaSign.pickQuality(have, "240") == "360")
    #expect(try AllohaSign.pickQuality(have, "") == "360")
    #expect(try AllohaSign.pickQuality(["720": "b"], "360") == "720")
    #expect(throws: AllohaError.self) { try AllohaSign.pickQuality([:], "1080") }
}

@Test func allohaEpisodeKey() {
    let a = "https://lutheran-as.stravers.live/?token_movie=aaa&token=t&translation=197&season=1&episode=4"
    let b = "https://lutheran-as.stravers.live/?token_movie=aaa&token=t&translation=197&season=1&episode=5"
    let c = "https://lutheran-as.stravers.live/?token_movie=bbb&token=t&translation=197&season=1&episode=4"
    let junk = a + "&x=1"
    #expect(AllohaSign.episodeKey(a) != AllohaSign.episodeKey(b))
    #expect(AllohaSign.episodeKey(a) != AllohaSign.episodeKey(c))
    #expect(AllohaSign.episodeKey(a) == AllohaSign.episodeKey(junk))
    #expect(AllohaSign.episodeKey("https://x.live/embed?id=1") != AllohaSign.episodeKey("https://x.live/embed?id=2"))
}

@Test func allohaMapPlaylist() {
    var seen: [(String, Double?, Int)] = []
    let pl = [
        "#EXTM3U",
        "#EXT-X-MAP:URI=\"init.mp4\"",
        "#EXTINF:6.0,", "seg-1.m4s",
        "#EXTINF:4.0,", "seg-2.m4s",
        "#EXT-X-DISCONTINUITY",
        "#EXTINF:6.0,", "seg-3.m4s",
        "stray.m4s",
        "#EXT-X-ENDLIST",
    ].joined(separator: "\n")
    _ = AllohaSign.mapPlaylist(pl, "https://cdn.example/0/x/index.m3u8") { url, t, n in
        seen.append((String(url.split(separator: "/").last ?? ""), t, n))
        return url
    }
    #expect(seen.map(\.0) == ["init.mp4", "seg-1.m4s", "seg-2.m4s", "seg-3.m4s", "stray.m4s"])
    #expect(seen.map(\.1) == [nil, 0, 6, 10, nil])
    #expect(seen.map(\.2) == [0, 0, 1, 2, 3]) // the segments' numbers: the heartbeat follows consecutive ones only
    var variants: [Double?] = []
    _ = AllohaSign.mapPlaylist("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nindex-1.m3u8", "https://cdn.example/0/x/master.m3u8") { url, t, _ in
        variants.append(t)
        return url
    }
    #expect(variants == [nil])
}

@Test func allohaPlaceIsTheViewersAlone() {
    let p = AllohaSign.Place()
    func all(_ n: Int...) -> [Bool] { n.map { p.served($0) } }
    #expect(all(190, 272, 25, 191, 191, 211, 4, 192) == [true, false, false, true, false, false, false, true])
    // a seek: one alone is not the viewer's yet
    #expect(all(20, 300, 21, 22) == [false, false, true, true])
}

@Test func allohaTrustsOnlyPublicHosts() {
    let tokens = "?token_movie=m&token=t"
    for (url, ok) in [
        ("https://a.stravers.live/" + tokens, true), ("https://sansa.standoffyc.com/", true),
        ("http://sansa.standoffyc.com/", false), ("https://evilstandoffyc.com/", false), ("https://standoffyc.com.evil.com/", false),
        // a domain that moved: named by the page's own tokens, as kinobox names it
        ("https://Sansa.next-domain.com/" + tokens, true), ("https://sansa.next-domain.com/?token=t", false),
        ("http://sansa.next-domain.com/" + tokens, false),
        ("https://127.0.0.1/" + tokens, false), ("https://localhost/" + tokens, false), ("https://192.168.1.2/" + tokens, false),
        ("https://nas.local/" + tokens, false), ("https://router.lan/" + tokens, false),
        ("https://a.com:8443/" + tokens, false), ("https://[::1]/" + tokens, false),
        ("junk", false), ("", false),
    ] {
        #expect(Alloha.isAllowedIframe(url) == ok, "\(url)")
    }
    #expect(!Alloha.isAllowedIframe(nil))
}

@Test func allohaIdCardChecksTheImdbId() {
    let tv = (serial: true, imdb: "tt0903747")
    func card(_ imdb: String?, seasons: Bool = true) -> String {
        let fields = (imdb.map { "\"id_imdb\":\"\($0)\"," } ?? "") + "\"id_kp\":404900" + (seasons ? ",\"seasons\":{\"1\":{}}" : "")
        return "{\"status\":\"success\",\"data\":{\(fields)}}"
    }
    #expect(Alloha.idCard(card(nil), serial: tv.serial, imdb: tv.imdb) == 404900)
    #expect(Alloha.idCard(card(nil), serial: false, imdb: tv.imdb) == 0)
    #expect(Alloha.idCard(#"{"data":[]}"#, serial: true, imdb: tv.imdb) == 0)
    #expect(Alloha.idCard("junk", serial: true, imdb: tv.imdb) == 0)
    #expect(Alloha.idCard(card("tt0903747"), serial: true, imdb: tv.imdb) == 404900)
    #expect(Alloha.idCard(card("tt1"), serial: true, imdb: tv.imdb) == 0) // another IMDb id: another title
    #expect(Alloha.idCard(card("tt1"), serial: true, imdb: "") == 404900)
}

@Test func allohaQualitiesComeAscending() throws {
    let json = Alloha.qualitiesJSON(AllohaSign.qualities, base: "http://127.0.0.1:1", src: "https://a.stravers.live/?token_movie=m&token=t")
    let at = try AllohaSign.qualities.map { try #require(json.range(of: "\"\($0)p\":")).lowerBound }
    #expect(at == at.sorted())
    let parsed = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
    #expect(parsed["720p"] == "http://127.0.0.1:1/play.m3u8?q=720&url=" + AllohaSign.encode("https://a.stravers.live/?token_movie=m&token=t"))
    #expect(Alloha.qualitiesJSON([], base: "", src: "") == "{}")
}

@Test func allohaSourceFor() {
    let sources = [
        AllohaSource(label: "(Russian) MVO (HDRezka) 18+", audioId: "1", isDefault: false, qualities: ["360": "a"]),
        AllohaSource(label: "(Russian) Dub (Red Head Sound) 18+", audioId: "2", isDefault: true, qualities: ["360": "b"]),
        AllohaSource(label: "(English) 9", audioId: "9", isDefault: false, qualities: ["360": "c"]),
    ]
    let info = AllohaEpisode(src: "https://x.live/embed", origin: "https://x.live", id: "1", pnr: "wss://x", pnk: "k",
                             guardToken: "g", sources: sources, subtitles: [], audio: nil, skips: AllohaSkips(intro: [], credits: []))
    func src(_ label: String) -> String { "https://x.live/embed?audio=" + AllohaSign.encode(label) }
    #expect(AllohaSign.sourceFor(info, src("(Russian) MVO (HDRezka) 18+")) === sources[0])
    #expect(AllohaSign.sourceFor(info, src("(English) 9")) === sources[2])
    #expect(AllohaSign.sourceFor(info, src("(English) 10")) === sources[2])
    #expect(AllohaSign.sourceFor(info, src("(Russian) MVO (HDRezka)")) === sources[1])
    #expect(AllohaSign.sourceFor(info, "https://x.live/embed") === sources[1])
    #expect(AllohaSign.sourceFor(info, "https://x.live/embed?audio=") === sources[1])
    #expect(AllohaSign.sourceFor(info, src("(French) 3")) === sources[1])
    #expect(AllohaSign.sourceFor(info, "not a url?audio=x") === sources[1])

    let out = AllohaSign.numberSame([
        AllohaSource(label: "TVShows", audioId: nil, isDefault: true, qualities: [:]),
        AllohaSource(label: "TVShows", audioId: nil, isDefault: false, qualities: [:]),
        AllohaSource(label: nil, audioId: nil, isDefault: false, qualities: [:]),
        AllohaSource(label: "TVShows", audioId: nil, isDefault: false, qualities: [:]),
    ])
    #expect(out.map(\.label) == ["TVShows", "TVShows 2", nil, "TVShows 3"])
}

@Test func allohaSkips() {
    #expect(AllohaSign.skipsOf("0-0,1345-1441") == AllohaSkips(intro: [], credits: [.init(start_ms: 1345000, end_ms: 1441000)]))
    #expect(AllohaSign.skipsOf("64-153,1338-1377") == AllohaSkips(
        intro: [.init(start_ms: 64000, end_ms: 153000)], credits: [.init(start_ms: 1338000, end_ms: 1377000)]))
    #expect(AllohaSign.skipsOf(nil) == AllohaSkips(intro: [], credits: []))
    #expect(AllohaSign.skipsOf("") == AllohaSkips(intro: [], credits: []))
    #expect(AllohaSign.skipsOf("junk") == AllohaSkips(intro: [], credits: []))
}

/// The built-in Lampa and the Alloha helper play a real film: TEST_RUNNER_ALLOHA_IFRAME=<iframe url> [TEST_RUNNER_ALLOHA_TOKEN=<hex>]
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["ALLOHA_IFRAME"] != nil), .timeLimit(.minutes(3)))
func allohaPlaysInLampa() async throws {
    let iframe = try #require(ProcessInfo.processInfo.environment["ALLOHA_IFRAME"])
    let address = try #require(LocalServer.shared.start())
    try #require(Lampa.isAvailable)
    let player = Player()
    player.engine.volume = 0
    let lampa = Lampa(address: address, player: player) {}
    let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
    let window = try #require(windows.first)
    lampa.web.frame = window.bounds
    window.addSubview(lampa.web)
    defer { lampa.web.removeFromSuperview() }
    func js(_ script: String) async -> String {
        await withCheckedContinuation { result in
            lampa.web.evaluateJavaScript("String(\(script))") { value, error in
                result.resume(returning: value as? String ?? "\(error!)")
            }
        }
    }
    func wait(_ what: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<600 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("\(what): \(await js("location.href")), \(player.failure ?? "no failure")")
    }
    try await wait("the page opens") { await js("location.hostname") == "127.0.0.1" }
    try await wait("our defaults are set") { await js("localStorage.getItem('online_mod_alloha_server')") == address.absoluteString }
    _ = await js("localStorage.setItem('language','en')")
    lampa.reload()
    try await wait("Lampa starts") { await js("!!window.appready && Lampa.Platform.get()") == "android" }
    try await wait("our plugins are there") { await js("!!window.ddd_player_ready") == "true" }
    // libcurl-impersonate must speak Chrome, not the app's URLSession
    _ = await js("""
        (function(){var n=new Lampa.Reguest();n.timeout(20000);n["native"]('https://httpbin.org/headers',function(j){window.imp=j},function(e){window.imp='error '+JSON.stringify(e)},false,{dataType:'text'});return 1})()
        """)
    try await wait("the native bridge impersonates Chrome") { await js("String(window.imp||'')").contains("Chrome/150") }
    // kinobox only answers a browser when it answers at all; a token from the plugin settings works too
    _ = await js("""
        (function(){var n=new Lampa.Reguest();n.timeout(8000);n["native"]('https://api.kinobox.tv/api/players?kinopoisk=258687',function(j){window.kino=j},function(e){window.kino='error '+JSON.stringify(e)},false,{headers:{Accept:'*/*',Origin:'https://on.kinohub.vip',Referer:'https://on.kinohub.vip/','Sec-Fetch-Site':'cross-site','Sec-Fetch-Mode':'cors','Sec-Fetch-Dest':'empty'},dataType:'text'});return 1})()
        """)
    try await wait("kinobox answers") { await js("!!window.kino") == "true" }
    let kino = await js("String(window.kino||'')")
    var token: String? = nil
    if let range = kino.range(of: #"[?&]token=([0-9a-f]+)"#, options: .regularExpression) {
        token = kino[range].replacingOccurrences(of: "token=", with: "")
    }
    token = token ?? ProcessInfo.processInfo.environment["ALLOHA_TOKEN"]
    if let token {
        _ = await js("localStorage.setItem('online_mod_alloha_token','\(token)')")
        _ = await js("""
            (function(){var n=new Lampa.Reguest();n.timeout(20000);n["native"]('\(address.absoluteString)/search?kinopoisk=258687&token=\(token)',function(j){window.alSearch2=j},function(e){window.alSearch2='error'});return 1})()
            """)
        try await wait("the helper finds the film with the plugin's token") { await js("JSON.stringify(window.alSearch2||'')").contains("iframeUrl") }
    } else {
        Issue.record("kinobox did not hand out a token; set ALLOHA_TOKEN for this test")
    }
    let encoded = AllohaSign.encode(iframe)
    _ = await js("""
        (function(){var n=new Lampa.Reguest();n.timeout(60000);n["native"]('\(address.absoluteString)/qualities?real=1&url=\(encoded)',function(j){window.alQual=j},function(e){window.alQual='error'});return 1})()
        """)
    try await wait("the helper lists the qualities") { await js("JSON.stringify(window.alQual||'')").contains("1080p") }
    let url2160 = try #require(await js("window.alQual['2160p']"))
    let url1440 = try #require(await js("window.alQual['1440p']"))
    let url1080 = try #require(await js("window.alQual['1080p']"))
    // 2160p does not decode in the simulator: the player has to fall back to a lower quality by itself
    _ = await js("""
        Lampa.Player.play({url:'\(url2160)',title:'Alloha test',timeline:{hash:'aloha-test',time:0,duration:0,percent:0},
          quality:{'2160p':'\(url2160)','1440p':'\(url1440)','1080p':'\(url1080)'}})
        """)
    let played = ProcessInfo.processInfo.environment["ALLOHA_LONG"] != nil ? 35.0 : 2.0
    try await wait("the video plays through the helper") {
        player.session?.title == "Alloha test" && player.engine.clock.currentTime > played && player.failure == nil
    }
    player.close()
}

