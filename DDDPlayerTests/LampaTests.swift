import Foundation
import Testing
import UIKit
@testable import DDDPlayer

@Test func lampaAddress() {
    #expect(Lampa.address(" lampa.mx ")?.absoluteString == "http://lampa.mx")
    #expect(Lampa.address("https://192.168.0.2:8080/lampa")?.absoluteString == "https://192.168.0.2:8080/lampa")
    for text in ["", "file:///etc/passwd", "http://"] { #expect(Lampa.address(text) == nil) }
}

@Test func playlistFromLampa() throws {
    let json = """
        {"url":"https://a.com/2.m3u8","title":"file.mkv","timeline":{"hash":7,"time":30,"percent":10},
        "headers":{"Referer":"https://a.com","X-DDD-Quality":"[]","Content-Length":"5"},
        "quality":{"720p":"https://a.com/720","1080p":{"url":"https://a.com/2.m3u8"},"bad":"file:///x"},
        "subtitles":[{"label":"Eng","url":"https://a.com/s.srt"},{"url":"file:///etc/passwd"}],
        "playlist":[{"url":"https://a.com/1.m3u8","title":"One","timeline":{"hash":"h1","time":99,"percent":99}},
        {"title":"no link"},{"url":"https://a.com/2.m3u8","title":"Two"}]}
        """
    let playlist = try #require(Playlist(json: json, link: ""))
    #expect(playlist.items.map(\.title) == ["One", "Two"] && playlist.start == 1)
    #expect(playlist.headers == ["Referer": "https://a.com"])
    let item = playlist.items[1]
    #expect(item.hash == "7" && item.position == 30)
    #expect(item.qualities.map(\.name) == ["1080p", "720p"])
    #expect(item.subtitles == [.init(name: "Eng", url: "https://a.com/s.srt")])
    #expect(playlist.items[0].position == 0, "a watched episode starts from the beginning")

    let film = try #require(Playlist(json: #"{"title":"a.mkv","card":{"title":"Film"}}"#, link: "http://a.com/a.mkv"))
    #expect(film.items.count == 1 && film.items[0].title == "Film")
    #expect(Playlist(json: "{}", link: "file:///etc/passwd") == nil)
}

@Test func lampaRequests() throws {
    let get = try #require(LampaRequest.request(["url": "https://a.com", "post_data": false, "timeout": 5000, "headers": ["A": "b"]]))
    #expect(get.httpMethod == "GET" && get.httpBody == nil && get.timeoutInterval == 5 && get.value(forHTTPHeaderField: "A") == "b")
    let post = try #require(LampaRequest.request(["url": "https://a.com", "post_data": ["a": 1]]))
    #expect(post.httpMethod == "POST" && post.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(LampaRequest.request(["url": "file:///etc/passwd"]) == nil)
}

/// The real Lampa (LAMPA: another address than lampa.mx) plays videos of a server: TEST_RUNNER_VIDEOS=<folder with 1.mkv and 2.mkv> xcodebuild test ...
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEOS"] != nil), .timeLimit(.minutes(2)))
func lampaPlaysAndGetsThePosition() async throws {
    let videos = try #require(ProcessInfo.processInfo.environment["VIDEOS"])
    try #require(Lampa.isAvailable)
    let player = Player()
    player.engine.volume = 0
    let address = try #require(Lampa.address(ProcessInfo.processInfo.environment["LAMPA"] ?? Lampa.defaultAddress))
    let lampa = Lampa(address: address, player: player) {}
    // WebKit slows down a page that is not on the screen
    let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
    let window = try #require(windows.first)
    lampa.web.frame = window.bounds
    window.addSubview(lampa.web)
    defer { lampa.web.removeFromSuperview() }
    func js(_ script: String) async -> String {
        await withCheckedContinuation { result in
            lampa.web.evaluateJavaScript("String(\(script))") { value, error in result.resume(returning: value as? String ?? "\(error!)") }
        }
    }
    func wait(_ what: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<150 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        let state = await js("[window.appready,localStorage.getItem('platform'),window.got,document.body.innerText.slice(0,200)].join()")
        Issue.record("\(what): \(state), \(player.failure ?? "no failure")")
    }
    try await wait("the page opens") { await js("location.hostname") == address.host() }
    _ = await js("localStorage.setItem('language','en')")
    lampa.reload()
    try await wait("Lampa starts") { await js("!!window.appready && Lampa.Platform.get()") == "android" }
    try await wait("our plugins are there") { await js("!!window.ddd_player_ready") == "true" }

    _ = await js("Lampa.Android.httpReq({url:'https://example.com/',dataType:'text'},{complite:function(a){window.got=a},error:function(e){window.got='error '+JSON.stringify(e)}})")
    try await wait("a request without CORS") { await js("window.got").contains("Example Domain") }

    let line = { (n: Int) in "{url:'\(videos)/\(n).mkv',title:'Episode \(n)',timeline:{hash:'ddd-test-\(n)',time:0,duration:0,percent:0}}" }
    _ = await js("Lampa.Timeline.update({hash:'ddd-test-1',time:20,duration:60,percent:33})")
    _ = await js("Lampa.Player.play({url:'\(videos)/1.mkv',title:'Episode 1',timeline:Lampa.Timeline.view('ddd-test-1'),playlist:[\(line(1)),\(line(2))]})")
    try await wait("the video plays from Lampa's position") { player.session?.title == "Episode 1" && player.engine.clock.currentTime > 21 }
    player.play(try #require(player.neighbour(1)))
    try await wait("the next episode") { player.session?.title == "Episode 2" && player.engine.clock.currentTime > 2 }
    player.close()
    #expect(player.history.allSatisfy { $0.title != "Episode 2" })
    try await wait("the positions are in Lampa") {
        let first = Double(await js("Lampa.Timeline.view('ddd-test-1').time")) ?? 0, second = Double(await js("Lampa.Timeline.view('ddd-test-2').time")) ?? 0
        return first > 20.5 && second > 1.5
    }
}

#if os(tvOS)
/// A real Apple TV may lose the storage of pages: VIDEOS has a blank page.html for it.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEOS"] != nil), .timeLimit(.minutes(1)))
func lampaSettingsHaveACopy() async throws {
    let address = try #require(Lampa.address(ProcessInfo.processInfo.environment["VIDEOS"]! + "/page.html"))
    let file = Lampa.backup(address)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(#"{"old":"it's \"kept\""}"#.utf8).write(to: file)
    let lampa = Lampa(address: address, player: Player()) {}
    func js(_ script: String) async -> String? {
        await withCheckedContinuation { result in lampa.web.evaluateJavaScript(script) { value, _ in result.resume(returning: value as? String) } }
    }
    for _ in 0..<50 where await js("localStorage.getItem('old')") == nil { try await Task.sleep(for: .milliseconds(100)) }
    #expect(await js("localStorage.getItem('old')") == #"it's "kept""#)
    _ = await js("localStorage.setItem('new','1')")
    for _ in 0..<80 where try !String(contentsOf: file, encoding: .utf8).contains("new") { try await Task.sleep(for: .milliseconds(100)) }
    let copy = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
    #expect(copy == ["old": #"it's "kept""#, "new": "1"])
    _ = await js("localStorage.clear()")
}
#endif
