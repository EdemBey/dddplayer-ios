import SwiftUI

/// "Find subtitles" for the playing video.
struct SubtitleSearchView: View {
    @ObservedObject var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var languages: [String] = []
    @State private var result: SubtitleSearch.Result?
    @State private var message: String?
    @State private var isBusy = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Search title", text: $title).onSubmit { Task { await search() } }.fieldRow()
                    NavigationLink {
                        LanguagesList(languages: $languages)
                    } label: {
                        LabeledContent("Subtitle languages", value: languages.compactMap { SubtitleLanguages.find($0)?.displayName() }.joined(separator: ", "))
                    }
                    Button("Search") { Task { await search() } }.disabled(isBusy)
                }
                if isBusy { ProgressView().frame(maxWidth: .infinity) }
                if let message {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(message)
                            if result?.hits.isEmpty == true, result?.keyRejected != true { Text("Change the title or the languages").font(.footnote) }
                        }
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                    }
                }
                if let result, !result.hits.isEmpty {
                    Section {
                        ForEach(result.hits) { hit in
                            Button { Task { await add(hit) } } label: {
                                VStack(alignment: .leading) {
                                    Text(SubtitleLanguages.find(hit.language)?.displayName() ?? hit.language.uppercased())
                                    if !hit.release.isEmpty { Text(hit.release).font(.caption).foregroundStyle(.secondary) }
                                    let kinds = [hit.forced ? String(localized: "Forced") : nil, hit.hearingImpaired ? "SDH" : nil].compactMap { $0 }
                                    if !kinds.isEmpty { Text(kinds.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                            .disabled(isBusy)
                        }
                    } header: { SectionTitle(title: Text(verbatim: result.title)) }
                }
            }
            .page(Text("Subtitle search"), icon: "captions.bubble.fill", detail: player.session.map { Text(verbatim: $0.title) })
            #if os(iOS)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            #endif
        }
        .task {
            title = player.subtitleSearchTitle
            languages = player.subtitleSearchLanguages
            await search()
        }
        .onChange(of: languages) { _, new in player.subtitleSearchLanguages = new }
    }

    private func search() async {
        isBusy = true
        defer { isBusy = false }
        message = nil
        guard let query = player.subtitleQuery(typed: title.trimmingCharacters(in: .whitespaces) == player.subtitleSearchTitle ? nil : title) else {
            result = nil
            let untyped = title.trimmingCharacters(in: .whitespaces).isEmpty || title == player.subtitleSearchTitle
            return message = untyped ? String(localized: "Could not tell the title from the video name") : String(localized: "Which episode is it? Add it to the title: Title S01E05")
        }
        result = await player.searchSubtitles(query)
        if result == nil {
            message = String(localized: "Subtitle search failed")
        } else if result?.keyRejected == true {
            message = String(localized: "OpenSubtitles refused: check the key and the daily limit")
        } else if result?.hits.isEmpty == true {
            message = String(localized: "No subtitles found")
        }
    }

    private func add(_ hit: SubtitleSearch.Hit) async {
        isBusy = true
        defer { isBusy = false }
        do {
            guard let file = try await player.downloadSubtitles(hit) else { return message = String(localized: "Subtitle search failed") }
            player.addSubtitles(file: file, language: TrackLogic.primaryLanguage(hit.language))
            dismiss()
        } catch {
            message = String(localized: "OpenSubtitles refused: check the key and the daily limit")
        }
    }
}

private struct LanguagesList: View {
    @Binding var languages: [String]

    var body: some View {
        List(SubtitleLanguages.sorted(chosen: languages)) { language in
            Button {
                if let index = languages.firstIndex(of: language.code) { languages.remove(at: index) } else { languages.append(language.code) }
            } label: {
                HStack {
                    Text(language.displayName())
                    Spacer()
                    if languages.contains(language.code) { Image(systemName: "checkmark") }
                }
            }
        }
        .page(Text("Subtitle languages"), icon: "character.bubble.fill")
    }
}
