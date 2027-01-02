import AetherEngine
import Foundation
import Testing
@testable import DDDPlayer

// MARK: - Skip segments (SkipSegmentsLogicTest.kt)

private typealias Segment = Player.Segment
private let opening = Segment(kind: .op, start: 0, end: 89), ending = Segment(kind: .ed, start: 1273, end: 1372.5)

@Test func segmentsFromAnswers() {
    #expect(SkipSegments.parse(#"[{"type":"ed","startTime":1273,"endTime":1372.5},{"type":"op","startTime":0,"endTime":89}]"#) == [opening, ending])
    #expect(SkipSegments.parse(#"{"data":[{"type":"op","startTime":0,"endTime":89},{"type":"ed","startTime":1273,"endTime":1372.5}]}"#) == [opening, ending])
    let aniskip = #"""
        {"found":true,"results":[{"interval":{"startTime":0,"endTime":89},"skipType":"mixed-op","episodeLength":1376},
        {"interval":{"startTime":1273,"endTime":1372.5},"skipType":"ed","episodeLength":1376},
        {"interval":{"startTime":100,"endTime":160},"skipType":"recap","episodeLength":1376}]}
        """#
    #expect(SkipSegments.parse(aniskip) == [opening, Segment(kind: .recap, start: 100, end: 160), ending])
    // Broken input is no segments
    #expect(SkipSegments.parse("not json").isEmpty)
    #expect(SkipSegments.parse(#"{"found":false,"results":[]}"#).isEmpty)
    #expect(SkipSegments.parseInline([["type": "op", "startTime": 90, "endTime": 10], ["type": "op", "startTime": "x"], ["type": "op"], "junk", ["type": "op", "startTime": true, "endTime": 5]]).isEmpty)
}

@Test func segmentsOfSeriesDatabases() {
    let intro = #"""
        {"tmdb_id":1,"type":"tv","intro":[{"start_ms":314517,"end_ms":331147}],
        "recap":[{"start_ms":null,"end_ms":60000},{"start_ms":0,"end_ms":0}],
        "credits":[{"start_ms":2848346,"end_ms":null},{"start_ms":0,"end_ms":64959},{"start_ms":100000,"end_ms":102000}],
        "preview":[{"start_ms":2900000,"end_ms":2950000}]}
        """#
    #expect(SkipSegments.parse(intro, duration: 2901) == [
        Segment(kind: .recap, start: 0, end: 60), Segment(kind: .op, start: 314.517, end: 331.147), Segment(kind: .ed, start: 2848.346, end: 2901),
    ])
    // Without the duration an end_ms of null has nothing to hold on to
    #expect(SkipSegments.parse(intro) == [Segment(kind: .recap, start: 0, end: 60), Segment(kind: .op, start: 314.517, end: 331.147)])
    #expect(SkipSegments.parse(#"{"tvdb_id":1,"type":"tv"}"#, duration: 1000).isEmpty)
    let single = #"{"imdb_id":"tt1","intro":{"start_ms":314500,"end_ms":331000},"recap":null,"outro":{"start_ms":2843000,"end_ms":2901000},"post_credits":{"start_ms":2950000,"end_ms":3000000}}"#
    #expect(SkipSegments.parse(single, duration: 2901) == [Segment(kind: .op, start: 314.5, end: 331), Segment(kind: .ed, start: 2843, end: 2901)])
    #expect(SkipSegments.parse(#"{"intro":null,"recap":null,"outro":null,"post_credits":null}"#).isEmpty)
    #expect(SkipSegments.parse(#"{"intro":{"start_ms":1000,"end_ms":4000},"outro":{"start_ms":0,"end_ms":90000}}"#).isEmpty)
}

@Test func aniskipOfTheLengthOfTheVideo() {
    let json = #"""
        {"results":[{"interval":{"startTime":0,"endTime":89},"skipType":"op","episodeLength":1376.2},
        {"interval":{"startTime":5,"endTime":80},"skipType":"op","episodeLength":1400},
        {"interval":{"startTime":1273,"endTime":1372},"skipType":"ed","episodeLength":0}]}
        """#
    #expect(SkipSegments.parseAniSkipMatching(json, duration: 1376) == [opening])
    #expect(SkipSegments.parseAniSkipMatching(json, duration: 0).isEmpty)
    // The neighbours of the same length only fill what the episode lacks
    let other = Segment(kind: .op, start: 10, end: 90), recap = Segment(kind: .recap, start: 100, end: 160)
    #expect(SkipSegments.mergeByType([[opening], [other, recap]]) == [opening, recap])
}

@Test func addressesInOrderUpToTheFirstOpening() async {
    var asked: [String] = []
    let result = await SkipSegments.fromURLs(["a", "b", "c"]) { url in asked.append(url); return url == "b" ? [opening] : [] }
    #expect(result == [opening] && asked == ["a", "b"])
    asked = []
    // The first gives only an ending: the second is asked and adds the opening, the ending of the first stays
    let edOnly = [Segment(kind: .ed, start: 900, end: 960)]
    let merged = await SkipSegments.fromURLs(["a", "b"]) { url in asked.append(url); return url == "a" ? edOnly : [opening, ending] }
    #expect(merged == [opening] + edOnly && asked == ["a", "b"])
    #expect(await SkipSegments.fromURLs([]) { _ in [opening] }.isEmpty)
}

@Test func activeSegmentAndButton() {
    let list = [opening, ending]
    #expect(SkipSegments.active(list, at: 0) == opening && SkipSegments.active(list, at: 87.999) == opening)
    #expect(SkipSegments.active(list, at: 88) == nil && SkipSegments.active(list, at: 500) == nil && SkipSegments.active(list, at: 1300) == ending)
    #expect(SkipSegments.button(list, at: 80, buttonSeconds: 0) == opening && SkipSegments.button(list, at: 88.5, buttonSeconds: 0) == nil)
    #expect(SkipSegments.button(list, at: 9.999, buttonSeconds: 10) == opening && SkipSegments.button(list, at: 10, buttonSeconds: 10) == nil)
    // From the start of the segment, not from zero
    #expect(SkipSegments.button(list, at: 1282.999, buttonSeconds: 10) == ending && SkipSegments.button(list, at: 1283, buttonSeconds: 10) == nil)
    #expect(SkipSegments.normalizeButtonSeconds(10) == 10 && SkipSegments.normalizeButtonSeconds(7) == 0 && SkipSegments.normalizeDelay(5) == 5 && SkipSegments.normalizeDelay(4) == 0)
}

@Test func autoSkip() {
    let list = [opening, ending]
    #expect(SkipSegments.autoSkip(list, at: 10, skipped: [], enabled: [.op]) == opening)
    // Once, and not in the last second
    #expect(SkipSegments.autoSkip(list, at: 10, skipped: [opening], enabled: [.op]) == nil)
    #expect(SkipSegments.autoSkip(list, at: 88.5, skipped: [], enabled: [.op]) == nil)
    #expect(SkipSegments.autoSkip(list, at: 1300, skipped: [], enabled: [.op]) == nil)
    // The delay counts from the start of the segment
    #expect(SkipSegments.autoSkip(list, at: 1274, skipped: [], enabled: [.ed], delay: 2) == nil)
    #expect(SkipSegments.autoSkip(list, at: 1275, skipped: [], enabled: [.ed], delay: 2) == ending)
    // An end in the last 5 s is the end of the video
    #expect(SkipSegments.target(end: 1372.5, duration: 1376) == 1376 && SkipSegments.target(end: 89, duration: 1376) == 89 && SkipSegments.target(end: 1372, duration: 0) == 1372)
}

@Test func addressesGetTheDuration() {
    let url = "https://x/api/player/skip-times?id=1&duration=0&n=2"
    #expect(SkipSegments.url(url, duration: 1512.085) == "https://x/api/player/skip-times?id=1&duration=1512.085&n=2")
    #expect(SkipSegments.url(url, duration: 1512) == "https://x/api/player/skip-times?id=1&duration=1512&n=2")
    #expect(SkipSegments.url("https://x?duration=0", duration: 0.05) == "https://x?duration=0.05")
    #expect(SkipSegments.url(url, duration: 0) == url)
    for same in ["https://x?maxduration=0", "https://x?duration=05", "https://x?maxEpisodeLength=0", "https://x?episodeLength=05&a=1"] { #expect(SkipSegments.url(same, duration: 90) == same) }
    #expect(SkipSegments.url("https://x?episodeLength=0&duration=0", duration: 1512.085) == "https://x?episodeLength=1512&duration=1512.085")
    #expect(SkipSegments.url("https://api.aniskip.com/v2/skip-times/20/2?types[]=op&episodeLength=0", duration: 1376.4) == "https://api.aniskip.com/v2/skip-times/20/2?types[]=op&episodeLength=1376")
}

@Test func combiningSources() {
    let yummy = Segment(kind: .ed, start: 904, end: 960), aniskip = Segment(kind: .ed, start: 820, end: 905)
    // An overlap of 1 s and of exactly 5 s: both stay
    #expect(SkipSegments.combine([yummy], [aniskip]) == [aniskip, yummy])
    let five = Segment(kind: .ed, start: 820, end: 909)
    #expect(SkipSegments.combine([yummy], [five]) == [five, yummy])
    // 60 s of overlap, and one inside the own one: the own one wins
    let own = Segment(kind: .op, start: 0, end: 90)
    #expect(SkipSegments.combine([own], [Segment(kind: .op, start: 30, end: 120)]) == [own])
    #expect(SkipSegments.combine([own], [Segment(kind: .op, start: 0, end: 4)]) == [own])
    #expect(SkipSegments.combine([], [aniskip]) == [aniskip] && SkipSegments.combine([yummy], []) == [yummy])
}

private func chapters(_ list: [(Double, String)]) -> [Player.Chapter] { list.enumerated().map { Player.Chapter(id: $0.offset, title: $0.element.1, start: $0.element.0) } }
private func merge(_ container: [Player.Chapter], _ segments: [Segment], duration: Double = 1400) -> [Player.Chapter] {
    SkipSegments.mergeChapters(container, segments, duration: duration, title: { ["op": "Opening", "ed": "Ending", "recap": "Recap", "preview": "Preview"][$0.rawValue]! }, episode: "Episode")
}

@Test func segmentsBecomeChapters() {
    #expect(merge([], []) == [])
    let container = chapters([(0, "A"), (600, "B")])
    #expect(merge(container, []) == container)
    #expect(merge([], [Segment(kind: .op, start: 60, end: 150), ending]) == chapters([(0, "Episode"), (60, "Opening"), (150, "Episode"), (1273, "Ending"), (1372.5, "Episode")]))
    #expect(merge([], [opening]) == chapters([(0, "Opening"), (89, "Episode")]))
    #expect(merge([], [Segment(kind: .recap, start: 0, end: 60), Segment(kind: .op, start: 300, end: 330)]) == chapters([(0, "Recap"), (60, "Episode"), (300, "Opening"), (330, "Episode")]))
    // Chapters of the file that are within 1.5 s are not doubled
    let near = chapters([(0, "Intro"), (88, "Part 1"), (600, "Part 2")])
    #expect(merge(near, [opening]) == near)
    #expect(merge(near, [ending]).map(\.start) == [0, 88, 600, 1273, 1372.5])
    // Two endings in a row, and an ending to the very end
    let song = Segment(kind: .ed, start: 820, end: 905)
    #expect(merge([], [song, Segment(kind: .ed, start: 904, end: 960)]) == chapters([(0, "Episode"), (820, "Ending"), (904, "Ending"), (960, "Episode")]))
    #expect(merge([], [song, Segment(kind: .ed, start: 904, end: 1399.5)]).map(\.start) == [0, 820, 904])
    #expect(merge([], [Segment(kind: .op, start: 60, end: 150), Segment(kind: .ed, start: 150.5, end: 240)]).first { $0.start == 150.5 }?.title == "Ending")
}

@Test func segmentsFromNamesOfChapters() {
    let list = chapters([(0, "Intro"), (80, "Opening"), (170, "Episode"), (1300, " Ending 2 "), (1390, "Intro to X"), (1395, "Preview")])
    #expect(SkipSegments.fromChapters(list, duration: 1400) == [
        Segment(kind: .op, start: 0, end: 80), Segment(kind: .op, start: 80, end: 170), Segment(kind: .ed, start: 1300, end: 1390), Segment(kind: .preview, start: 1395, end: 1400),
    ])
    // The last one to the end: unknown without the duration
    #expect(SkipSegments.fromChapters(chapters([(0, "Ending")]), duration: 0).isEmpty)
}

// MARK: - Lampa's side channel (IntentUtilsTest.kt)

@Test func sideChannelOfTheHeaders() throws {
    let headers = #"""
        {"Referer":"https://a.com",
        "X-DDD-Item-Keys":"{\"0\":\"rezka:1:1\",\"1\":\"rezka:1:2\"}",
        "X-DDD-Positions":"{\"1\":734000,\"0\":0,\"x\":5}",
        "x-ddd-audio":"{\"1\":{\"names\":[\"Дубляж\",\"Eng\"],\"pick\":1},\"0\":{\"names\":[\"\"]}}",
        "X-DDD-Ids":"{\"0\":{\"tmdb\":1396,\"type\":\"tv\",\"season\":2,\"episode\":3},\"1\":{\"tmdb\":603,\"type\":\"movie\"},\"2\":{\"tmdb\":5,\"type\":\"tv\"}}",
        "X-DDD-Audio-Overlay":"{\"1\":{\"music\":\"https://a.com/m.m4a\",\"segments\":\"https://a.com/s\"},\"0\":{\"music\":\"file:///x\",\"segments\":\"https://a.com/s\"}}",
        "X-DDD-Segments":"{\"0\":[{\"type\":\"op\",\"startTime\":0,\"endTime\":89}],\"1\":{\"segments\":[{\"type\":\"ed\",\"startTime\":1273,\"endTime\":1372}],\"url\":[\"https://a.com/skip\",\"file:///etc/passwd\"],\"aniskip\":\"https://api.aniskip.com/v2/x\"},\"2\":\"https://b.com/s\",\"3\":5}",
        "X-DDD-Quality-Sources":"{\"0\":\"https://a.com/api/based?x=1\",\"1\":[{\"name\":\"720p\",\"url\":\"https://a.com/720.mp4\"},{\"name\":\"720p\",\"url\":\"https://a.com/720.mp4\"},{\"name\":\"bad\",\"url\":\"file:///x\"}],\"2\":\"file:///x\"}",
        "X-DDD-Voiceover-Path":"/voiceovers"}
        """#
    let json = #"{"url":"https://a.com/play.m3u8?q=1080&u=x","headers":\#(headers),"playlist":[{"url":"https://a.com/0.m3u8"},{"url":"https://a.com/play.m3u8?q=1080&u=x","title":"Two"},{"url":"https://a.com/2.m3u8"}]}"#
    let playlist = try #require(Playlist(json: json, link: ""))
    #expect(playlist.headers == ["Referer": "https://a.com"])
    #expect(playlist.start == 1)
    let first = playlist.items[0], second = playlist.items[1]
    #expect(first.key == "rezka:1:1" && second.key == "rezka:1:2")
    #expect(first.knownPosition == 0 && second.knownPosition == 734)
    #expect(first.audioNames.isEmpty && first.audioPick == nil && second.audioNames == ["Дубляж", "Eng"] && second.audioPick == 1)
    #expect(first.tmdb == .init(id: 1396, season: 2, episode: 3) && second.tmdb == .init(id: 603) && playlist.items[2].tmdb == nil)
    #expect(first.overlay == nil && second.overlay == .init(music: "https://a.com/m.m4a", segments: "https://a.com/s"))
    #expect(first.segments == [opening] && first.segmentURLs.isEmpty)
    #expect(second.segments == [Segment(kind: .ed, start: 1273, end: 1372)] && second.segmentURLs == ["https://a.com/skip"] && second.aniskipURLs == ["https://api.aniskip.com/v2/x"])
    #expect(playlist.items[2].segmentURLs == ["https://b.com/s"])
    #expect(first.qualitySource == "https://a.com/api/based?x=1" && playlist.items[2].qualitySource == nil)
    #expect(second.qualities == [.init(name: "720p", url: "https://a.com/720.mp4")])
    // The address of the voiceovers is the episode's own with another path, the query stays
    #expect(second.voiceoverSource == "https://a.com/voiceovers?q=1080&u=x")
    #expect(Playlist.voiceoverSource("voiceovers", for: "https://a.com/x") == nil && Playlist.voiceoverSource("/v", for: "file:///x") == nil)
}

@Test func sideChannelOfASingleVideoAndBadData() throws {
    // A single video is the index 0; the page may send anything
    let json = #"{"title":"a","headers":{"X-DDD-Item-Keys":"{\"0\":\"k\"}","X-DDD-Segments":"not json","X-DDD-Ids":"[1]","X-DDD-Positions":"{\"0\":\"x\"}","X-DDD-Audio":"5"},"ddd_quality":"[{\"label\":\"hd\",\"link\":\"https://a.com/hd\"},\"https://a.com/b\"]","thumbnail":"https://a.com/p.jpg"}"#
    let playlist = try #require(Playlist(json: json, link: "https://a.com/v.mp4"))
    let item = playlist.items[0]
    #expect(item.key == "k" && item.segments.isEmpty && item.tmdb == nil && item.knownPosition == 0)
    #expect(item.qualities == [.init(name: "hd", url: "https://a.com/hd"), .init(name: "Quality 2", url: "https://a.com/b")])
    #expect(item.poster == "https://a.com/p.jpg")
}

@Test func qualitiesOfADescriptor() {
    let descriptor = "https://anime.example/api/player/based?source=44%3Atoken"
    func body(_ sources: String) -> String { #"{"ok":true,"data":{"sources":[\#(sources)]}}"# }
    let list = SiteAPI.qualities(descriptor: descriptor, body: body(#"""
        {"provider":"Dzen","quality":"1080p","src":"/api/player/proxy?src=https%3A%2F%2Fdzen%2Fv"},
        {"provider":"Dzen","quality":"720p","src":"/api/player/proxy?src=https%3A%2F%2Fdzen%2Fv%3Fsig%3D2"},
        {"provider":"Allvideo","quality":"1080p","src":"/api/player/proxy?src=https%3A%2F%2Fallvideo%2F1080"},
        {"provider":"Allvideo","quality":"720p","src":"/api/player/proxy?src=https%3A%2F%2Fallvideo%2F720"},
        {"provider":"Allvideo","quality":"360p","src":"/api/player/proxy?src=https%3A%2F%2Fallvideo%2F360"}
        """#))
    // Two signed links of Dzen stay; Allvideo gives only the quality that is free
    #expect(list.map(\.name) == ["1080p", "720p", "360p"] && list[0].url.contains("dzen") && list[1].url.contains("dzen"))
    #expect(list[2].url == "https://anime.example/api/player/proxy?src=https%3A%2F%2Fallvideo%2F360")
    #expect(SiteAPI.qualities(descriptor: descriptor, body: body(#"{"provider":"Mail","quality":"1080p","src":"/api/player/proxy?src=x"}"#)).map(\.url) == ["https://anime.example/api/player/proxy?src=x"])
    #expect(SiteAPI.qualities(descriptor: descriptor, body: body(#"{"provider":"Mail","quality":"1080p","src":"//cdn.x/v.mp4"}"#)).map(\.url) == ["https://cdn.x/v.mp4"])
    for bad in ["not json", "", body("")] { #expect(SiteAPI.qualities(descriptor: descriptor, body: bad).isEmpty) }
    // The faster provider wins at the same quality
    let faster = SiteAPI.qualities(descriptor: descriptor, body: body(#"{"provider":"Mail","quality":"1080p","src":"/m"},{"provider":"Dzen","quality":"1080p","src":"/d"}"#))
    #expect(faster.map(\.url) == ["https://anime.example/d"])
}

@Test func voiceoversOfAnEpisode() {
    let json = #"""
        {"voiceovers":[{"id":"(English)","name":"(English) 9","selected":true,"url":"https://h.example/stream?a=en",
        "qualities":[{"name":"1080p","url":"https://h.example/play?q=1080&a=en"},{"name":"720p","url":"https://h.example/play?q=720&a=en"},{"name":"480p"}]},
        {"name":"LostFilm","url":"https://h.example/stream?a=lf"},{"name":"","url":"https://h.example/unnamed"},{"name":"No url"},{"name":"File","url":"file:///x"}]}
        """#
    let list = SiteAPI.voiceovers(json)
    #expect(list.map(\.name) == ["(English) 9", "LostFilm"] && list[0].id == "(English)" && list[0].selected)
    #expect(list[0].qualities.map(\.name) == ["1080p", "720p"])
    #expect(list[1].id == "LostFilm" && !list[1].selected && list[1].qualities.isEmpty)
    for bad in ["not json", "", #"{"voiceovers":[]}"#, #"{"ok":true}"#] { #expect(SiteAPI.voiceovers(bad).isEmpty) }
}

// MARK: - Tracks (TrackLogicTest.kt)

private func audioTrack(_ id: Int, _ name: String, _ language: String?, _ codec: String, _ channels: Int) -> TrackInfo {
    TrackInfo(id: id, name: name, codec: codec, language: language, channels: channels, isDefault: false)
}

private func subtitle(_ id: Int, _ language: String?, name: String? = nil, forced: Bool = false, isDefault: Bool = false) -> TrackInfo {
    TrackInfo(id: id, name: name ?? "Track \(id)", codec: "subrip", language: language, isDefault: isDefault, isForced: forced)
}

@Test func audioSignatures() {
    #expect(TrackLogic.audioSignature(audioTrack(1, "DUB Mosfilm", "ru", "ac3", 6)) == "DUB Mosfilm|ru|ac3|6")
    #expect(TrackLogic.audioSignature(audioTrack(1, "Two\nlines", nil, "aac", 2)) == "Two lines|und|aac|2")
    // The same track in another video, and another track
    #expect(TrackLogic.audioSignature(audioTrack(1, "Original", "en", "eac3", 6)) == TrackLogic.audioSignature(audioTrack(7, "Original", "en", "eac3", 6)))
    #expect(TrackLogic.audioSignature(audioTrack(1, "Original", "en", "eac3", 6)) != TrackLogic.audioSignature(audioTrack(1, "Original", "en", "eac3", 2)))
    let tracks = [audioTrack(1, "A", "en", "aac", 2), audioTrack(2, "B", "ru", "aac", 2)]
    #expect(TrackLogic.rememberedAudio(tracks, signatures: ["X|de|aac|2", "B|ru|aac|2", "A|en|aac|2"])?.id == 2)
    #expect(TrackLogic.rememberedAudio(tracks, signatures: ["X|de|aac|2"]) == nil)
}

@Test func languages() {
    #expect(TrackLogic.sameLanguage("ru", "rus") && TrackLogic.sameLanguage("en-GB", "en") && TrackLogic.sameLanguage("ger", "de") && TrackLogic.sameLanguage("fre", "fra"))
    #expect(!TrackLogic.sameLanguage("und", "und") && !TrackLogic.sameLanguage("ext", "ext") && !TrackLogic.sameLanguage(nil, "en") && !TrackLogic.sameLanguage("ru", "en"))
    #expect(TrackLogic.preferredLanguages("").isEmpty && TrackLogic.preferredLanguages("ru") == ["ru"] && !TrackLogic.preferredLanguages("device").isEmpty)
}

@Test func automaticSubtitles() {
    let subs = [subtitle(1, "en"), subtitle(2, "ru", forced: true), subtitle(3, "ru"), subtitle(4, "en", forced: true)]
    func auto(_ mode: Int, _ languages: [String] = [], audio: String? = nil, _ list: [TrackInfo]? = nil) -> TrackLogic.Subtitles? {
        TrackLogic.autoSubtitles(list ?? subs, mode: mode, preferred: languages, audioLanguage: audio)
    }
    #expect(auto(0, ["ru"]) == nil && auto(1) == .off)
    // Full: the language, skipping the forced ones; without it the default flag, then the first
    #expect(auto(3, ["rus"]) == .track(subs[2]) && auto(3, ["de", "en-US"]) == .track(subs[0]) && auto(3, ["de"]) == .track(subs[0]))
    let flagged = [subtitle(1, "en"), subtitle(2, "fr", isDefault: true)]
    #expect(auto(3, [], flagged) == .track(flagged[1]))
    let onlyForced = [subtitle(1, "en", forced: true)]
    #expect(auto(3, ["ru"], onlyForced) == .track(onlyForced[0]))
    // Forced: the language of the sound first; none of them is off
    #expect(auto(2, ["ru"], audio: "en") == .track(subs[3]) && auto(2, ["ru"], audio: "ja") == .track(subs[1]) && auto(2) == .track(subs[1]))
    #expect(auto(2, ["ru"], audio: "ru", [subtitle(1, "en"), subtitle(2, "ru")]) == .off)
}

@Test func subtitlesOfThePlaylistGoOn() {
    // Forced ones are found in the next episode by the language, whatever the names
    let chosen = TrackLogic.subtitleSignature(.track(subtitle(1, "ru", name: "Надписи", forced: true)), in: [subtitle(1, "ru", name: "Надписи", forced: true)])
    let next = [subtitle(1, "ru", name: "Полные"), subtitle(2, "ru", name: "Forced", forced: true)]
    #expect(TrackLogic.findSubtitles(next, signature: chosen) == .track(next[1]))
    // The number among the tracks of the language, else the name, else the first of the language
    func russian(_ names: [String]) -> [TrackInfo] { names.enumerated().map { subtitle($0.offset + 1, "ru", name: $0.element) } }
    let fourth = TrackLogic.subtitleSignature(.track(russian(["a", "b", "c", "Русский (SDH)"])[3]), in: russian(["a", "b", "c", "Русский (SDH)"]))
    #expect(TrackLogic.findSubtitles(russian(["Russian", "Russian 2", "Russian 3", "Russian 4"]), signature: fourth) == .track(russian(["Russian", "Russian 2", "Russian 3", "Russian 4"])[3]))
    #expect(TrackLogic.findSubtitles(russian(["Russian", "Russian 2", "Russian 3"]), signature: fourth) == .track(russian(["Russian"])[0]))
    #expect(TrackLogic.findSubtitles(russian(["Русский (SDH)", "full"]), signature: fourth) == .track(russian(["Русский (SDH)"])[0]))
    // Off is remembered; a language that is not there: nothing, the automatic choice decides
    #expect(TrackLogic.findSubtitles(next, signature: TrackLogic.subtitleSignature(.off, in: next)) == .off)
    #expect(TrackLogic.findSubtitles(next, signature: TrackLogic.subtitleSignature(.track(subtitle(1, "de", name: "X")), in: [subtitle(1, "de", name: "X")])) == nil)
    // Without a language, the tracks only match each other
    let tagless = [subtitle(1, "ext", name: "ep2.ru.srt"), subtitle(2, "ext", name: "ep2.en.srt")]
    #expect(TrackLogic.findSubtitles(tagless, signature: TrackLogic.subtitleSignature(.track(subtitle(2, "ext", name: "ep1.srt")), in: [subtitle(1, "ext"), subtitle(2, "ext", name: "ep1.srt")])) == .track(tagless[1]))
    #expect(TrackLogic.findSubtitles([subtitle(1, "ru", name: "Russian")], signature: TrackLogic.subtitleSignature(.track(subtitle(1, nil, name: "Track 1")), in: [subtitle(1, nil, name: "Track 1")])) == nil)
}

// MARK: - Subtitle search (SubtitleSearchTest.kt)

private typealias Query = SubtitleSearch.Query

@Test func namesOfVideos() {
    #expect(SubtitleSearch.parseName("The.Matrix.1999.1080p.BluRay.mkv") == Query("The Matrix", year: 1999))
    #expect(SubtitleSearch.parseName("Breaking.Bad.S02E03.720p.mkv") == Query("Breaking Bad", season: 2, episode: 3))
    #expect(SubtitleSearch.parseName("Dark 1x05") == Query("Dark", season: 1, episode: 5))
    #expect(SubtitleSearch.parseName("1917 (2019)") == Query("1917", year: 2019))
    #expect(SubtitleSearch.parseName("Матрица (1999)") == Query("Матрица", year: 1999))
    for nothing in ["index.m3u8", "S2 / Серия 3", "720.mp4"] { #expect(SubtitleSearch.parseName(nothing) == nil) }
    // The name that tells the episode wins
    #expect(SubtitleSearch.query("Secrets", "Dark.S01E02.mkv") == Query("Dark", season: 1, episode: 2))
    #expect(SubtitleSearch.query("S1 / Серия 2", "Dark.S01E02.mkv") == Query("Dark", season: 1, episode: 2))
    #expect(SubtitleSearch.query("S2 / Серия 3 - Имя", "a1b2c3d4.mp4") == nil)
}

@Test func titlesTheUserTypes() {
    let playing = Query("x", season: 2, episode: 3, tmdb: 1396)
    #expect(SubtitleSearch.typedQuery("Dark", playing: playing, videoTitle: nil) == Query("Dark", season: 2, episode: 3, typed: true))
    #expect(SubtitleSearch.typedQuery("Dark S1E5", playing: playing, videoTitle: nil) == Query("Dark", season: 1, episode: 5, typed: true))
    #expect(SubtitleSearch.typedQuery("Dark", playing: nil, videoTitle: "S2 / Серия 3 - Имя") == Query("Dark", season: 2, episode: 3, typed: true))
    #expect(SubtitleSearch.typedQuery("Dune (2021)", playing: nil, videoTitle: "Дюна") == Query("Dune", year: 2021, typed: true))
    #expect(SubtitleSearch.typedQuery("Blade Runner 2049", playing: nil, videoTitle: nil) == Query("Blade Runner 2049", typed: true))
    #expect(SubtitleSearch.typedQuery("OVA", playing: Query("x", season: 0, episode: 1), videoTitle: nil) == Query("OVA", typed: true))
    #expect(SubtitleSearch.typedQuery("Dark", playing: nil, videoTitle: "3 серия") == nil && SubtitleSearch.typedQuery("S01E05", playing: nil, videoTitle: nil) == nil)
    let show = Query("x", season: 2, episode: 3, tmdb: 1396)
    #expect(SubtitleSearch.byName(show, Query("Dark", season: 1, episode: 1)) == Query("Dark", season: 2, episode: 3))
    #expect(SubtitleSearch.byName(show, Query("Secrets")) == nil && SubtitleSearch.byName(show, nil) == nil)
}

@Test func matchesOfTheCatalog() throws {
    let json = try #require(JSON.parse(#"{"metas":[{"imdb_id":"tt1","name":"Dark Desire","releaseInfo":"2020"},{"imdb_id":"tt2","name":"Dark","releaseInfo":"2017"}]}"#) as? [String: Any])
    #expect(SubtitleSearch.pickTitle(json, Query("Dark", year: 2020, season: 1, episode: 1))?.imdb == "tt2")
    #expect(SubtitleSearch.pickTitle(json, Query("Тьма", year: 2020))?.imdb == "tt1")
    #expect(SubtitleSearch.pickTitle(json, Query("Волк", year: 2017)) == nil && SubtitleSearch.pickTitle(json, Query("Тьма")) == nil)
    #expect(SubtitleSearch.pickTitle(json, Query("Тьма", typed: true))?.imdb == "tt1")
}

@Test func openSubtitlesRequestsAndAnswers() throws {
    func query(_ query: Query, _ imdb: String?, _ languages: [String]) -> String? { SubtitleSearch.openSubtitlesURL(query, imdb: imdb, languages: languages).query }
    #expect(query(Query("", season: 2, episode: 3, tmdb: 1396), nil, ["ru", "en"]) == "episode_number=3&languages=en%2Cru&parent_tmdb_id=1396&season_number=2")
    #expect(query(Query("The Matrix", year: 1999), "tt0133093", ["en"]) == "imdb_id=133093&languages=en")
    #expect(query(Query("The Matrix", year: 1999), nil, ["en"]) == "languages=en&query=the+matrix&year=1999")
    let answer = try #require(JSON.parse(#"{"data":[{"attributes":{"language":"en","release":"a","files":[{"file_id":7}]}},{"attributes":{"language":"zh-CN","release":null,"files":[{"file_id":8}]}},{"attributes":{"language":"ru","files":[]}}]}"#) as? [String: Any])
    #expect(SubtitleSearch.parseOpenSubtitles(answer, languages: ["zh-cn", "en"]).map(\.id) == [8, 7])
    func row(_ id: Int, _ name: String) -> String { #"{"attributes":{"language":"en","release":"\#(name)","files":[{"file_id":\#(id)}]}}"# }
    let rows = try #require(JSON.parse(#"{"data":[\#(row(3, "This Is Spinal Tap")),\#(row(5, "Toy Story 1995")),\#(row(6, "Toy.Story.3")),\#(row(7, "Ocean's Eleven"))]}"#) as? [String: Any])
    func find(_ title: String) -> [Int] { SubtitleSearch.parseOpenSubtitles(rows, languages: ["en"], title: title).map(\.id) }
    #expect(find("Toy Story 3") == [6] && find("Oceans Eleven") == [7] && find("Volk").isEmpty)
    let free = try #require(JSON.parse(#"{"subtitles":{"items":[{"id":1,"language":"en","format":"srt","release_name":"a"},{"id":2,"language":"ru","format":"sub","release_name":"b"},{"id":3,"language":"ru","format":"srt","release_name":null}]}}"#) as? [String: Any])
    #expect(SubtitleSearch.parseHits(free, languages: ["ru", "en"]).map(\.id) == [3, 1])
    #expect(SubtitleLanguages.sorted(chosen: ["uk"], ui: Locale(identifier: "en")).prefix(3).map(\.code) == ["uk", "ru", "en"])
    #expect(SubtitleLanguages.fromDevice("zh") == ["zh-cn", "zh-tw"] && SubtitleLanguages.fromSubtitleDB("pb") == "pt-br")
    #expect(SubtitleLanguages.find("ea")?.displayName(Locale(identifier: "en")) == "Spanish Latin American")
    #expect(SubtitleLanguages.find("ru")?.displayName(Locale(identifier: "ru")) == "Русский")
}

// MARK: - TorBox (TorBoxLogicTest.kt)

@Test func torBoxLinksAndHashes() {
    let file = TorBox.File(id: 5, name: "Show/Season 1/Episode 1.mkv", shortName: "Episode 1.mkv", size: 1)
    #expect(TorBox.link(torrent: 42, file: file) == "torbox://42/5/Episode%201.mkv")
    #expect(TorBox.reference("torbox://42/5/Episode%201.mkv")?.torrent == 42 && TorBox.reference("torbox://42/5/Episode%201.mkv")?.file == 5)
    #expect(TorBox.reference("https://42/5/a") == nil && TorBox.reference("torbox://x/5/a") == nil && TorBox.reference("torbox://42/y/a") == nil)
    let hex = String(repeating: "ab", count: 20)
    #expect(TorBox.infoHash(magnet: "magnet:?xt=urn:btih:\(hex.uppercased())&dn=x") == hex)
    #expect(TorBox.infoHash(magnet: "magnet:?dn=x&xt=urn:btih:\(hex)") == hex)
    // Base32 of 20 zero bytes
    #expect(TorBox.infoHash(magnet: "magnet:?xt=urn:btih:" + String(repeating: "A", count: 32)) == String(repeating: "0", count: 40))
    #expect(TorBox.infoHash(magnet: "magnet:?xt=urn:btih:zz") == nil && TorBox.infoHash(magnet: "magnet:") == nil)
    #expect(TorBox.masked("abcdefghijklmnop") == "abcd…mnop" && TorBox.masked("abc") == "••••" && TorBox.masked(" ") == "")
    // SHA-1 of the bencoded "info" of a tiny .torrent
    let torrent = Data("d4:infod4:name1:a6:lengthi1eee".utf8)
    #expect(TorBox.infoHash(torrentFile: torrent) == "85a3a9249062df75b75ada08228c85924add19df")
    #expect(TorBox.infoHash(torrentFile: Data("junk".utf8)) == nil)
}

@Test func torBoxAnswers() throws {
    let list = #"""
        {"success":true,"data":[{"id":1,"hash":"ABC","name":"Old","download_present":true,"updated_at":"2024-01-01","files":[
        {"id":0,"name":"Show/S01/E02.mkv","short_name":"E02.mkv","size":5},{"id":1,"name":"Show/S01/E10.mkv","short_name":"E10.mkv","size":5},
        {"id":2,"name":"Show/S01/E02.ru.srt","short_name":"E02.ru.srt","size":1},{"id":3,"name":"Show/readme.txt","short_name":"readme.txt","size":1},{"name":"no id"}]},
        {"id":2,"hash":"d","name":"","progress":0.5,"updated_at":"2025-01-01"},{"name":"no id"}]}
        """#
    let root = try TorBox.parse(Data(list.utf8))
    let torrents = (root["data"] as? [[String: Any]] ?? []).compactMap(TorBox.torrent).sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }
    #expect(torrents.map(\.id) == [2, 1] && torrents[0].name == "#2" && torrents[0].percent == 50 && !torrents[0].isReady)
    let old = torrents[1]
    #expect(old.hash == "abc" && old.isReady && old.files.count == 4)
    // The videos in the order of the names with numbers by value; the subtitles of the video in its folder
    #expect(old.videos.map(\.displayName) == ["E02.mkv", "E10.mkv"])
    #expect(old.subtitles(of: old.files[0]).map(\.displayName) == ["E02.ru.srt"] && old.subtitles(of: old.files[1]).isEmpty)
    #expect(throws: TorBox.APIError.self) { try TorBox.parse(Data(#"{"success":false,"detail":"Bad key","error":"AUTH"}"#.utf8)) }
    #expect(throws: TorBox.APIError.self) { try TorBox.parse(Data("<html>".utf8)) }
    #expect(TorBox.APIError(detail: "x", code: "DUPLICATE_ITEM").isDuplicate && TorBox.APIError(detail: "Torrent already exists").isDuplicate && !TorBox.APIError(detail: "no").isDuplicate)
    // A node that failed is replaced by a live one
    #expect(TorBox.replacement(for: "nexus-316.ceur.tb-cdn.st", failed: ["nexus-316.ceur.tb-cdn.st"]) == "nexus-319.ceur.tb-cdn.st")
    #expect(TorBox.replacement(for: "nexus-316.ceur.tb-cdn.st", failed: []) == nil && TorBox.replacement(for: "example.com", failed: ["example.com"]) == nil)
}

// MARK: - ddd://play (the Intent API)

@Test func playRequestKeys() throws {
    func playlist(_ text: String) -> Playlist? {
        let url = URL(string: text)!
        return PlayRequest(url).flatMap { PlayRequest.playlist(url, link: $0.link, title: $0.title) }
    }
    #expect(playlist("ddd://play?url=https://a.com/v.mp4&title=T") == nil)
    #expect(playlist("ddd://play?url=magnet:?xt=urn:btih:1&position=5000") == nil)
    let quality = #"[{"name":"1080p","url":"https://a.com/1080.mp4"}]"#.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    let headers = #"{"Referer":"https://a.com","X-DDD-Item-Keys":"{\"0\":\"k\"}"}"#.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    let request = try #require(playlist("ddd://play?url=https://a.com/v.mp4&title=T&position=90000&poster=https://a.com/p.jpg&quality=\(quality)&headers=\(headers)&subs=https://a.com/s.srt&subs.name=Eng&subs=file:///etc/passwd"))
    let item = request.items[0]
    #expect(item.title == "T" && item.position == 90 && item.poster == "https://a.com/p.jpg" && item.key == "k")
    #expect(item.qualities == [.init(name: "1080p", url: "https://a.com/1080.mp4")] && item.subtitles == [.init(name: "Eng", url: "https://a.com/s.srt")])
    #expect(request.headers == ["Referer": "https://a.com"])
}

// MARK: - Sound and the rule of resuming

@MainActor @Test func soundOfTheSettings() {
    let store = UserDefaults.standard
    let keys: [Settings.Key] = [.voiceBoost, .outputChannels, .loudnessBoost, .nightMode, .lfeMix]
    let before = keys.map { store.object(forKey: $0.rawValue) }
    defer { for (key, value) in zip(keys, before) { store.set(value, forKey: key.rawValue) } }
    store.set(0, forKey: Settings.Key.voiceBoost.rawValue); store.set(0, forKey: Settings.Key.outputChannels.rawValue); store.set(0, forKey: Settings.Key.loudnessBoost.rawValue)
    store.set(false, forKey: Settings.Key.nightMode.rawValue); store.set(0, forKey: Settings.Key.lfeMix.rawValue)
    // Nothing set: nothing shaped, so bitstreams and Atmos are left alone
    #expect(Player.shaping() == AudioShaping())
    store.set(6, forKey: Settings.Key.voiceBoost.rawValue); store.set(4, forKey: Settings.Key.outputChannels.rawValue); store.set(600, forKey: Settings.Key.loudnessBoost.rawValue)
    let shaped = Player.shaping()
    #expect(shaped.dialogueGainDB == 6 && shaped.maxChannels == 2 && shaped.loudnessTargetLUFS == -20)
    store.set(2, forKey: Settings.Key.outputChannels.rawValue)
    #expect(Player.shaping().maxChannels == 6)
    store.set(true, forKey: Settings.Key.nightMode.rawValue); store.set(2, forKey: Settings.Key.lfeMix.rawValue)
    #expect(Player.shaping().compressor == .night && Player.shaping().lfeMixDB == -3)
}

@Test func resumeRule() {
    #expect(!ResumeRule.isMeaningful(4.9, duration: 100) && ResumeRule.isMeaningful(5, duration: 100))
    #expect(ResumeRule.isMeaningful(95, duration: 100) && !ResumeRule.isMeaningful(96, duration: 100) && ResumeRule.isMeaningful(600, duration: 0))
}

// MARK: - Torrents, voiceovers, the music over the ending

@Test func magnetLinksAndTitlesOfTorrents() {
    #expect(TorrentNames.magnetFileIndex("magnet:?xt=urn:btih:abc&so=3&dn=x") == 3 && TorrentNames.magnetFileIndex("magnet:?xt=urn:btih:abc&SO=0") == 0)
    for none in ["magnet:?xt=urn:btih:abc", "magnet:?so=1,2", "magnet:?so=1-3", "magnet:?so=-1", "magnet:"] { #expect(TorrentNames.magnetFileIndex(none) == nil) }
    // One video takes the name of the film unless it is a link or the name of a file
    #expect(TorrentNames.titles(caller: "Dune", files: ["dune.2021.mkv"]) == ["Dune"])
    #expect(TorrentNames.titles(caller: "magnet:?xt=urn:btih:1", files: ["dune.2021.mkv"]) == ["dune.2021"])
    #expect(TorrentNames.titles(caller: "dune.2021.mkv", files: ["dune.2021.mkv"]) == ["dune.2021"] && TorrentNames.titles(caller: "Show.torrent", files: ["a.mkv"]) == ["Show"])
    // A pack keeps the names of the files, unless the heading is that of an episode
    let pack = ["Show.S01E01.mkv", "Show.S01E02.mkv", "Extras.mkv"]
    #expect(TorrentNames.titles(caller: "Show", files: pack) == ["Show.S01E01", "Show.S01E02", "Extras"])
    #expect(TorrentNames.titles(caller: "Show · S1 E2", files: pack) == ["Show · S1 E1", "Show · S1 E2", "Extras"])
    #expect(TorrentNames.titles(caller: "", files: pack) == ["Show.S01E01", "Show.S01E02", "Extras"])
}

@MainActor @Test func voiceoverKeepsTheQuality() {
    var item = Playlist.Item(url: "https://a.com/ru/720", title: "E1")
    item.qualities = [.init(name: "1080p", url: "https://a.com/ru/1080"), .init(name: "720p", url: "https://a.com/ru/720")]
    item.voiceovers = [.init(id: "ru", name: "RU", url: "https://a.com/ru", selected: true),
                       .init(id: "en", name: "EN", url: "https://a.com/en", qualities: [.init(name: "720p", url: "https://a.com/en/720"), .init(name: "480p", url: "https://a.com/en/480")])]
    // The new voiceover has the quality that plays: its link of that quality, its list of qualities
    var same = item
    Player.apply(item.voiceovers[1], to: &same)
    #expect(same.url == "https://a.com/en/720" && same.qualities.map(\.name) == ["720p", "480p"] && same.voiceovers.map(\.selected) == [false, true])
    // It has not: its own link plays and the menu has "Auto"
    item.url = "https://a.com/ru/1080"
    Player.apply(item.voiceovers[1], to: &item)
    #expect(item.url == "https://a.com/en" && item.qualities.map(\.name) == ["Auto", "720p", "480p"])
}

@Test func audioChoicesAreCounted() {
    let key = "audio_track_stats"
    let before = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(before, forKey: key) }
    UserDefaults.standard.removeObject(forKey: key)
    TrackLogic.recordAudioChoice("a|ru|ac3|6", label: "A")
    TrackLogic.recordAudioChoice("b|en|aac|2", label: "B")
    TrackLogic.recordAudioChoice("a|ru|ac3|6", label: "A")
    #expect(TrackLogic.audioStats.map(\.signature) == ["a|ru|ac3|6", "b|en|aac|2"] && TrackLogic.audioStats.map(\.count) == [2, 1])
    // A new track goes ahead of the ones chosen as often, and the list is not longer than 20
    for n in 0..<30 { TrackLogic.recordAudioChoice("t\(n)|en|aac|2", label: "T") }
    #expect(TrackLogic.audioStats.count == 20 && TrackLogic.audioStats.first?.signature == "a|ru|ac3|6")
}

@MainActor @Test func musicOverTheEnding() {
    let short = Segment(kind: .ed, start: 1300, end: 1390), long = Segment(kind: .ed, start: 1000, end: 1200)
    #expect(AudioOverlay.end(of: short) == 1390 && AudioOverlay.end(of: long) == 1090)
    // Only an ending of 87 s and more, and only where the music plays
    #expect(AudioOverlay.active([short, long], at: 1350) == short && AudioOverlay.active([short, long], at: 1100) == nil && AudioOverlay.active([short, long], at: 1050) == long)
    #expect(AudioOverlay.active([Segment(kind: .ed, start: 1300, end: 1380), opening], at: 1350) == nil && AudioOverlay.active([opening], at: 10) == nil)
    #expect(AudioOverlay.url("https://a.com/s", duration: 1512.5) == "https://a.com/s?duration=1512.5" && AudioOverlay.url("https://a.com/s?id=1", duration: 90) == "https://a.com/s?id=1&duration=90.0")
}

/// With the services of the internet: TEST_RUNNER_SUBTITLES=1 xcodebuild test ...
@Test(.enabled(if: ProcessInfo.processInfo.environment["SUBTITLES"] != nil), .timeLimit(.minutes(1)))
func findsAndDownloadsSubtitles() async throws {
    let film = try #require(SubtitleSearch.parseName("The.Matrix.1999.1080p.BluRay.mkv"))
    let found = try #require(await SubtitleSearch.search(film, languages: ["en", "ru"]))
    #expect(found.title.lowercased().contains("matrix") && !found.hits.isEmpty && !found.keyRejected)
    let directory = FileManager.default.temporaryDirectory.appending(path: "subtitles-test")
    defer { try? FileManager.default.removeItem(at: directory) }
    let hit = try #require(found.hits.first)
    let file = try #require(try await SubtitleSearch.download(hit, into: directory))
    #expect(try Data(contentsOf: file).count > 1000)
    // An episode by the number of TMDB
    let episode = try #require(await SubtitleSearch.search(.init("Breaking Bad", season: 1, episode: 1, tmdb: 1396), languages: ["en"]))
    #expect(!episode.hits.isEmpty)
    // An episode by its name
    let named = try #require(SubtitleSearch.parseName("Breaking.Bad.S01E02.720p.mkv"))
    let byName = try #require(await SubtitleSearch.search(named, languages: ["en"]))
    #expect(byName.title == "Breaking Bad S01E02" && !byName.hits.isEmpty)
}
