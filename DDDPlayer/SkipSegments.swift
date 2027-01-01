import Foundation

/// JSON from a page or a server is not trusted: a wrong type is "nothing", never a crash.
enum JSON {
    static func parse(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }

    /// A number, not a boolean.
    static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue.isFinite ? number.doubleValue : nil
    }

    /// A whole number of a sane size: a huge one from a page must not crash the conversion.
    static func int(_ value: Any?) -> Int? {
        guard let number = double(value), abs(number) < 1e15 else { return nil }
        return Int(number)
    }

    /// An address the page may hand to the player: the page is not trusted with the app's own files.
    static func webURLs(_ value: Any?) -> [String] {
        let raw: [Any] = (value as? [Any]) ?? (value.map { [$0] } ?? [])
        return raw.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter(Playlist.isWeb)
    }
}

/// Opening, ending and recap to skip: X-DDD-Segments, AniSkip, the series databases and the file's own chapter names.
/// Times are in seconds.
enum SkipSegments {
    typealias Segment = Player.Segment

    /// An array of {"type","startTime","endTime"}, sorted.
    static func parseInline(_ array: [Any]) -> [Segment] {
        sorted(array.compactMap { item in
            let entry = item as? [String: Any]
            return segment(entry?["type"] as? String ?? "", entry)
        })
    }

    /// An answer of an address: {"data":[...]}, AniSkip {"results":[{"interval":{..},"skipType":..}]}, an array,
    /// TheIntroDB {"intro":[{"start_ms","end_ms"}],"recap":[..],"credits":[..]} or IntroDB {"intro":{..},"outro":..}.
    /// The duration is for an `end_ms` of null (to the end of the video).
    static func parse(_ json: String, duration: Double = 0) -> [Segment] {
        switch JSON.parse(json.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case let array as [Any]: return parseInline(array)
        case let root as [String: Any]:
            if let data = root["data"] as? [Any] { return parseInline(data) }
            guard let results = root["results"] as? [Any] else { return parseSeries(root, duration: duration) }
            return sorted(results.compactMap { item in
                let result = item as? [String: Any]
                return segment(result?["skipType"] as? String ?? "", result?["interval"] as? [String: Any])
            })
        default: return []
        }
    }

    /// AniSkip's numbers of episodes are often shifted, but every result knows the length of the video it was marked on:
    /// only those of the playing video's length are kept.
    static func parseAniSkipMatching(_ json: String, duration: Double) -> [Segment] {
        guard duration > 0, let root = JSON.parse(json.trimmingCharacters(in: .whitespacesAndNewlines)) as? [String: Any],
              let results = root["results"] as? [Any] else { return [] }
        return sorted(results.compactMap { item in
            let result = item as? [String: Any]
            guard let length = JSON.double(result?["episodeLength"]), length > 0, abs(length - duration) <= 1.5 else { return nil }
            return segment(result?["skipType"] as? String ?? "", result?["interval"] as? [String: Any])
        })
    }

    /// Each type comes from the first answer that has it: neighbour episodes only add what the episode itself lacks.
    static func mergeByType(_ lists: [[Segment]]) -> [Segment] {
        sorted(lists.reduce(into: []) { result, next in result += next.filter { n in !result.contains { $0.kind == n.kind } } })
    }

    /// The addresses in order up to the first answer with an opening: an earlier one wins, a later one adds the missing types.
    static func fromURLs(_ urls: [String], load: (String) async -> [Segment]) async -> [Segment] {
        var result: [Segment] = []
        for url in urls {
            result = mergeByType([result, await load(url)])
            if result.contains(where: { $0.kind == .op }) { break }
        }
        return result
    }

    /// The segment the position is in; the last second is left out, the button is no use then.
    static func active(_ segments: [Segment], at position: Double) -> Segment? {
        segments.first { position >= $0.start && position < $0.end - 1 }
    }

    /// The segment for the button: with `buttonSeconds` above 0 it goes out that long after the start.
    static func button(_ segments: [Segment], at position: Double, buttonSeconds: Int) -> Segment? {
        active(segments, at: position).flatMap { buttonSeconds <= 0 || position < $0.start + Double(buttonSeconds) ? $0 : nil }
    }

    /// Two sources of one episode: the own ones stay, a downloaded one is added if it does not overlap an own one
    /// by more than 5 s (or lie inside it). Touching and a little overlap keep both.
    static func combine(_ own: [Segment], _ downloaded: [Segment]) -> [Segment] {
        if own.isEmpty || downloaded.isEmpty { return own.isEmpty ? downloaded : own }
        let extra = downloaded.filter { d in
            !own.contains { min($0.end, d.end) - max($0.start, d.start) > 5 || (d.start >= $0.start && d.end <= $0.end) }
        }
        return sorted(own + extra)
    }

    private static let chapterKinds: [(Segment.Kind, Regex<AnyRegexOutput>)] = [
        (.op, try! Regex(#"(op|opening|intro|opening credits|опенинг|заставка)\s*\d*"#)),
        (.ed, try! Regex(#"(ed|ending|outro|credits|end credits|ending credits|эндинг|титры)\s*\d*"#)),
        (.recap, try! Regex(#"recap|previously|пересказ|ранее"#)),
        (.preview, try! Regex(#"preview|next episode|next episode preview|превью|анонс"#)),
    ]

    /// Chapters named like a segment (Opening, Ending, Preview): a chapter lasts up to the next one, the last to the end.
    /// The whole name must fit, so "Intro to X" is not an opening.
    static func fromChapters(_ chapters: [Player.Chapter], duration: Double) -> [Segment] {
        chapters.enumerated().compactMap { index, chapter in
            let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let kind = chapterKinds.first(where: { title.wholeMatch(of: $0.1) != nil })?.0 else { return nil }
            let end = index + 1 < chapters.count ? chapters[index + 1].start : duration
            return end > chapter.start ? Segment(kind: kind, start: chapter.start, end: end) : nil
        }
    }

    /// The chapters of the file plus the segments as chapters: the name at the start of a segment, "Episode" at its end,
    /// so next and previous chapter and the chapter menu work with them. Without segments the list is not changed.
    static func mergeChapters(_ container: [Player.Chapter], _ segments: [Segment], duration: Double,
                              title: (Segment.Kind) -> String, episode: String) -> [Player.Chapter] {
        if segments.isEmpty { return container }
        var result = container.map { ($0.title, $0.start) }
        func hasNear(_ time: Double) -> Bool { result.contains { abs($0.1 - time) < 1.5 } }
        // All the starts first: the end of one segment must not push out the name of its neighbour
        for segment in segments where !hasNear(segment.start) { result.append((title(segment.kind), segment.start)) }
        for segment in segments where !(duration > 0 && segment.end >= duration - 1) && !hasNear(segment.end) {
            result.append((episode, segment.end))
        }
        // With no chapters of the file "previous chapter" has no target before the first segment
        if container.isEmpty, !hasNear(0) { result.append((episode, 0)) }
        return result.enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }
            .enumerated().map { Player.Chapter(id: $0.offset, title: $0.element.element.0, start: $0.element.element.1) }
    }

    /// A segment to skip by itself: the one the position is in, if its type is on, it was not skipped yet and `delay` has passed.
    static func autoSkip(_ segments: [Segment], at position: Double, skipped: Set<Segment>, enabled: Set<Segment.Kind>,
                         delay: Double = 0) -> Segment? {
        active(segments.filter { enabled.contains($0.kind) && !skipped.contains($0) }, at: position).flatMap { position >= $0.start + delay ? $0 : nil }
    }

    /// Where to seek: an end in the last seconds is the end of the episode, and the next one starts.
    static func target(end: Double, duration: Double) -> Double { duration > 0 && end >= duration - 5 ? duration : end }

    /// "Skip button" options, s; what is not among them is the whole segment (0).
    static func normalizeButtonSeconds(_ seconds: Int) -> Int { [1, 2, 3, 4, 5, 10, 15, 20, 30].contains(seconds) ? seconds : 0 }

    /// "Auto skip delay" options, s; what is not among them is no delay.
    static func normalizeDelay(_ seconds: Int) -> Int { [1, 2, 3, 5, 10].contains(seconds) ? seconds : 0 }

    /// AniSkip picks times by the length of the episode, kopenkin by `duration` (±2 s, it answers 400 without):
    /// `episodeLength=0` gets whole seconds and `duration=0` gets up to 3 decimals.
    static func url(_ url: String, duration: Double) -> String {
        guard duration > 0 else { return url }
        let milliseconds = Int((duration * 1000).rounded())
        var fraction = String(format: "%03d", milliseconds % 1000)
        while fraction.hasSuffix("0") { fraction.removeLast() }
        let seconds = "\(milliseconds / 1000)" + (fraction.isEmpty ? "" : "." + fraction)
        return url
            .replacingOccurrences(of: "(?<=[?&])episodeLength=0(?=&|$)", with: "episodeLength=\(milliseconds / 1000)", options: .regularExpression)
            .replacingOccurrences(of: "(?<=[?&])duration=0(?=&|$)", with: "duration=\(seconds)", options: .regularExpression)
    }

    // MARK: -

    private static func sorted(_ segments: [Segment]) -> [Segment] {
        segments.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    // The series databases: their keys to the types; preview and post_credits are not skipped
    private static let seriesTypes: [(String, Segment.Kind)] = [("intro", .op), ("recap", .recap), ("credits", .ed), ("outro", .ed)]

    private static func parseSeries(_ root: [String: Any], duration: Double) -> [Segment] {
        var list: [Segment] = []
        for (key, kind) in seriesTypes {
            // TheIntroDB gives an array of entries, IntroDB one entry or null
            let entries = (root[key] as? [Any])?.compactMap { $0 as? [String: Any] } ?? (root[key] as? [String: Any]).map { [$0] } ?? []
            for entry in entries {
                // start_ms null: from the beginning; end_ms null: to the end of the video (dropped without the duration)
                let start = JSON.double(entry["start_ms"]).map { $0 / 1000 } ?? 0
                let end = entry["end_ms"] is NSNull || entry["end_ms"] == nil ? duration : (JSON.double(entry["end_ms"]) ?? 0) / 1000
                // Shorter than 5 s are stubs like a recap 0–0; credits from 0 are surely wrong
                guard end > 0, start >= 0, end - start >= 5, !(kind == .ed && start == 0) else { continue }
                list.append(Segment(kind: kind, start: start, end: end))
            }
        }
        return sorted(list)
    }

    /// op, ed, recap and AniSkip's "mixed" ones; the rest is not skipped.
    private static func segment(_ raw: String, _ entry: [String: Any]?) -> Segment? {
        let kind: Segment.Kind
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "op", "mixed-op": kind = .op
        case "ed", "mixed-ed": kind = .ed
        case "recap": kind = .recap
        default: return nil
        }
        guard let start = JSON.double(entry?["startTime"]), let end = JSON.double(entry?["endTime"]), end > start, start >= 0 else { return nil }
        return Segment(kind: kind, start: start, end: end)
    }
}
