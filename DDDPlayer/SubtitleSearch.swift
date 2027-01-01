import Foundation

/// "Find subtitles": the name of the video → IMDb id (Cinemeta) → subtitles (SubtitleDB). Neither needs a key.
/// With the user's own key OpenSubtitles.com is asked too (SubtitleSearch.kt of the Android player).
enum SubtitleSearch {
    struct Query: Equatable {
        var title: String
        var year: Int?
        var season: Int?
        var episode: Int?
        /// Known from the app that started the player: no search by name then.
        var tmdb: Int?
        /// Typed by the user: with no year the first match is trusted.
        var typed = false

        init(_ title: String, year: Int? = nil, season: Int? = nil, episode: Int? = nil, tmdb: Int? = nil, typed: Bool = false) {
            (self.title, self.year, self.season, self.episode, self.tmdb, self.typed) = (title, year, season, episode, tmdb, typed)
        }
    }

    struct Hit: Equatable, Identifiable {
        var id: Int
        var language: String
        var release: String
        var format: String
        /// `id` is then an OpenSubtitles file_id.
        var openSubtitles = false
        var forced = false
        var hearingImpaired = false
    }

    /// `title` is what was matched, so the user sees if it is the wrong film.
    struct Result: Equatable {
        var title: String
        var hits: [Hit]
        var keyRejected = false
    }

    /// 401, 403 and 406 of OpenSubtitles: a wrong key, or the daily limit of downloads is used up.
    struct KeyRejected: Error {}
    private struct NotFound: Error {}

    private static let clientName = "dddplayer"
    private static let openSubtitlesBase = "https://api.opensubtitles.com/api/v1"
    private static let maxBytes = 5 * 1024 * 1024
    private static let perLanguage = 10
    private static let formats: Set<String> = ["srt", "vtt", "ass", "ssa"]

    // MARK: - Names

    private static func rx(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let extensionRx = rx(#"(?i)\.(mkv|mp4|avi|ts|m2ts|mov|webm|m3u8|mpd|m4v)$"#)
    private static let episodeRx = rx(#"(?i)\bS(\d{1,2}) ?E(\d{1,3})\b|\b(\d{1,2})x(\d{2})\b"#)
    private static let yearRx = rx(#"\b(19|20)\d{2}\b"#)
    private static let tagsRx = rx(#"(?i)\b(2160p|1080[pi]|720p|480p|4K|UHD|HDR|BDRip|BDRemux|BluRay|WEB[- ]?DL|WEBRip|HDRip|HDTV|DVDRip)\b"#)
    // Lampa's online episodes have no name of the show: "S2 / Серия 3"
    private static let namelessRx = rx(#"(?i)^\s*((S|Сезон|Season) ?\d+ ?/|(\d+ )?(серия|серія|серыя|эпизод|епізод|episode)\b)"#)
    private static let namelessEpisodeRx = rx(#"(?:^|[^a-zA-Zа-яА-Я0-9])(?:[Ss]|[Сс]езон|[Ss]eason) ?(\d{1,3}) ?/ ?\D*(\d{1,4})"#)
    private static let typedEpisodeRx = rx(#"(?i)[ ._-]*\bS(\d{1,2})[ ._-]*E(\d{1,3})\s*$"#)
    // In brackets only: "Blade Runner 2049" is a name
    private static let typedYearRx = rx(#"\s*\(((?:19|20)\d{2})\)\s*$"#)
    private static let filler: Set<String> = ["the", "and", "part", "season", "episode", "movie", "film", "ova", "special"]
    private static let qualities: Set<String> = ["144", "240", "360", "480", "720", "1080", "1440", "2160"]
    private static let junk: Set<String> = ["index", "master", "video", "playlist", "manifest", "stream", "movie", "play"]

    private static func first(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func group(_ match: NSTextCheckingResult?, _ index: Int, in text: String) -> String? {
        guard let match, index < match.numberOfRanges, let range = Range(match.range(at: index), in: text) else { return nil }
        return String(text[range])
    }

    /// The first name that tells an episode wins, otherwise the first one with a usable title.
    static func query(_ names: String?...) -> Query? {
        let parsed = names.compactMap { $0.flatMap(parseName) }
        // Beside "S2 / Серия 3" a link's "a1b2c3d4.mp4" is no film's name
        let nameless = names.contains { $0.map { first(namelessRx, in: $0) != nil } ?? false }
        return parsed.first { $0.episode != nil } ?? (nameless ? nil : parsed.first)
    }

    static func parseName(_ name: String) -> Query? {
        if first(namelessRx, in: name) != nil { return nil }
        var text = extensionRx.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: "")
        text = text.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        let whole = NSRange(text.startIndex..., in: text)
        let episode = first(episodeRx, in: text)
        // A number at the very start is the title itself: "1917", "2012 (2009)"
        let year = yearRx.matches(in: text, range: whole).last { $0.range.location > 0 }
        let end = [episode?.range.location, year?.range.location, first(tagsRx, in: text)?.range.location].compactMap { $0 }.min() ?? whole.length
        var title = (text as NSString).substring(to: end)
        title = title.replacingOccurrences(of: #"\[[^\]]*]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -([/|:"))
        if !title.contains(where: { $0.isLetter || $0.isNumber }) || junk.contains(title.lowercased()) { return nil }
        if title.count > 4, title.allSatisfy(\.isNumber) { return nil }
        // "720.mp4" of a CDN link is a quality, not a title
        let yearText = group(year, 0, in: text)
        if episode == nil, yearText == nil, qualities.contains(title.hasSuffix("p") ? String(title.dropLast()) : title) { return nil }
        let season = (group(episode, 1, in: text) ?? group(episode, 3, in: text)).flatMap(Int.init)
        let number = (group(episode, 2, in: text) ?? group(episode, 4, in: text)).flatMap(Int.init)
        return Query(title, year: yearText.flatMap(Int.init), season: season, episode: number)
    }

    /// What the user typed instead of the video's name: "Title", "Title (1999)" or "Title S02E03".
    /// The episode that plays stays, a special (season 0) is looked for as a film of its own.
    /// nil: no title, or an episode of an unknown number (a film's subtitles must not be loaded for it).
    static func typedQuery(_ typed: String, playing: Query?, videoTitle: String?) -> Query? {
        let marker = first(typedEpisodeRx, in: typed)
        let named = marker.map { (typed as NSString).substring(to: $0.range.location) } ?? typed
        let year = first(typedYearRx, in: named)
        let title = (year.map { (named as NSString).substring(to: $0.range.location) } ?? named).trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return nil }
        let nameless = playing == nil ? videoTitle.flatMap { first(namelessRx, in: $0) != nil ? $0 : nil } : nil
        var numbers: (season: Int, episode: Int)?
        if marker != nil {
            numbers = (Int(group(marker, 1, in: typed)!)!, Int(group(marker, 2, in: typed)!)!)
        } else if let nameless {
            guard let match = first(namelessEpisodeRx, in: nameless), let season = group(match, 1, in: nameless).flatMap(Int.init),
                  let episode = group(match, 2, in: nameless).flatMap(Int.init) else { return nil }
            numbers = (season, episode)
        }
        let season = numbers?.season ?? playing?.season, episode = numbers?.episode ?? playing?.episode
        let special = marker == nil && season == 0
        return Query(title, year: group(year, 1, in: named).flatMap(Int.init), season: special ? nil : season, episode: special ? nil : episode, typed: true)
    }

    /// The same video by its `named` query, for when TMDB's number finds nothing.
    /// An item named with no episode has the episode's own title, not the show's: nil then.
    static func byName(_ query: Query, _ named: Query?) -> Query? {
        guard var named, (named.episode != nil) == (query.episode != nil) else { return nil }
        (named.season, named.episode) = (query.season, query.episode)
        return named
    }

    static func label(_ title: String, _ query: Query) -> String {
        guard let season = query.season, let episode = query.episode else { return title }
        return (title + String(format: " S%02dE%02d", season, episode)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Search

    /// nil: the request failed. Empty hits: nothing was found.
    static func search(_ query: Query, languages: [String], key: String = "") async -> Result? {
        var imdb: String?, matched: String?
        var free: Result?
        do {
            if query.tmdb != nil {
                free = try await searchByTMDB(query, languages)
            } else {
                free = try await searchByName(query, languages) { imdb = $0; matched = label($1, query) }
            }
        } catch is NotFound {
            free = Result(title: matched ?? query.title, hits: [])
        } catch { free = nil }
        if key.isEmpty { return free }
        // What was matched, even if SubtitleDB then failed: OpenSubtitles is asked for that id
        let title = matched ?? free?.title ?? label(query.title, query)
        do {
            let request = try openSubtitles(openSubtitlesURL(query, imdb: imdb, languages: languages), key: key)
            let byTitleOnly = query.tmdb == nil && imdb == nil && query.episode == nil
            let own = parseOpenSubtitles(try await execute(request), languages: languages, title: byTitleOnly ? query.title : nil)
            return own.isEmpty ? free : Result(title: title, hits: ordered(own + (free?.hits ?? []), languages))
        } catch is KeyRejected {
            return Result(title: title, hits: free?.hits ?? [], keyRejected: true)
        } catch { return free }
    }

    /// Sorted lowercase parameters, else the API answers with a redirect.
    static func openSubtitlesURL(_ query: Query, imdb: String?, languages: [String]) -> URL {
        var params: [String: String] = [:]
        let episode = query.episode != nil
        let id = imdb.map { String($0.drop { $0 == "t" }.drop { $0 == "0" }) }
        if let tmdb = query.tmdb {
            params[episode ? "parent_tmdb_id" : "tmdb_id"] = "\(tmdb)"
        } else if let id {
            params[episode ? "parent_imdb_id" : "imdb_id"] = id
        } else {
            params["query"] = query.title.lowercased()
            if let year = query.year, !episode { params["year"] = "\(year)" }
        }
        if let season = query.season, let number = query.episode {
            params["season_number"] = "\(season)"
            params["episode_number"] = "\(number)"
        }
        params["languages"] = languages.sorted().joined(separator: ",")
        // A space as "+": "%20" is redirected too, and redirects are not followed with the key
        let text = params.sorted { $0.key < $1.key }.map { "\($0.key)=\(formEncoded($0.value))" }.joined(separator: "&")
        return URL(string: "\(openSubtitlesBase)/subtitles?\(text)")!
    }

    private static func formEncoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._ "))!
            .replacingOccurrences(of: " ", with: "+")
    }

    /// `title`: searched by it alone, OpenSubtitles answers with anything then: only the rows that name it are kept.
    static func parseOpenSubtitles(_ json: [String: Any], languages: [String], title: String? = nil) -> [Hit] {
        let all = (json["data"] as? [[String: Any]] ?? []).compactMap { $0["attributes"] as? [String: Any] }
        let rows = title.map { naming(all, $0) } ?? all
        let hits = rows.compactMap { attributes -> Hit? in
            guard let file = (attributes["files"] as? [[String: Any]])?.first, let id = JSON.int(file["file_id"]), id > 0 else { return nil }
            return Hit(id: id, language: (attributes["language"] as? String ?? "").lowercased(), release: attributes["release"] as? String ?? "", format: "srt",
                       openSubtitles: true, forced: attributes["foreign_parts_only"] as? Bool ?? false, hearingImpaired: attributes["hearing_impaired"] as? Bool ?? false)
        }
        return ordered(hits, languages)
    }

    // Accents and apostrophes are spelled both ways in release names: "Pokémon", "Ocean's"
    private static func words(_ text: String) -> [String] {
        text.decomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"[\p{M}'’]"#, with: "", options: .regularExpression).lowercased()
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
    }

    private static func naming(_ rows: [[String: Any]], _ title: String) -> [[String: Any]] {
        let named = rows.map { row -> ([String: Any], Set<String>) in
            let feature = row["feature_details"] as? [String: Any]
            let file = (row["files"] as? [[String: Any]])?.first
            let text = [row["release"], file?["file_name"], feature?["title"], feature?["movie_name"], feature?["parent_title"]].compactMap { $0 as? String }.joined(separator: " ")
            return (row, Set(words(text)))
        }
        func with(_ wanted: [String]) -> [[String: Any]] { named.filter { $0.1.isSuperset(of: wanted) }.map(\.0) }
        let all = words(title)
        // Short words and numbers tell a sequel apart ("Toy Story 3"), but not every release has them
        let telling = all.filter { $0.count > 2 && !filler.contains($0) }
        let found = with(all)
        return found.isEmpty ? (telling.isEmpty ? [] : with(telling)) : found
    }

    private static func ordered(_ hits: [Hit], _ languages: [String]) -> [Hit] {
        groups(hits, by: \.language, languages).flatMap { group -> [Hit] in
            // The lists of OpenSubtitles and of the others are apart, the one that came first goes first
            var kinds: [Bool] = []
            for hit in group where !kinds.contains(hit.openSubtitles) { kinds.append(hit.openSubtitles) }
            return kinds.flatMap { own in group.filter { $0.openSubtitles == own }.prefix(perLanguage) }
        }
    }

    /// By the language in the order of the wanted ones (the others last), each language as it came.
    private static func groups(_ hits: [Hit], by language: KeyPath<Hit, String>, _ languages: [String]) -> [[Hit]] {
        var order: [String] = []
        for hit in hits where !order.contains(hit[keyPath: language]) { order.append(hit[keyPath: language]) }
        return order.enumerated().sorted { (languages.firstIndex(of: $0.element) ?? languages.count, $0.offset) < (languages.firstIndex(of: $1.element) ?? languages.count, $1.offset) }
            .map { item in hits.filter { $0[keyPath: language] == item.element } }
    }

    // MARK: - Services

    private static func searchByTMDB(_ query: Query, _ languages: [String]) async throws -> Result {
        let path = query.episode == nil ? "v1/by-tmdb/movie/\(query.tmdb!)"
            : "v1/by-tmdb/tv/\(query.tmdb!)/season/\(query.season ?? 0)/episode/\(query.episode!)"
        // The app's title may be just the episode's ("S2 / Серия 3"): for a show the numbers say more
        return Result(title: query.episode == nil ? query.title : label("", query), hits: try await hits(path, languages))
    }

    private static func searchByName(_ query: Query, _ languages: [String], onMatch: (String, String) -> Void) async throws -> Result {
        let type = query.episode != nil ? "series" : "movie"
        let segment = "search=\(query.title).json".addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~=")))!
        let catalog = URL(string: "https://v3-cinemeta.strem.io/catalog/\(type)/top/\(segment)")!
        guard let match = pickTitle(try await getJSON(catalog), query) else { return Result(title: query.title, hits: []) }
        onMatch(match.imdb, match.name)
        let movie = "v1/by-imdb/\(match.imdb.drop { !$0.isNumber })"
        guard query.episode != nil else { return Result(title: match.name, hits: try await hits(movie, languages)) }
        // Episodes are addressed by the TMDB id only
        let answer = try await getJSON(subtitleDB(movie, [], limit: 1))
        guard let tmdb = JSON.int((answer["title"] as? [String: Any])?["tmdb_id"]) else { throw URLError(.cannotParseResponse) }
        let path = "v1/by-tmdb/tv/\(tmdb)/season/\(query.season ?? 0)/episode/\(query.episode!)"
        return Result(title: label(match.name, query), hits: try await hits(path, languages))
    }

    /// One request per language: in a shared one English fills the whole limit and the others get nothing.
    /// One failed language does not lose the others' subtitles.
    private static func hits(_ path: String, _ languages: [String]) async throws -> [Hit] {
        var answers: [[Hit]] = [], failures: [Error] = []
        for language in languages {
            do { answers.append(parseHits(try await getJSON(subtitleDB(path, [language])), languages: languages)) } catch { failures.append(error) }
        }
        if answers.isEmpty, let error = failures.first { throw error }
        return answers.flatMap { $0 }
    }

    /// The IMDb id and the name of the best match: nil rather than a wrong one, the list is fuzzy.
    /// A show's year in a file name is often the episode's, so it does not rule a show out.
    static func pickTitle(_ json: [String: Any], _ query: Query) -> (imdb: String, name: String)? {
        let list = (json["metas"] as? [[String: Any]] ?? []).filter { ($0["imdb_id"] as? String)?.hasPrefix("tt") == true }
        let series = query.episode != nil
        func sameYear(_ meta: [String: Any]) -> Bool { query.year.map { (meta["releaseInfo"] as? String)?.hasPrefix("\($0)") == true } ?? false }
        func bare(_ name: String) -> String { String(name.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let named = list.filter { bare($0["name"] as? String ?? "") == bare(query.title) }
        let best = named.first(where: sameYear)
            ?? (series || query.year == nil ? named.first : nil)
            ?? list.first.flatMap { series || sameYear($0) || (query.typed && query.year == nil) ? $0 : nil }
        return best.flatMap { meta in (meta["imdb_id"] as? String).map { ($0, meta["name"] as? String ?? "") } }
    }

    /// The readable formats only, in the order of `languages`.
    static func parseHits(_ json: [String: Any], languages: [String]) -> [Hit] {
        let items = (json["subtitles"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        let hits = items.compactMap { item -> Hit? in
            guard let id = JSON.int(item["id"]) else { return nil }
            let format = (item["format"] as? String ?? "").lowercased()
            guard formats.contains(format) else { return nil }
            return Hit(id: id, language: SubtitleLanguages.fromSubtitleDB(item["language"] as? String ?? ""), release: item["release_name"] as? String ?? "",
                       format: format, forced: item["forced"] as? Bool ?? false, hearingImpaired: item["hearing_impaired"] as? Bool ?? false)
        }
        return groups(hits, by: \.language, languages).flatMap { $0.prefix(perLanguage) }
    }

    private static func subtitleDB(_ path: String, _ languages: [String], limit: Int = 100) -> URL {
        var components = URLComponents(string: "https://api.thesubtitledb.org/\(path)")!
        components.queryItems = (languages.isEmpty ? [] : [URLQueryItem(name: "lang", value: languages.joined(separator: ","))])
            + (limit > 0 ? [URLQueryItem(name: "limit", value: "\(limit)")] : []) + [URLQueryItem(name: "client", value: clientName)]
        return components.url!
    }

    // MARK: - Download

    /// The file in `directory`; nil: the download failed. Both services answer in UTF-8 whatever the original encoding was.
    /// `KeyRejected` is thrown for OpenSubtitles.
    static func download(_ hit: Hit, into directory: URL, key: String = "") async throws -> URL? {
        var source: URLRequest
        if hit.openSubtitles {
            // OpenSubtitles gives a temporary link first, and counts this request against the daily limit
            var ask = try openSubtitles(URL(string: "\(openSubtitlesBase)/download")!, key: key)
            ask.httpMethod = "POST"
            ask.httpBody = try JSONSerialization.data(withJSONObject: ["file_id": hit.id, "sub_format": "srt"])
            ask.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard let link = try await execute(ask)["link"] as? String, Playlist.isWeb(link), let url = URL(string: link) else { return nil }
            source = URLRequest(url: url)
        } else {
            source = URLRequest(url: subtitleDB("get/\(hit.id)", [], limit: 0))
        }
        source.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: source), let http = response as? HTTPURLResponse,
              200..<300 ~= http.statusCode, data.count <= maxBytes else { return nil }
        let named = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").components(separatedBy: ".").last?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).lowercased() ?? ""
        let release = hit.release.replacingOccurrences(of: #"[^\p{L}\p{N} ._()-]"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces).prefix(60)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "\(hit.language.uppercased()) \(release) \(hit.id).\(formats.contains(named) ? named : hit.format)")
        try data.write(to: file, options: .atomic)
        return file
    }

    // MARK: - Transport

    private static func openSubtitles(_ url: URL, key: String) throws -> URLRequest {
        var request = URLRequest(url: url)
        // A pasted invisible or non-Latin character would make the system's error quote the key
        guard key.unicodeScalars.allSatisfy({ ("!"..."~").contains($0) }) else { throw KeyRejected() }
        request.setValue(key, forHTTPHeaderField: "Api-Key")
        request.setValue("\(clientName) v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        return request
    }

    /// The key must not follow a redirect to another host.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static func execute(_ request: URLRequest) async throws -> [String: Any] {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if [401, 403, 406].contains(code) { throw KeyRejected() }
        guard 200..<300 ~= code, let object = JSON.parse(String(decoding: data, as: UTF8.self)) as? [String: Any] else { throw URLError(.badServerResponse) }
        return object
    }

    private static func getJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw NotFound() }
        guard 200..<300 ~= code, let object = JSON.parse(String(decoding: data, as: UTF8.self)) as? [String: Any] else { throw URLError(.badServerResponse) }
        return object
    }
}

/// The OpenSubtitles.com key of the user: kept in the Keychain, like TorBox's. An empty string removes it.
enum OpenSubtitles {
    static var key: String? {
        get { Keychain.read("opensubtitles") }
        set { Keychain.write(newValue, for: "opensubtitles") }
    }
}
