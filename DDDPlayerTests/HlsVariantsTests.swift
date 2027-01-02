import Foundation
import Testing
@testable import DDDPlayer

@Test func masterPlaylistGivesQualitiesOfItsVariants() throws {
    let master = try #require(URL(string: "https://cdn.example/v/master.m3u8"))
    let text = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
        360/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2800000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"
        https://cdn.example/1080/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1400000,RESOLUTION=1280x720
        720/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=1280x720
        720b/index.m3u8
        """
    #expect(HlsVariants.qualities(text, master: master).map(\.name) == ["Auto", "1080p", "720p", "360p"])
    #expect(HlsVariants.qualities(text, master: master).map(\.url) == [
        master.absoluteString, "https://cdn.example/1080/index.m3u8", "https://cdn.example/v/720/index.m3u8", "https://cdn.example/v/360/index.m3u8"])
    // The history knows the video by the master, whatever quality plays
    var item = Playlist.Item(url: "https://cdn.example/1080/index.m3u8", title: "")
    #expect(item.link == item.url)
    item.qualities = HlsVariants.qualities(text, master: master)
    #expect(item.link == master.absoluteString)
    // The sound in a file of its own would be lost with a variant opened alone
    let demuxed = text + "\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"ru\",URI=\"audio/ru.m3u8\""
    #expect(HlsVariants.qualities(demuxed, master: master).isEmpty)
    #expect(HlsVariants.qualities("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg.ts\n", master: master).isEmpty)
}

@Test func subtitleTextInWindows1251IsConvertedOthersStay() throws {
    let russian = "1\n00:00:01,000 --> 00:00:03,000\nПривет, как дела? Всё хорошо.\n"
    let old = try #require(russian.data(using: .windowsCP1251))
    #expect(String(data: SubtitleFile.utf8(old), encoding: .utf8) == russian)
    let utf8 = Data(russian.utf8)
    #expect(SubtitleFile.utf8(utf8) == utf8)
    // French in windows-1252 is no Cyrillic
    let french = try #require("00:01 --> 00:02\nJ'ai été là, où êtes-vous ?\n".data(using: .windowsCP1252))
    #expect(SubtitleFile.utf8(french) == french)
}
