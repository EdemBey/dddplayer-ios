import Testing
@testable import Torrent

// The cases of the Android player's TorrentPeerTunerTest and TorrentQueueTunerTest

private struct PeerPlay {
    var tuner = TorrentPeerTuner(), now = 0.0, position = 0.0

    mutating func callAsFunction(_ seconds: Int, resting: (Int) -> Bool = { _ in false }, isFull: Bool = true, speed: (Int) -> Int) -> Int {
        for second in 0..<seconds {
            now += 1; position += 1
            let limit = tuner.limit
            tuner.update(.init(now: now, position: position, rate: Int64(speed(limit) * 1000), needed: 100_000,
                               isResting: resting(second), peers: isFull ? limit : limit / 2))
        }
        return tuner.limit
    }
}

@Test func morePeersWhileTheyHelp() {
    var play = PeerPlay()
    #expect(play(19) { $0 } == 60)
    #expect(play(300) { $0 } == 140)
    #expect(play(300) { $0 } == 140)
    play = PeerPlay()
    #expect(play(1000) { $0 / 4 } == 200)
}

@Test func backWhenMorePeersDoNotHelp() {
    var play = PeerPlay()
    #expect(play(25) { _ in 50 } == 80)
    #expect(play(20) { _ in 50 } == 60)
    #expect(play(100) { _ in 50 } == 60)
    play = PeerPlay()
    var raises = 0
    for _ in 0..<3600 {
        let before = play.tuner.limit
        if play(1, speed: { _ in 50 }) > before { raises += 1 }
    }
    #expect(raises == 5)
}

@Test func peersStayWhenThereIsNoNeed() {
    var play = PeerPlay()
    #expect(play(100) { _ in 200 } == 60)
    #expect(play(100, resting: { $0 % 4 == 0 }) { _ in 90 } == 60)
    #expect(play(100, isFull: false) { _ in 10 } == 60)
    play = PeerPlay()
    for _ in 0..<20 {
        play.position += 60
        #expect(play(15) { _ in 10 } == 60)
    }
}

private struct QueuePlay {
    var tuner = TorrentQueueTuner(), now = 0.0, position = 0.0

    mutating func callAsFunction(_ seconds: Int, needed: Int64 = 100, resting: Bool = false, peers: (Int) -> Int = { _ in 4 },
                                 speed: (Int, Int) -> Int) -> Int {
        for second in 0..<seconds {
            now += 1; position += 1
            tuner.update(.init(now: now, position: position, rate: Int64(speed(tuner.seconds, second)), needed: needed,
                               isResting: resting, peers: peers(second)))
        }
        return tuner.seconds
    }
}

@Test func longerQueueStaysWhenPeersAnswerLate() {
    var play = QueuePlay()
    #expect(play(30) { queue, _ in queue == 3 ? 80 : 10 } == 3)
    #expect(play(300) { _, _ in 10 } == 3)
    play = QueuePlay()
    #expect(play(60, needed: 0) { queue, _ in queue == 3 ? 50 : 10 } == 3)
    play = QueuePlay()
    #expect(play(15) { _, _ in 10 } == 3)
    #expect(play(20, resting: true) { _, _ in 0 } == 3)
    #expect(play(300) { queue, _ in queue == 3 ? 80 : 10 } == 3)
}

@Test func longerQueueGoesWhenItDoesNotHelp() {
    var play = QueuePlay()
    #expect(play(15) { _, _ in 50 } == 3)
    #expect(play(20) { _, _ in 50 } == 1)
    var trials = 0
    for _ in 0..<3600 {
        let before = play.tuner.seconds
        if play(1, speed: { _, _ in 50 }) > before { trials += 1 }
    }
    #expect(trials == 5)
    play = QueuePlay()
    let peers = { $0 < 14 ? 2 : 5 }
    #expect(play(60, needed: 1000, peers: peers) { _, second in 10 * peers(second) } == 1)
}

@Test func queueIsNotTouchedWithoutAReason() {
    var play = QueuePlay()
    #expect(play(100) { _, _ in 130 } == 1)
    #expect(play(100, resting: true) { _, _ in 10 } == 1)
    play = QueuePlay()
    #expect(play(24) { _, second in 1 << (second / 4) } == 1)
    play = QueuePlay()
    for _ in 0..<20 {
        play.position += 600
        #expect(play(8) { _, _ in 10 } == 1)
    }
    for silence in 1...40 {
        var fresh = TorrentQueueTuner()
        for second in 0..<120 {
            fresh.update(.init(now: Double(second), position: 0, rate: second < silence ? 0 : 200, needed: 100, isResting: false, peers: 4))
        }
        #expect(fresh.seconds == 1, "silent for \(silence) s")
    }
}

@Test func startWaitsUntilTheLoadingKeepsUp() {
    var stats = Torrent.Stats()
    (stats.size, stats.room, stats.bytesPerSecond) = (1_000_000, 1 << 40, 500) // 1000 B/s of film
    func decide(_ start: inout TorrentStart, now: Double, ready: Int64, duration: Double = 1000) -> TorrentStart.Decision? {
        stats.ready = ready
        return start.decide(now: now, position: 0, duration: duration, buffered: 0, speed: 1, stats: stats)
    }
    var smooth = TorrentStart(limit: -1)
    #expect(decide(&smooth, now: 0, ready: 0, duration: 0) == nil)
    // 60 % of the film is short of, and 10 s on top
    #expect(decide(&smooth, now: 1, ready: 61_000) == .wait(percent: 10, seconds: 1098, preload: 610_000))
    #expect(decide(&smooth, now: 2, ready: 610_000) == .go)
    var limited = TorrentStart(limit: 20)
    #expect(decide(&limited, now: 0, ready: 0) == .wait(percent: 0, seconds: 20, preload: 610_000))
    #expect(decide(&limited, now: 20, ready: 0) == .go)
    // Faster than the film: nothing to wait for
    stats.bytesPerSecond = 2000
    var fast = TorrentStart(limit: -1)
    #expect(decide(&fast, now: 0, ready: 0) == .go)
    // A full disk: what fits has to do
    (stats.bytesPerSecond, stats.room) = (500, 0)
    var full = TorrentStart(limit: -1)
    #expect(decide(&full, now: 0, ready: 5_000) == .go)
}
