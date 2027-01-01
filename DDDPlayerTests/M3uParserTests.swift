import Foundation
import Testing
@testable import DDDPlayer

@Test func channelListIsAPlaylistHlsIsNot() {
    #expect(M3uParser.isPlaylist("#EXTM3U\n#EXTINF:-1,Channel\nhttp://example.com/1.ts\n"))
    #expect(!M3uParser.isPlaylist("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n#EXTINF:10.0,\nsegment1.ts\n"))
    #expect(!M3uParser.isPlaylist("#EXTM3U\nhttp://example.com/1.ts\n"))
}

@Test func titleMayContainCommasAttributesAreParsed() throws {
    let content = """
        #EXTM3U
        #EXTINF:-1 tvg-logo="http://example.com/logo.png" group-title="News, World",Channel, One
        http://example.com/one.ts
        """
    let base = try #require(URL(string: "http://example.com/lists/tv.m3u"))
    let item = try #require(M3uParser.parse(content, baseURL: base).first)
    #expect(M3uParser.parse(content, baseURL: base).count == 1)
    #expect(item.title == "Channel, One")
    #expect(item.group == "News, World")
    #expect(item.poster?.absoluteString == "http://example.com/logo.png")
    #expect(item.url == "http://example.com/one.ts")
}

@Test func extgrpSetsTheDefaultGroupGroupTitleOverridesIt() throws {
    let content = """
        #EXTM3U
        #EXTGRP:Movies
        #EXTINF:-1,First
        http://example.com/1.ts
        #EXTINF:-1 group-title="Sport",Second
        http://example.com/2.ts
        #EXTINF:-1,Third
        http://example.com/3.ts
        """
    let base = try #require(URL(string: "http://example.com/lists/tv.m3u"))
    let items = M3uParser.parse(content, baseURL: base)
    #expect(items.map(\.group) == ["Movies", "Sport", "Movies"])
}

@Test func itemHeadersComeFromExtvlcoptAndExthttpAndApplyToOneItem() throws {
    let content = """
        #EXTM3U
        #EXTINF:-1,With headers
        #EXTVLCOPT:http-user-agent=TestAgent
        #EXTVLCOPT:http-referrer=http://example.com/
        #EXTHTTP:{"Cookie":"a=1"}
        http://example.com/1.ts
        #EXTINF:-1,Plain
        http://example.com/2.ts
        """
    let base = try #require(URL(string: "http://example.com/lists/tv.m3u"))
    let parent = ["X-Token": "abc"]
    let items = M3uParser.parse(content, baseURL: base, parentHeaders: parent)
    #expect(items.count == 2)
    #expect(items[0].headers == ["X-Token": "abc", "User-Agent": "TestAgent", "Referer": "http://example.com/", "Cookie": "a=1"])
    #expect(items[1].headers == parent)
}

@Test func relativeLinksAreResolvedAgainstThePlaylistUrl() throws {
    let content = "#EXTM3U\n#EXTINF:-1,Relative\nvideo/1.mp4\n#EXTINF:-1,\nhttp://other.com/2.mp4\n"
    let base = try #require(URL(string: "http://example.com/lists/tv.m3u"))
    let items = M3uParser.parse(content, baseURL: base)
    #expect(items[0].url == "http://example.com/lists/video/1.mp4")
    #expect(items[1].url == "http://other.com/2.mp4")
    #expect(items[1].title == nil)
}

@Test func playlistContentTypesAreNotTreatedAsMedia() {
    #expect(!M3uParser.isMediaContentType("audio/x-mpegurl"))
    #expect(!M3uParser.isMediaContentType("application/vnd.apple.mpegurl; charset=utf-8"))
    #expect(!M3uParser.isMediaContentType("Audio/MPEGURL"))
    #expect(!M3uParser.isMediaContentType("text/plain"))
    #expect(!M3uParser.isMediaContentType(nil))
    #expect(M3uParser.isMediaContentType("video/mp4"))
    #expect(M3uParser.isMediaContentType("audio/mpeg"))
}
