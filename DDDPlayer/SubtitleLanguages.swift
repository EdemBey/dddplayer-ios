import Foundation

/// The languages of "Find subtitles": OpenSubtitles.com's codes. The same list as in the LampaX plugin.
enum SubtitleLanguages {
    struct Language: Equatable, Identifiable {
        var code: String
        var englishName: String
        var id: String { code }

        /// In the language of the interface; English for the codes the system does not know.
        func displayName(_ ui: Locale = .current) -> String {
            let locale = Locale(identifier: code == "zh-ca" ? "yue" : code)
            guard let language = locale.language.languageCode?.identifier, let name = ui.localizedString(forLanguageCode: language),
                  name.lowercased() != language else { return englishName }
            if let region = locale.region?.identifier, let country = ui.localizedString(forRegionCode: region) { return "\(name.localizedCapitalized) (\(country))" }
            return name.localizedCapitalized
        }
    }

    static func find(_ code: String) -> Language? { all.first { $0.code == code } }

    /// The codes of the system's languages to the ones used here.
    static func fromDevice(_ language: String) -> [String] {
        let codes: [String]
        switch language {
        case "iw": codes = ["he"]
        case "in": codes = ["id"]
        case "nb", "nn": codes = ["no"]
        case "az": codes = ["az-az"]
        case "zh": codes = ["zh-cn", "zh-tw"]
        case "pt": codes = ["pt-br", "pt-pt"]
        default: codes = [language]
        }
        return codes.filter { find($0) != nil }
    }

    /// SubtitleDB's own codes to the ones used here.
    static func fromSubtitleDB(_ language: String) -> String {
        switch language.lowercased() {
        case "zh": return "zh-cn"
        case "zt": return "zh-tw"
        case "pb": return "pt-br"
        case "pt": return "pt-pt"
        case let code: return code
        }
    }

    /// For the menu: the chosen ones, then the usual ones, then by name.
    static func sorted(chosen: [String], ui: Locale = .current) -> [Language] {
        let first = (chosen + ["ru", "en", "uk"]).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return all.map { ($0, first.firstIndex(of: $0.code) ?? first.count, $0.displayName(ui)) }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }

    static let all: [Language] = """
        ab Abkhazian|af Afrikaans|sq Albanian|am Amharic|ar Arabic|an Aragonese|hy Armenian|as Assamese|at Asturian|az-az Azerbaijani|eu Basque|be Belarusian|bn Bengali|bs Bosnian|br Breton|bg Bulgarian|my Burmese|ca Catalan|ze Chinese bilingual|zh-ca Chinese Cantonese|zh-cn Chinese Simplified|zh-tw Chinese Traditional|hr Croatian|cs Czech|da Danish|pr Dari|nl Dutch|en English|eo Esperanto|et Estonian|ex Extremaduran|fi Finnish|fr French|gd Gaelic|gl Galician|ka Georgian|de German|el Greek|he Hebrew|hi Hindi|hu Hungarian|is Icelandic|ig Igbo|id Indonesian|ia Interlingua|ga Irish|it Italian|ja Japanese|kn Kannada|kk Kazakh|km Khmer|ko Korean|ku Kurdish|lv Latvian|lt Lithuanian|lb Luxembourgish|mk Macedonian|ms Malay|ml Malayalam|ma Manipuri|mr Marathi|mn Mongolian|me Montenegrin|nv Navajo|ne Nepali|se Northern Sami|no Norwegian|oc Occitan|or Odia|fa Persian|pl Polish|pt-pt Portuguese European|pt-br Portuguese Brazilian|pm Portuguese Mozambique|ps Pushto|ro Romanian|ru Russian|sx Santali|sr Serbian|sd Sindhi|si Sinhalese|sk Slovak|sl Slovenian|so Somali|az-zb South Azerbaijani|es Spanish|sp Spanish European|ea Spanish Latin American|sw Swahili|sv Swedish|sy Syriac|tl Tagalog|ta Tamil|tt Tatar|te Telugu|tm-td Tetum|th Thai|tp Toki Pona|tr Turkish|tk Turkmen|uk Ukrainian|ur Urdu|uz Uzbek|vi Vietnamese|cy Welsh
        """.split(separator: "|").map { entry in
            let parts = entry.split(separator: " ", maxSplits: 1)
            return Language(code: String(parts[0]), englishName: String(parts[1]))
        }
}
