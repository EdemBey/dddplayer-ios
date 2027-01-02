import Foundation
import Testing
@testable import DDDPlayer

@Test func oldHistoryStillDecodes() throws {
    // Written by a version that had no list, folder or poster
    let old = #"[{"source":{"link":{"_0":"https://a.com/v.mkv"}},"title":"Old","file":0,"positions":{"0":12.5},"duration":100}]"#
    let entry = try #require(JSONDecoder().decode([HistoryEntry].self, from: Data(old.utf8)).first)
    #expect(entry.title == "Old" && entry.positions[0] == 12.5)
    #expect(entry.items == nil && entry.start == nil && entry.folder == nil && entry.poster == nil)
    #expect(entry.playlist(folder: nil) == nil)
}

@Test func historyKeepsTheListAroundTheVideoAndRebuildsIt() throws {
    let items = (0..<1000).map { number -> Playlist.Item in
        var item = Playlist.Item(url: "smb://nas/media/e\(number).mkv", title: "E\(number)", subtitles: number == 500 ? [.init(name: "ru", url: "smb://nas/media/e500.ru.srt")] : [])
        item.poster = number == 500 ? "https://img/p.jpg" : nil
        (item.headers, item.isLive) = number == 501 ? (["Referer": "https://x"], true) : (nil, false)
        return item
    }
    var entry = HistoryEntry(source: .link(items[500].url), title: "E500")
    entry.keep(items, at: 500)
    #expect(entry.items?.count == HistoryEntry.itemLimit)
    #expect(entry.poster == "https://img/p.jpg")
    let again = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(entry))
    let playlist = try #require(again.playlist(folder: nil))
    #expect(playlist.items[playlist.start].url == "smb://nas/media/e500.mkv")
    #expect(playlist.items.count == HistoryEntry.itemLimit && playlist.start > 0)
    let playing = playlist.items[playlist.start]
    #expect(playing.subtitles == [Playlist.Subtitles(name: "ru", url: "smb://nas/media/e500.ru.srt")])
    #expect(playlist.items[playlist.start + 1].headers == ["Referer": "https://x"] && playlist.items[playlist.start + 1].isLive)
    // The ends of a list keep a full window too
    entry.keep(items, at: 0)
    #expect(entry.items?.count == HistoryEntry.itemLimit && entry.start == 0)
    entry.keep(items, at: 999)
    #expect(entry.items?.count == HistoryEntry.itemLimit && entry.items?[entry.start ?? 0].title == "E999")
}

@Test func filesOfAFolderNeedTheFolder() throws {
    let folder = URL.temporaryDirectory.appending(path: "Season 1", directoryHint: .isDirectory)
    let items = ["a b.mkv", "c.mkv"].map { Playlist.Item(url: folder.appending(path: $0).absoluteString, title: $0) }
    var entry = HistoryEntry(source: .link(items[1].url), title: "c")
    entry.keep(items, at: 1)
    #expect(entry.items?.map(\.url) == ["a b.mkv", "c.mkv"])
    #expect(entry.playlist(folder: nil) == nil)
    let playlist = try #require(entry.playlist(folder: folder))
    #expect(playlist.items[0].url == folder.appending(path: "a b.mkv").absoluteString && playlist.start == 1)
}

@Test func subtitleNameIsTheTagOfTheFile() {
    #expect(SmbLogic.subtitleTag("movie.ru.srt", base: "movie") == "ru")
    #expect(SmbLogic.subtitleTag("movie.srt", base: "movie") == "movie.srt")
    #expect(SmbLogic.subtitleTag("movie.eng.forced.ass", base: "movie") == "eng.forced")
}

@Test func onlyLinksEndingAsListsAreProbed() throws {
    for link in ["https://a.com/list.m3u", "http://a.com/x/List.M3U8?token=1"] { #expect(M3uParser.mayBeList(try #require(URL(string: link)))) }
    for link in ["https://a.com/v.mkv", "https://a.com/stream", "smb://nas/a.m3u", "file:///a.m3u"] { #expect(!M3uParser.mayBeList(try #require(URL(string: link)))) }
    // An HLS playlist is a video
    #expect(!M3uParser.isList("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttp://a.com/low.m3u8\n"))
}

@Test func theLogKeepsNoMoreThanTheHost() {
    #expect(PlayLog.host("https://user:pw@cdn.example.com:8080/v/a.mkv?token=SECRET") == "https://cdn.example.com")
    #expect(PlayLog.host("smb://nas/share/a.mkv") == "smb://nas")
    #expect(PlayLog.host("magnet:?xt=urn:btih:abc&dn=x") == "magnet")
    #expect(PlayLog.host("file:///private/var/a.mkv") == "file")
    let text = PlayLog.redact("Could not open https://a.example/v?token=SECRET&k=1 retry http://u:p@b.example:81/x and magnet:?xt=urn:btih:abc&tr=http://t/announce")
    #expect(text == "Could not open https://a.example retry http://b.example and magnet")
    #expect(!text.contains("SECRET"))
    #expect(PlayLog.redact("https://host_name.example/a?token=S") == "https://host_name.example")
    #expect(PlayLog.redact("https://пример.рф/a?token=S") == "https://пример.рф")
    #expect(PlayLog.redact("\"http://user:p@ss@host/a?k=S\" failed") == "\"http://host\" failed")
}

@Test func aBigHistoryLosesTheListsOfItsOldestEntries() throws {
    let list = (1...50).map { number in
        Playlist.Item(url: "smb://nas/Сериал/Серия%20\(number).mkv", title: "Серия \(number)", subtitles: (1...4).map { .init(name: "ru", url: "smb://nas/" + String(repeating: "%D0%A1", count: 30) + "\($0).srt") })
    }
    let entries = list.indices.map { index in
        var entry = HistoryEntry(source: .link(list[index].url), title: list[index].title)
        entry.keep(list, at: index)
        return entry
    }
    let data = try #require(Library.encoded(entries))
    #expect(data.count < Library.sizeLimit + 50_000)
    let back = try JSONDecoder().decode([HistoryEntry].self, from: data)
    #expect(back.count == 50 && back[0].items?.count == 50 && back[49].items == nil)
    // Files of several folders cannot be found again by their names
    var mixed = HistoryEntry(source: .link("x"), title: "")
    mixed.keep([.init(url: "file:///a/S1/01.mkv", title: ""), .init(url: "file:///a/S2/01.mkv", title: "")], at: 0)
    #expect(mixed.items == nil)
}

@Test func torrentsAreToldFromVideos() {
    #expect(Source.link("magnet:?xt=urn:btih:abc").isTorrent)
    #expect(Source.link("https://a.com/x.torrent").isTorrent)
    #expect(Source.torrentFile("a.torrent").isTorrent)
    #expect(!Source.link("https://a.com/v.mkv").isTorrent)
}

@Test func posterOfACardOfLampa() {
    #expect(HomePosters.poster(in: ["poster": "https://img/a.jpg"]) == "https://img/a.jpg")
    #expect(HomePosters.poster(in: ["movie": ["poster_path": "/abc.jpg"]]) == "https://image.tmdb.org/t/p/w342/abc.jpg")
    #expect(HomePosters.poster(in: ["img": "file:///etc/passwd"]) == nil)
    #expect(HomePosters.poster(in: nil) == nil)
}
