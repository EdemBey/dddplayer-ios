import Foundation

// Ports of the Android player's TorrentPeerTuner and TorrentQueueTuner. Both are asked about once a second with what the torrent does.

struct TorrentSample {
    var now: Double // seconds of a clock that only goes forward
    var position: Double
    /// Bytes per second: of the torrent and of the film (0 is not known yet).
    var rate, needed: Int64
    /// All that is wanted now is downloaded.
    var isResting: Bool
    var peers: Int
}

/// An average speed over some seconds of even playback.
private struct TunerWindow {
    private(set) var start = -1.0
    private var lastTime = 0.0, lastPosition = 0.0
    private(set) var rateSum: Int64 = 0
    private(set) var samples = 0, resting = 0
    private(set) var isSettling = true

    /// At the start, after a seek and after a pause the speed grows from zero.
    func isBroken(by s: TorrentSample) -> Bool {
        start < 0 || s.now - lastTime > 5 || abs(s.position - lastPosition) > s.now - lastTime + 5
    }

    mutating func restart(_ now: Double, isSettling: Bool) {
        (start, rateSum, samples, resting, self.isSettling) = (now, 0, 0, 0, isSettling)
    }

    mutating func add(_ s: TorrentSample) {
        (lastTime, lastPosition) = (s.now, s.position)
        rateSum += s.rate
        samples += 1
        if s.isResting { resting += 1 }
    }
}

/// The "Auto" limit of peers: more of them only while the torrent is slower than the film and only if they help.
struct TorrentPeerTuner {
    private(set) var limit = TorrentLogic.defaultMaxPeers
    private var window = TunerWindow()
    private var rateBefore: Int64 = 0 // before the limit was raised, 0: no trial is going on
    private var restUntil = 0.0, rest = 120.0

    mutating func update(_ s: TorrentSample) {
        if window.isBroken(by: s) { window.restart(s.now, isSettling: true) }
        window.add(s)
        guard s.now - window.start >= 10 else { return }
        let average = window.rateSum / Int64(window.samples)
        // The speed of a torrent that has nothing to load says nothing
        let isSlow = window.resting * 5 < window.samples && average < s.needed * 125 / 100
        let wasSettling = window.isSettling
        window.restart(s.now, isSettling: false)
        if wasSettling { return }
        if rateBefore > 0 {
            let helped = !isSlow || average >= rateBefore * 110 / 100
            rateBefore = 0
            if !helped {
                limit -= 20
                restUntil = s.now + rest
                // The speed jumps by itself: repeated trials would creep up to the greatest limit
                rest *= 2
                return
            }
        }
        if isSlow, s.now >= restUntil, s.peers >= limit * 90 / 100, limit + 20 <= TorrentLogic.maxPeersOptions.max()! {
            rateBefore = max(average, 1)
            limit += 20
            // The new peers need time to connect and to gain speed
            window.restart(s.now, isSettling: true)
        }
    }
}

/// How many seconds of requests wait at each peer. Few make seeks fast: the peers first send what was asked for the old place.
/// But when the peers answer later than that, their queues run dry. Such peers cannot be told from slow ones, so the longer
/// queue is tried when the torrent is slower than the film, and stays only if it helps.
struct TorrentQueueTuner {
    static let short = 1, long = 3
    private(set) var seconds = short
    private var window = TunerWindow()
    private var previous: Int64 = -1 // the speed in the window before
    private var rateBefore: Int64 = -1 // before the queue was made longer, -1: no trial is going on
    private var peersBefore = 1
    private var trialStart = 0.0, restUntil = 0.0, rest = 60.0

    mutating func update(_ s: TorrentSample) {
        // It has helped: the peers of this torrent are like that
        if seconds == Self.long, rateBefore < 0 { return }
        if window.isBroken(by: s) {
            // The speeds before and after a seek say nothing about the queue
            if rateBefore >= 0 { seconds = Self.short }
            (rateBefore, previous) = (-1, -1)
            window.restart(s.now, isSettling: true)
        }
        window.add(s)
        guard s.now - window.start >= 4 else { return }
        let average = window.rateSum / Int64(window.samples)
        let isBusy = window.resting == 0
        let isSlow = isBusy && (s.needed == 0 || average < s.needed * 125 / 100)
        let before = previous, wasSettling = window.isSettling
        window.restart(s.now, isSettling: false)
        if wasSettling { return }
        previous = average
        if rateBefore >= 0 {
            guard isBusy else { return }
            // More speed from more peers is not the merit of the queue
            let expected = rateBefore * Int64(max(s.peers, peersBefore)) / Int64(peersBefore)
            if average > expected * 150 / 100 {
                rateBefore = -1
            } else if s.now - trialStart >= 16 {
                (rateBefore, seconds, restUntil) = (-1, Self.short, s.now + rest)
                rest *= 2
            }
        } else if isSlow, average > 0, s.now >= restUntil, before >= 0, average <= before * 120 / 100 {
            (rateBefore, peersBefore, seconds, trialStart, previous) = (average, max(s.peers, 1), Self.long, s.now, -1)
            window.restart(s.now, isSettling: true)
        }
    }
}

/// How long the start of a torrent is held back: until the loading can keep up with the film to its end.
public struct TorrentStart: Sendable {
    public enum Decision: Equatable, Sendable {
        case go
        /// How much of what is needed is here (%), how long it will take (nil: not known) and the window to load meanwhile.
        case wait(percent: Int, seconds: Int?, preload: Int64?)
    }

    private static let smoothSeconds = 10.0 // of the film, on top of what the loading is short of
    /// Seconds, -1 is until smooth playback.
    private let limit: Int
    private var since: Double?
    private var loadedBefore: Int64 = 0, loadingSince = 0.0
    private var average = 0.0

    public init(limit: Int) { self.limit = limit }

    /// nil while the duration is not known: the player waits for the header anyway.
    public mutating func decide(now: Double, position: Double, duration: Double, buffered: Double, speed: Double, stats: Torrent.Stats) -> Decision? {
        if since == nil { (since, loadedBefore) = (now, stats.downloaded) }
        if stats.downloaded <= loadedBefore { loadingSince = now }
        if stats.bytesPerSecond > 0 {
            average = average == 0 ? Double(stats.bytesPerSecond) : average + 0.3 * (Double(stats.bytesPerSecond) - average)
        }
        // While a torrent speeds up, the rate of libtorrent (an average itself) is several times behind
        let rate = now - loadingSince < 2 ? average : max(average, Double(stats.downloaded - loadedBefore) / (now - loadingSince))
        guard duration > 0, stats.size > 0 else { return nil }
        let bytesPerSecond = Double(stats.size) / duration * max(speed, 0.1)
        let remaining = Double(stats.size) * max(0, 1 - position / duration)
        let bufferedBytes = max(0, buffered - position) * Double(stats.size) / duration
        let ready = max(bufferedBytes, Double(stats.ready))
        let target = Self.preload(remaining: remaining, bytesPerSecond: bytesPerSecond, rate: rate)
        let goal = min(rate > 0 ? target : min(Self.smoothSeconds * bytesPerSecond, remaining), ready + Double(stats.room))
        let left = limit < 0 ? nil : max(0, Int((Double(limit) - (now - since!)).rounded(.up)))
        if ready >= goal || left == 0 { return .go }
        let smoothIn = rate > 0 ? Int(((goal - ready) / rate).rounded(.up)) : nil
        return .wait(percent: min(99, Int(ready * 100 / goal)), seconds: [smoothIn, left].compactMap { $0 }.min(),
                     preload: rate > 0 ? Int64(max(0, target - bufferedBytes)) : nil)
    }

    /// Bytes to load first: at 80 % of the speed (it jumps) the rest comes while the film plays. 0 if the torrent is faster than the film.
    static func preload(remaining: Double, bytesPerSecond: Double, rate: Double) -> Double {
        let rate = rate * 0.8
        guard rate < bytesPerSecond else { return 0 }
        return min(remaining, remaining * (1 - rate / bytesPerSecond) + bytesPerSecond * smoothSeconds)
    }
}
