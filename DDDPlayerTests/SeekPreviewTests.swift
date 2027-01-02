import Foundation
import Testing
@testable import DDDPlayer

// SeekPreviewLogicTest.kt
@Test func framesSitOnAGridOfAtLeastFiveSeconds() {
    #expect(SeekPreviewLogic.interval(seekStepMs: 500) == 5)
    #expect(SeekPreviewLogic.interval(seekStepMs: 30_000) == 30)
    // 100 s at 10 s: the frames 0...9
    #expect(SeekPreviewLogic.lastFrame(duration: 100, interval: 10) == 9)
    #expect(SeekPreviewLogic.frame(at: 14.9, duration: 100, interval: 10) == 1)
    #expect(SeekPreviewLogic.frame(at: 15, duration: 100, interval: 10) == 2)
    #expect(SeekPreviewLogic.frame(at: 99, duration: 100, interval: 10) == 9)
    #expect(SeekPreviewLogic.frame(at: -3, duration: 100, interval: 10) == 0)
}

@Test func theWindowGoesFromTheMiddleOutwardsInsideTheVideo() {
    #expect(SeekPreviewLogic.window(around: 5, last: 9, sides: 2).first == 5)
    #expect(Set(SeekPreviewLogic.window(around: 5, last: 9, sides: 2).prefix(3)).contains(5))
    #expect(Set(SeekPreviewLogic.window(around: 5, last: 9, sides: 2)) == [3, 4, 5, 6, 7])
    #expect(Set(SeekPreviewLogic.window(around: 0, last: 9, sides: 2)) == [0, 1, 2])
    #expect(Set(SeekPreviewLogic.window(around: 9, last: 9, sides: 1)) == [8, 9])
    #expect(SeekPreviewLogic.window(around: 0, last: 0, sides: 5) == [0])
}

@Test func onlyAllohaStreamsAreProtectedFromPreviewRequests() {
    #expect(SeekPreviewLogic.isProtected(URL(string: "http://192.168.1.2:9118/play.m3u8?q=720&url=abc")!))
    #expect(SeekPreviewLogic.isProtected(URL(string: "http://127.0.0.1:8080/stream.m3u8")!))
    #expect(!SeekPreviewLogic.isProtected(URL(string: "https://example.com/live/master.m3u8")!))
    #expect(!SeekPreviewLogic.isProtected(URL(string: "https://example.com/film.mkv")!))
}

// The channels of an M3U list
@Test func channelsGoRoundTheList() {
    #expect(LiveChannels.wrapped(4, 1, count: 5) == 0)
    #expect(LiveChannels.wrapped(0, -1, count: 5) == 4)
    #expect(LiveChannels.wrapped(2, 1, count: 5) == 3)
}

@Test func theLastChannelOfEachListIsRememberedByItsLink() throws {
    let defaults = try #require(UserDefaults(suiteName: "channels-test-\(UUID().uuidString)"))
    let first = ["http://a/1", "http://a/2", "http://a/3"], second = ["http://b/1", "http://b/2"]
    #expect(LiveChannels.last(in: first, defaults: defaults) == nil)
    LiveChannels.remember("http://a/3", in: first, defaults: defaults)
    LiveChannels.remember("http://b/2", in: second, defaults: defaults)
    #expect(LiveChannels.last(in: first, defaults: defaults) == 2)
    #expect(LiveChannels.last(in: second, defaults: defaults) == 1)
    // Another list has a memory of its own
    #expect(LiveChannels.last(in: ["http://a/3", "http://a/1"], defaults: defaults) == nil)
}
