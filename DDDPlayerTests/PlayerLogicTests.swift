import AetherEngine
import Foundation
import Testing
@testable import DDDPlayer

// SeekStepLogicTest.kt
@Test func singlePressUsesTheConfiguredStep() {
    #expect(PlayerLogic.seekStep(duration: 7200, holdRepeat: 0, press: 5000) == 5)
    #expect(PlayerLogic.seekStep(duration: 7200, holdRepeat: 0, press: 500) == 0.5)
    #expect(PlayerLogic.seekStep(duration: 7200, holdRepeat: 0, press: 60000) == 60)
    // The length of the video does not matter for a press
    #expect(PlayerLogic.seekStep(duration: 10800, holdRepeat: 0, press: 5000) == 5)
}

@Test func holdingTheKeyAcceleratesByTheDuration() {
    // A 20 minute episode: 0.75 s, and the step of a press is not used
    #expect(PlayerLogic.seekStep(duration: 1200, holdRepeat: 1, press: 30000) == 0.75)
    #expect(PlayerLogic.seekStep(duration: 1200, holdRepeat: 5, press: 5000) == 1.5)
    #expect(PlayerLogic.seekStep(duration: 1200, holdRepeat: 15, press: 5000) == 3)
    #expect(PlayerLogic.seekStep(duration: 1200, holdRepeat: 30, press: 5000) == 6)
    #expect(PlayerLogic.seekStep(duration: 1200, holdRepeat: 50, press: 5000) == 12)
    // 10 s * 16 is cut to 60
    #expect(PlayerLogic.seekStep(duration: 2_000_000, holdRepeat: 60, press: 5000) == 60)
}

@Test func presssesInARowCountAsTheRepeatOfAHeldKey() {
    var hold = PlayerLogic.HoldCounter()
    let start = Date(timeIntervalSince1970: 1000)
    #expect(hold.press(at: start) == 0)
    #expect(hold.press(at: start.addingTimeInterval(0.1)) == 1)
    #expect(hold.press(at: start.addingTimeInterval(0.2)) == 2)
    #expect(hold.press(at: start.addingTimeInterval(1)) == 0)
}

// DelayLogicTest.kt
@Test func delayTextPicksMillisecondsSecondsMinutesOrHours() {
    func text(_ ms: Int) -> String { PlayerLogic.delayText(Double(ms) / 1000) }
    #expect(text(0) == "0 ms")
    #expect(text(150) == "+150 ms")
    #expect(text(-950) == "−950 ms")
    #expect(text(-1200) == "−1.20 s")
    #expect(text(12_350) == "+12.35 s")
    #expect(text(59_990) == "+59.99 s")
    #expect(text(125_500) == "+2 min 05.50 s")
    #expect(text(59_999) == "+1 min 00.00 s")
    #expect(text(-3_725_500) == "−1 h 02 min 05.50 s")
    #expect(text(3_600_000) == "+1 h 00 min 00.00 s")
}

// ChapterLogicTest.kt
@Test func chapterNavigation() {
    let chapters = [Player.Chapter(id: 0, title: "Intro", start: 0), .init(id: 1, title: "Part 1", start: 60), .init(id: 2, title: "Part 2", start: 120)]
    #expect(PlayerLogic.nextChapterStart(chapters, at: 30) == 60)
    #expect(PlayerLogic.nextChapterStart(chapters, at: 59.999) == 60)
    // The start of the current chapter is skipped
    #expect(PlayerLogic.nextChapterStart(chapters, at: 60) == 120)
    #expect(PlayerLogic.nextChapterStart(chapters, at: 120) == nil)
    #expect(PlayerLogic.nextChapterStart(chapters, at: 999) == nil)
    // Previous restarts the current chapter, but right after its start goes one back
    #expect(PlayerLogic.previousChapterStart(chapters, at: 90) == 60)
    #expect(PlayerLogic.previousChapterStart(chapters, at: 63.001) == 60)
    #expect(PlayerLogic.previousChapterStart(chapters, at: 60) == 0)
    #expect(PlayerLogic.previousChapterStart(chapters, at: 62) == 0)
    #expect(PlayerLogic.previousChapterStart(chapters, at: 121) == 60)
    #expect(PlayerLogic.previousChapterStart(chapters, at: 0) == nil)
    let short = [Player.Chapter(id: 0, title: "A", start: 0), .init(id: 1, title: "B", start: 60), .init(id: 2, title: "C", start: 62)]
    #expect(PlayerLogic.previousChapterStart(short, at: 63) == 60)
    #expect(PlayerLogic.previousChapterStart(short, at: 66) == 62)
    #expect(PlayerLogic.nextChapterStart([], at: 0) == nil)
    #expect(PlayerLogic.previousChapterStart([], at: 0) == nil)
}

// PlaybackSpeed of PlayerEnums.kt
@Test func speeds() {
    #expect(PlayerLogic.speeds.first == 0.5 && PlayerLogic.speeds.last == 3 && PlayerLogic.speeds.count == 11)
    #expect(PlayerLogic.speedText(1) == "1.00x")
    #expect(PlayerLogic.speedText(1.25) == "1.25x")
    #expect(PlayerLogic.isPreset(2.25) && !PlayerLogic.isPreset(1.1))
    #expect(abs(PlayerLogic.normalized(speed: 1.12) - 1.1) < 0.0001)
    #expect(PlayerLogic.normalized(speed: 9) == 4)
    #expect(PlayerLogic.normalized(speed: 0.01) == 0.25)
}

@Test func endTimeFollowsTheSpeed() {
    let now = Date(timeIntervalSince1970: 0)
    #expect(PlayerLogic.endTime(from: now, remaining: 600, rate: 1).timeIntervalSince(now) == 600)
    #expect(PlayerLogic.endTime(from: now, remaining: 600, rate: 2).timeIntervalSince(now) == 300)
}

@Test func buttonNamesOfASetting() {
    UserDefaults.standard.set(" speed,pip , rotate,", forKey: Settings.Key.hiddenButtons.rawValue)
    defer { UserDefaults.standard.removeObject(forKey: Settings.Key.hiddenButtons.rawValue) }
    #expect(PlayerLogic.buttons(.hiddenButtons) == ["speed", "pip", "rotate"])
}

@Test func forcedAspectRatiosAreDrawnByTheFrame() {
    var picture = PictureSettings()
    picture.resize = .crop
    #expect(picture.gravity == .resizeAspectFill)
    picture.aspect = .r16x9
    #expect(picture.gravity == .resize && picture.aspect.ratio == 16.0 / 9)
    #expect(PictureSettings.Aspect.allCases.compactMap(\.label) == ["4:3", "16:9", "1.85:1", "2.35:1", "2.39:1"])
}

@Test func qualitiesGoFromTheHighest() {
    func order(_ names: String...) -> [String] { PlayerLogic.sorted(names.map { Playlist.Quality(name: $0, url: $0) }).map(\.name) }
    #expect(order("1440p", "2160p", "480p", "1080p", "360p", "720p") == ["2160p", "1440p", "1080p", "720p", "480p", "360p"])
    #expect(order("720p", "Auto", "4K UHD", "1080p60", "Full HD") == ["Auto", "4K UHD", "1080p60", "Full HD", "720p"])
}

@Test func thePictureIsNamedByItsWidthToo() {
    #expect(PlayerLogic.pictureName(width: 3840, height: 1600) == "4K")
    #expect(PlayerLogic.pictureName(width: 1920, height: 800) == "1080p")
    #expect(PlayerLogic.pictureName(width: 640, height: 360) == "360p")
}

@Test func messagesOfTheEngineAreNotShown() {
    let missing = PlayerLogic.text(of: PlaybackErrorInfo(kind: .sourceRefused, message: "Origin answered HTTP 404", underlyingCode: 404))
    #expect(!missing.contains("Origin") && !missing.contains("404"))
    #expect(PlayerLogic.text(of: PlaybackErrorInfo(kind: .sourceRefused, message: "", underlyingCode: 503)).hasSuffix("(503)"))
    let expired = PlaybackErrorInfo(kind: .nativeItemFailed, message: "", underlyingDomain: NSURLErrorDomain, underlyingCode: NSURLErrorFileDoesNotExist)
    #expect(PlayerLogic.text(of: expired) == missing)
    let offline = PlaybackErrorInfo(kind: .sourceOpenFailed, message: "", underlyingDomain: NSURLErrorDomain, underlyingCode: -1009)
    #expect(PlayerLogic.text(of: offline) != PlayerLogic.text(of: PlaybackErrorInfo(kind: .sourceOpenFailed, message: "")))
}
