import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @ObservedObject var player: Player
    @State private var link = ""
    @AppStorage("lampa") private var lampaAddress = ""
    /// The app starts where it was left.
    @AppStorage("lampaIsOpen") private var lampaIsOpen = false
    @State private var isEditingLampa = false
    @State private var newAddress = ""
    @State private var showingSettings = false
    @State private var errorMessage: String?
    @State private var savedPlaylists = SavedPlaylists.list
    @State private var playlistEditorShown = false
    @State private var editingPlaylist: SavedPlaylist?
    @State private var channels: ChannelSelection?
    @State private var smbServers = SmbServers.list
    @State private var smbEditorShown = false
    @State private var editingSmb: SmbServer?
    @State private var dlnaFound: [DlnaServer] = []
    @State private var dlnaSearching = false
    @State private var dlnaSearched = false
    @State private var addingDlna = false
    @State private var dlnaAddress = ""
    @State private var extraHistory = HomeHistory.extra
    @State private var historyExpanded = false
    @State private var confirmClearHistory = false
    #if os(iOS)
    @State private var isPickingFile = false
    @State private var isPickingFolder = false
    #endif

    private var history: [HistoryEntry] {
        let own = player.history
        let seen = Set(own.map(\.source))
        return own + extraHistory.filter { !seen.contains($0.source) }
    }

    private var dlnaServers: [DlnaServer] {
        var servers = DlnaServers.saved
        for server in dlnaFound where !servers.contains(where: { $0.controlUrl == server.controlUrl || $0.location == server.location }) {
            servers.append(server)
        }
        return servers
    }

    /// The built-in Lampa (our Lampa, plugins and Alloha helper); an old default address migrates to it.
    private var effectiveLampaAddress: String {
        let builtin = Lampa.defaultAddress
        let stored = lampaAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if stored.isEmpty || stored == Lampa.publicAddress || stored == Lampa.publicAddress + "/" {
            return LocalServer.shared.baseURL != nil ? builtin : (stored.isEmpty ? builtin : stored)
        }
        return stored
    }

    var body: some View {
        Group {
            if lampaIsOpen, Lampa.isAvailable, let address = Lampa.address(effectiveLampaAddress) {
                LampaView(address: address, player: player) { lampaIsOpen = false }
            } else {
                menu
            }
        }
        #if os(iOS)
        // Any file: iOS does not know the type of many videos (MKV)
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { player.open(file: url) }
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { openFolder(url) }
        }
        #endif
        .fullScreenCover(item: Binding(get: { player.session }, set: { if $0 == nil { player.close() } })) { _ in
            PlayerView(player: player, engine: player.engine)
        }
        .alert(player.failure ?? "", isPresented: Binding(
            get: { player.session == nil && player.failure != nil }, set: { if !$0 { player.clearFailure() } }
        )) {}
        .alert(errorMessage ?? "", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK", role: .cancel) { errorMessage = nil } }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(isPresented: $playlistEditorShown) {
            PlaylistEditor(playlist: editingPlaylist) { savedPlaylists = SavedPlaylists.list }
        }
        .sheet(isPresented: $smbEditorShown) {
            SmbServerEditor(server: editingSmb) { smbServers = SmbServers.list }
        }
        .sheet(item: $channels) { selection in
            ChannelListView(entries: selection.entries) { index in
                channels = nil
                startPlaylist(selection.entries, start: index)
            }
        }
        .onChange(of: showingSettings) { _, shown in if !shown { refresh() } }
        .onAppear { refresh() }
        .task { await searchDlnaIfNeeded() }
    }

    private var menu: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Magnet or video link", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit(openLink)
                    Button("Play", systemImage: "play.fill", action: openLink).disabled(link.isEmpty)
                    #if os(iOS)
                    Button("Open a video or .torrent file", systemImage: "folder") { isPickingFile = true }
                    Button("Pick a folder", systemImage: "folder.badge.plus") { isPickingFolder = true }
                    #endif
                }
                if Lampa.isAvailable {
                    Section {
                        if LocalServer.shared.baseURL != nil || !lampaAddress.isEmpty {
                            Button { lampaIsOpen = true } label: { Label("Lampa", systemImage: "film.stack") }
                                .contextMenu {
                                    Button("Change the address", systemImage: "pencil", action: editLampa)
                                    if LocalServer.shared.baseURL != nil {
                                        Button("Use the built-in Lampa", systemImage: "house", role: .destructive) { lampaAddress = "" }
                                    } else {
                                        Button("Remove", systemImage: "trash", role: .destructive) { lampaAddress = "" }
                                    }
                                }
                        } else {
                            Button("Add Lampa", systemImage: "plus", action: editLampa)
                        }
                    }
                }
                playlistsSection
                if !dlnaServers.isEmpty || dlnaSearching {
                    dlnaSection
                } else {
                    Section("Network") {
                        dlnaRows
                    }
                }
                smbSection
                if !history.isEmpty {
                    historySection
                }
            }
            .navigationTitle("DDD Player")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
        }
        .alert("Lampa's address", isPresented: $isEditingLampa) {
            TextField(Lampa.defaultAddress, text: $newAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Open") {
                lampaAddress = newAddress
                lampaIsOpen = true
            }
            .disabled(Lampa.address(newAddress) == nil)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Add DLNA server", isPresented: $addingDlna) {
            TextField("http://server:port/rootDesc.xml", text: $dlnaAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Add") { addDlnaServer() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Address of the device description, e.g. http://192.168.1.5:8200/rootDesc.xml")
        }
        .alert("Clear all history?", isPresented: $confirmClearHistory) {
            Button("Cancel", role: .cancel) {}
            Button("Clear all", role: .destructive) { clearHistory() }
        }
    }

    // MARK: - Sections

    private var playlistsSection: some View {
        Section("Playlists") {
            ForEach(savedPlaylists) { playlist in
                Button {
                    openSavedPlaylist(playlist)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.name).foregroundStyle(.primary)
                        Text(playlist.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .contextMenu {
                    Button("Edit", systemImage: "pencil") {
                        editingPlaylist = playlist
                        playlistEditorShown = true
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        SavedPlaylists.remove(playlist.id)
                        savedPlaylists = SavedPlaylists.list
                    }
                }
            }
            Button("Add playlist", systemImage: "plus") {
                editingPlaylist = nil
                playlistEditorShown = true
            }
        }
    }

    private var dlnaSection: some View {
        Section("Media servers (DLNA)") {
            dlnaRows
        }
    }

    @ViewBuilder private var dlnaRows: some View {
        ForEach(dlnaServers) { server in
            NavigationLink {
                DlnaBrowseView(server: server, objectId: DlnaLogic.rootId, title: server.name, player: player, onWatched: recordPlaylistProgress)
            } label: {
                Label(server.name, systemImage: "externaldrive.connected.to.line.below")
            }
            .contextMenu {
                if DlnaServers.saved.contains(where: { $0.location == server.location }) {
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        DlnaServers.remove(server)
                        refresh()
                    }
                }
            }
        }
        if dlnaSearching {
            HStack {
                ProgressView()
                Text("Searching for media servers…").foregroundStyle(.secondary)
            }
        } else if dlnaServers.isEmpty {
            Text("No media servers found").foregroundStyle(.secondary)
        }
        Button(dlnaSearched ? "Search again" : "Search for media servers", systemImage: "magnifyingglass") {
            Task { await searchDlnaIfNeeded(force: true) }
        }
        Button("Add server by address", systemImage: "plus") {
            dlnaAddress = ""
            addingDlna = true
        }
    }

    private var smbSection: some View {
        Section("Network folders (SMB)") {
            ForEach(smbServers) { server in
                if let address = SmbLogic.parseAddress(server.address) {
                    NavigationLink {
                        SmbBrowseView(server: server, address: address, player: player)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name).foregroundStyle(.primary)
                            Text(SmbLogic.format(address)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") {
                            editingSmb = server
                            smbEditorShown = true
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            SmbServers.remove(server.id)
                            smbServers = SmbServers.list
                        }
                    }
                }
            }
            Button("Add network folder", systemImage: "plus") {
                editingSmb = nil
                smbEditorShown = true
            }
        }
    }

    private var historySection: some View {
        Section {
            let all = history
            let visible = historyExpanded ? all : Array(all.prefix(3))
            ForEach(visible, id: \.source) { entry in
                Button { player.open(entry.source, title: entry.title) } label: { HistoryRow(entry: entry, poster: HomeHistory.poster(for: entry.source)) }
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) { removeHistory(entry) }
                        Button("Clear all", systemImage: "trash.fill", role: .destructive) { confirmClearHistory = true }
                    }
            }
            if all.count > 3 {
                Button(historyExpanded ? "Collapse" : "All history (\(all.count))") {
                    historyExpanded.toggle()
                }
            }
            Button("Clear all history", systemImage: "trash", role: .destructive) { confirmClearHistory = true }
        } header: {
            Text("Continue watching")
        }
    }

    // MARK: - Actions

    private func refresh() {
        #if DEBUG
        // simctl launch <device> io.github.edembey.dddplayer -openSettings 1
        if UserDefaults.standard.bool(forKey: "openSettings") { showingSettings = true }
        #endif
        savedPlaylists = SavedPlaylists.list
        smbServers = SmbServers.list
        extraHistory = HomeHistory.extra
    }

    private func editLampa() {
        newAddress = effectiveLampaAddress
        isEditingLampa = true
    }

    private func openLink() {
        guard !link.isEmpty else { return }
        player.open(link: link)
        link = ""
    }

    private func recordPlaylistProgress(_ item: Playlist.Item) {
        let title = item.title.isEmpty ? HomeLogic.defaultStreamTitle(item.url) : item.title
        HomeHistory.record(url: item.url, title: title, position: item.position, duration: item.duration)
        extraHistory = HomeHistory.extra
    }

    private func startPlaylist(_ entries: [M3uItem], start: Int) {
        guard entries.indices.contains(start) else { return }
        for entry in entries {
            if let poster = entry.poster?.absoluteString { HomeHistory.rememberPoster(poster, for: entry.url) }
        }
        let playlist = Playlist.fromM3u(entries, start: start)
        player.open(playlist) { item in recordPlaylistProgress(item) }
    }

    private func openSavedPlaylist(_ saved: SavedPlaylist) {
        guard let url = URL(string: saved.url) else {
            errorMessage = String(localized: "This link is not supported")
            return
        }
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { throw URLError(.badServerResponse) }
                let content = String(decoding: data, as: UTF8.self)
                let entries = M3uParser.parse(content, baseURL: url)
                guard !entries.isEmpty else {
                    errorMessage = String(localized: "Playlist is empty")
                    return
                }
                if entries.count == 1 {
                    startPlaylist(entries, start: 0)
                } else {
                    channels = ChannelSelection(entries: entries)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    #if os(iOS)
    private func openFolder(_ url: URL) {
        FolderScope.keep(url)
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])) ?? []
        let entries = urls.map { file -> FileEntry in
            let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            return FileEntry(name: file.lastPathComponent, path: file.path, isDirectory: values?.isDirectory ?? false, size: Int64(values?.fileSize ?? 0))
        }
        let videos = FileBrowserLogic.visibleEntries(entries).filter { $0.isVideo || $0.isPlaylist }
        guard !videos.isEmpty else {
            errorMessage = String(localized: "No videos here")
            return
        }
        let items = videos.map { entry in
            Playlist.Item(
                url: URL(fileURLWithPath: entry.path).absoluteString,
                title: entry.name.split(separator: ".", omittingEmptySubsequences: false).dropLast().joined(separator: "."),
                hash: nil,
                position: 0,
                qualities: [],
                subtitles: []
            )
        }
        let playlist = Playlist(items: items, start: 0)
        player.open(playlist) { [self] item in recordPlaylistProgress(item) }
    }
    #endif

    private func searchDlnaIfNeeded(force: Bool = false) async {
        if dlnaSearching || (dlnaSearched && !force) { return }
        dlnaSearching = true
        await Task.yield()
        let found = await DlnaClient.discover()
        dlnaFound = found
        dlnaSearching = false
        dlnaSearched = true
    }

    private func addDlnaServer() {
        let text = HomeLogic.normalizeStreamUrl(dlnaAddress)
        guard !text.isEmpty else { return }
        Task {
            if let server = await DlnaClient.describe(text) {
                DlnaServers.put(server)
                refresh()
            } else {
                errorMessage = String(localized: "Could not open this server")
            }
        }
    }

    private func removeHistory(_ entry: HistoryEntry) {
        if player.history.contains(entry) { player.forget(entry) }
        HomeHistory.remove(entry.source)
        extraHistory = HomeHistory.extra
    }

    private func clearHistory() {
        let entries = player.history
        for entry in entries { player.forget(entry) }
        HomeHistory.clear()
        extraHistory = HomeHistory.extra
    }
}

struct ChannelSelection: Identifiable {
    let id = UUID()
    let entries: [M3uItem]
}

private struct ChannelListView: View {
    let entries: [M3uItem]
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    private var sections: [(group: String, items: [(offset: Int, item: M3uItem)])] {
        var order: [String] = []
        var groups: [String: [(offset: Int, item: M3uItem)]] = [:]
        for (index, entry) in entries.enumerated() {
            let group = entry.group ?? ""
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append((index, entry))
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections, id: \.group) { section in
                    Section(section.group.isEmpty ? String(localized: "Channels") : section.group) {
                        ForEach(section.items, id: \.offset) { pair in
                            Button {
                                onSelect(pair.offset)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ChannelLogo(url: pair.item.poster)
                                    Text(pair.item.title?.isEmpty == false ? pair.item.title! : HomeLogic.defaultStreamTitle(pair.item.url))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Playlist")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}

private struct ChannelLogo: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Image(systemName: "tv").foregroundStyle(.secondary)
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct PlaylistEditor: View {
    let playlist: SavedPlaylist?
    let onChange: () -> Void
    @State private var name = ""
    @State private var url = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("M3U link", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } footer: {
                    Text("Name is optional; the host is used when empty")
                }
                if playlist != nil {
                    Section {
                        Button("Delete", role: .destructive) {
                            if let playlist { SavedPlaylists.remove(playlist.id) }
                            onChange()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(playlist == nil ? String(localized: "Add playlist") : String(localized: "Playlist"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
                        let id = playlist?.id ?? UUID().uuidString
                        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        SavedPlaylists.put(SavedPlaylist(id: id, name: displayName.isEmpty ? HomeLogic.defaultPlaylistName(trimmed) : displayName, url: trimmed))
                        onChange()
                        dismiss()
                    }
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                name = playlist?.name ?? ""
                url = playlist?.url ?? ""
            }
        }
    }
}

private struct SmbServerEditor: View {
    let server: SmbServer?
    let onChange: () -> Void
    @State private var name = ""
    @State private var address = ""
    @State private var user = ""
    @State private var domain = ""
    @State private var password = ""
    @State private var invalid = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("smb://server/shared_folder", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("User (empty for guest, DOMAIN\\user)", text: $user)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Domain", text: $domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                } header: {
                    Text("Network folder")
                } footer: {
                    if invalid { Text("Enter an address like smb://server/shared_folder").foregroundStyle(.red) }
                }
                if let server {
                    Section {
                        Button("Delete", role: .destructive) {
                            SmbServers.remove(server.id)
                            onChange()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(server == nil ? String(localized: "Add network folder") : String(localized: "Network folder"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard SmbLogic.parseAddress(address) != nil else { invalid = true; return }
                        let id = server?.id ?? UUID().uuidString
                        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let saved = SmbServer(id: id, name: trimmedName, address: address.trimmingCharacters(in: .whitespacesAndNewlines), user: user.trimmingCharacters(in: .whitespacesAndNewlines), domain: domain.trimmingCharacters(in: .whitespacesAndNewlines))
                        SmbServers.put(saved, password: password)
                        onChange()
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let server {
                    name = server.name
                    address = server.address
                    user = server.user
                    domain = server.domain
                    password = SmbServers.password(for: server.id)
                }
            }
        }
    }
}

/// Folder browser for an SMB share; videos open through `SMBFiles.source(for:)`.
private struct SmbBrowseView: View {
    let server: SmbServer
    let address: SmbAddress
    let player: Player
    @State private var entries: [SmbEntry]?
    @State private var error: String?
    @State private var playing = false

    private var sorted: [FileEntry] {
        let list = entries ?? []
        let visible = FileBrowserLogic.visibleEntries(list.map { FileEntry(name: $0.name, path: $0.name, isDirectory: $0.isDirectory, size: $0.size) })
        return visible.filter { $0.isDirectory || $0.isVideo }
    }

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if entries == nil && error == nil {
                HStack {
                    ProgressView()
                    Text("Loading…").foregroundStyle(.secondary)
                }
            }
            ForEach(sorted, id: \.name) { entry in
                if entry.isDirectory {
                    let child = SmbAddress(host: address.host, port: address.port, share: address.share, path: SmbLogic.childPath(address.path, entry.name))
                    NavigationLink {
                        SmbBrowseView(server: server, address: child, player: player)
                    } label: {
                        Label(entry.name, systemImage: "folder")
                    }
                } else {
                    Button {
                        play(entry)
                    } label: {
                        HStack {
                            Label(entry.name, systemImage: "film")
                            Spacer()
                            Text(FileBrowserLogic.formatSize(entry.size, units: FileBrowserLogic.sizeUnits))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(playing)
                }
            }
            if let entries, sorted.isEmpty {
                Text("No videos here").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(address.path.isEmpty ? server.name : address.path.split(separator: "/").last.map(String.init) ?? server.name)
        .task(id: address) {
            entries = nil
            error = nil
            do {
                entries = try await SmbBrowser.list(address, server: server)
            } catch {
                self.error = String(localized: "Could not open") + ": \(error.localizedDescription)"
            }
        }
    }

    private func play(_ entry: FileEntry) {
        let file = SmbAddress(host: address.host, port: address.port, share: address.share, path: SmbLogic.childPath(address.path, entry.name))
        playing = true
        Task {
            let failure = await player.openSmb(address: file, title: entry.name.split(separator: ".").dropLast().joined(separator: "."))
            playing = false
            if let failure { error = failure }
        }
    }
}

/// Folder browser for a DLNA server; videos play with the server's http links.
private struct DlnaBrowseView: View {
    let server: DlnaServer
    let objectId: String
    let title: String
    let player: Player
    let onWatched: (Playlist.Item) -> Void
    @State private var entries: [DlnaEntry]?
    @State private var failed = false

    private var sorted: [DlnaEntry] {
        (entries ?? []).sorted { a, b in
            if a.isContainer != b.isContainer { return a.isContainer }
            return FileBrowserLogic.naturalCompare(a.title, b.title) == .orderedAscending
        }
    }

    var body: some View {
        List {
            if failed {
                Text("Could not open this folder").foregroundStyle(.red)
            }
            if entries == nil && !failed {
                HStack {
                    ProgressView()
                    Text("Loading…").foregroundStyle(.secondary)
                }
            }
            ForEach(sorted, id: \.id) { entry in
                if entry.isContainer {
                    NavigationLink {
                        DlnaBrowseView(server: server, objectId: entry.id, title: entry.title, player: player, onWatched: onWatched)
                    } label: {
                        Label(entry.title, systemImage: "folder")
                    }
                } else {
                    Button {
                        play(entry)
                    } label: {
                        HStack {
                            Label(entry.title, systemImage: "film")
                            Spacer()
                            if entry.size > 0 {
                                Text(FileBrowserLogic.formatSize(entry.size, units: FileBrowserLogic.sizeUnits))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let entries, sorted.isEmpty {
                Text("No videos here").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
        .task(id: objectId) {
            entries = nil
            failed = false
            if let result = await DlnaClient.browse(server, objectId: objectId) {
                entries = result.filter { $0.isContainer || $0.url != nil }
            } else {
                failed = true
            }
        }
    }

    private func play(_ selected: DlnaEntry) {
        let videos = sorted.filter { !$0.isContainer && $0.url != nil }
        guard let index = videos.firstIndex(of: selected) else { return }
        let items = videos.map { video in
            Playlist.Item(
                url: video.url ?? "",
                title: video.title,
                hash: nil,
                position: 0,
                qualities: [],
                subtitles: video.subtitleUrls.map { url in
                    Playlist.Subtitles(name: URL(string: url)?.lastPathComponent ?? "", url: url)
                }
            )
        }
        let playlist = Playlist(items: items, start: index)
        player.open(playlist) { item in onWatched(item) }
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    let poster: String?

    private var position: Double { entry.positions[entry.file] ?? 0 }

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: poster.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    Color(white: 0.2)
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title).lineLimit(2).foregroundStyle(.primary)
                ProgressView(value: entry.progress).tint(.red)
                if !HomeLogic.progressLabel(position: position, duration: entry.duration).isEmpty {
                    Text(HomeLogic.progressLabel(position: position, duration: entry.duration))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
