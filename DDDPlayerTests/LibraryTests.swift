import Foundation
import Testing
@testable import DDDPlayer

@Test func onlyVideoAndMagnetLinksAreAccepted() {
    #expect(Source(link: " https://example.com/a.mkv\n") == .link("https://example.com/a.mkv"))
    #expect(Source(link: "MAGNET:?xt=urn:btih:abc") != nil)
    for link in ["file:///etc/passwd", "javascript:1", "a.mkv", ""] { #expect(Source(link: link) == nil) }
}

@Test func playRequestFromAnotherApp() throws {
    let url = try #require(URL(string: "ddd://play?url=https%3A%2F%2Fa.com%2Fv.mkv%3Fk%3D1%26b%3D2&title=%D0%A4%D0%B8%D0%BB%D1%8C%D0%BC"))
    let request = try #require(PlayRequest(url))
    #expect(request.link == "https://a.com/v.mkv?k=1&b=2")
    #expect(request.title == "Фильм")
    let magnet = try #require(URL(string: "magnet:?xt=urn:btih:abc&dn=x"))
    #expect(PlayRequest(magnet)?.link == magnet.absoluteString)
    #expect(PlayRequest(URL(string: "ddd://play")!) == nil)
}

@Test func historyKeepsPositionsOfEpisodesAndRestartsWatched() throws {
    var entry = HistoryEntry(source: .link("magnet:?x"), title: "Show")
    entry.watched(file: 1, title: "e1", position: 100, duration: 1000)
    entry.watched(file: 2, title: "e2", position: 960, duration: 1000)
    #expect(entry.positions == [1: 100, 2: 0])
    #expect(entry.file == 2 && entry.title == "e2")
    #expect(try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(entry)) == entry)
}

@Test func bookmarkLeadsBackToTheFile() throws {
    let file = URL.temporaryDirectory.appending(path: "video.mkv")
    try Data([1]).write(to: file)
    #expect(try Source(file: file).fileURL?.standardizedFileURL == file.standardizedFileURL)
}
