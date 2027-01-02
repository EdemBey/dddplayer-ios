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
    @State private var historyExpanded = false
    @State private var torrentsExpanded = false
    @State private var confirmClearHistory = false
    @State private var hasTorBoxKey = TorBox.key != nil
    #if os(iOS)
    @State private var isPicking = false
    @State private var picksFolder = false
    @State private var savedFolders = SavedFolders.list
    #endif

    private var history: [HistoryEntry] { player.history.filter { !$0.source.isTorrent } }
    private var torrentHistory: [HistoryEntry] { player.history.filter { $0.source.isTorrent } }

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
        // One importer: SwiftUI keeps only the last one of a view
        .fileImporter(isPresented: $isPicking, allowedContentTypes: picksFolder ? [.folder] : [.item]) { result in
            guard case .success(let url) = result else { return }
            if picksFolder { saveFolder(url) } else { player.open(file: url) }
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
        .panel(isPresented: $showingSettings) { SettingsView() }
        .panel(isPresented: $playlistEditorShown) {
            PlaylistEditor(playlist: editingPlaylist) { savedPlaylists = SavedPlaylists.list }
        }
        .panel(isPresented: $smbEditorShown) {
            SmbServerEditor(server: editingSmb) { smbServers = SmbServers.list }
        }
        .panel(item: $channels) { selection in
            ChannelListView(title: selection.title, entries: selection.entries) { index in
                channels = nil
                startPlaylist(selection.entries, start: index)
            }
        }
        // The player screen of a link that turned out to be a list is still on its way out
        .onReceive(player.$channels.compactMap { $0 }) { selection in
            Task {
                // Not at once: the assignment that is being published would put it back
                player.channels = nil
                try? await Task.sleep(for: .milliseconds(500))
                channels = selection
            }
        }
        .onChange(of: showingSettings) { _, shown in if !shown { refresh() } }
        .onAppear { refresh() }
    }

    #if os(tvOS)
    @State private var askingLink = false

    /// Shelves of cards, as the apps of the system have them.
    private var menu: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    HStack {
                        Text(verbatim: "DDD Player").font(.system(size: 57, weight: .bold))
                        Spacer()
                        Button { showingSettings = true } label: { Image(systemName: "gearshape.fill") }
                            .buttonStyle(TVPlateStyle(isRound: true))
                            .background(.white.opacity(0.14), in: Circle())
                            .accessibilityLabel(Text("Settings"))
                    }
                    .focusSection()
                    if !history.isEmpty { historyShelf("Continue watching", history) }
                    if !torrentHistory.isEmpty { historyShelf("Torrents", torrentHistory) }
                    watchShelf
                    playlistShelf
                    networkShelf
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .background(LinearGradient(colors: [Color(red: 0.11, green: 0.12, blue: 0.16), .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        }
        .modifier(HomeAlerts(home: self))
        .alert("Open a link", isPresented: $askingLink) {
            TextField("Magnet or video link", text: $link)
            Button("Play", action: openLink)
            Button("Cancel", role: .cancel) { link = "" }
        }
    }

    private func historyShelf(_ title: LocalizedStringKey, _ entries: [HistoryEntry]) -> some View {
        TVShelf(title: title) {
            ForEach(entries, id: \.source) { entry in
                Button { player.open(entry) } label: { HistoryCard(entry: entry, poster: entry.poster ?? HomePosters.poster(for: entry.source)) }
                    .buttonStyle(.borderless)
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) { removeHistory(entry) }
                        Button("Clear all", systemImage: "trash.fill", role: .destructive) { confirmClearHistory = true }
                    }
            }
        }
    }

    private var watchShelf: some View {
        TVShelf(title: "Watch") {
            if Lampa.isAvailable {
                TVTile(icon: "film.stack.fill", title: Text(verbatim: "Lampa"), detail: URL(string: effectiveLampaAddress).flatMap { $0.host() }.map { $0 == "127.0.0.1" || $0 == "localhost" ? String(localized: "Built-in") : $0 }, tint: .orange) { lampaIsOpen = true }
                    .contextMenu {
                        Button("Change the address", systemImage: "pencil", action: editLampa)
                        if !lampaAddress.isEmpty { Button("Use the built-in Lampa", systemImage: "house", role: .destructive) { lampaAddress = "" } }
                    }
            }
            TVTile(icon: "link", title: Text("Open a link"), detail: "HTTP · Magnet", tint: .blue) { askingLink = true }
            if hasTorBoxKey {
                NavigationLink { TorBoxLibraryView(player: player) } label: { TVTileLabel(icon: "icloud.fill", title: Text(verbatim: "TorBox"), tint: .mint) }
                    .buttonStyle(.card)
            }
        }
    }

    private var playlistShelf: some View {
        TVShelf(title: "Playlists") {
            ForEach(savedPlaylists) { playlist in
                TVTile(icon: "list.and.film", title: Text(verbatim: playlist.name), detail: URL(string: playlist.url)?.host() ?? playlist.url, tint: .purple) { openSavedPlaylist(playlist) }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { (editingPlaylist, playlistEditorShown) = (playlist, true) }
                        Button("Delete", systemImage: "trash", role: .destructive) { SavedPlaylists.remove(playlist.id); refresh() }
                    }
            }
            TVTile(icon: "plus", title: Text("Add playlist"), detail: "M3U") { (editingPlaylist, playlistEditorShown) = (nil, true) }
        }
    }

    private var networkShelf: some View {
        TVShelf(title: "Network") {
            ForEach(smbServers) { server in
                if let address = SmbLogic.parseAddress(server.address) {
                    NavigationLink { SmbBrowseView(server: server, address: address, player: player) } label: {
                        TVTileLabel(icon: "externaldrive.connected.to.line.below.fill", title: Text(verbatim: server.name), detail: "SMB · \(address.host)", tint: .teal)
                    }
                    .buttonStyle(.card)
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { (editingSmb, smbEditorShown) = (server, true) }
                        Button("Delete", systemImage: "trash", role: .destructive) { SmbServers.remove(server.id); refresh() }
                    }
                }
            }
            ForEach(dlnaServers) { server in
                NavigationLink { DlnaBrowseView(server: server, objectId: DlnaLogic.rootId, title: server.name, player: player) } label: {
                    TVTileLabel(icon: "server.rack", title: Text(verbatim: server.name), detail: "DLNA", tint: .green)
                }
                .buttonStyle(.card)
                .contextMenu {
                    if DlnaServers.saved.contains(where: { $0.location == server.location }) {
                        Button("Remove", systemImage: "trash", role: .destructive) { DlnaServers.remove(server); refresh() }
                    }
                }
            }
            TVTile(icon: dlnaSearching ? "ellipsis" : "magnifyingglass", title: Text("Find media servers"),
                   detail: dlnaSearching ? String(localized: "Searching…") : dlnaSearched && dlnaServers.isEmpty ? String(localized: "No media servers found") : "DLNA") { Task { await searchDlna() } }
            TVTile(icon: "plus", title: Text("Add server by address"), detail: "DLNA") { (dlnaAddress, addingDlna) = ("", true) }
            TVTile(icon: "plus", title: Text("Add network folder"), detail: "SMB") { (editingSmb, smbEditorShown) = (nil, true) }
        }
    }
    #else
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
                    Button("Open a video or .torrent file", systemImage: "folder") { (picksFolder, isPicking) = (false, true) }
                    Button("Pick a folder", systemImage: "folder.badge.plus") { (picksFolder, isPicking) = (true, true) }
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
                if hasTorBoxKey {
                    Section { NavigationLink { TorBoxLibraryView(player: player) } label: { Label { Text(verbatim: "TorBox") } icon: { Image(systemName: "icloud") } } }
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
                #if os(iOS)
                if !savedFolders.isEmpty { foldersSection }
                #endif
                if !history.isEmpty {
                    historySection("Continue watching", history, expanded: $historyExpanded, clears: true)
                }
                if !torrentHistory.isEmpty {
                    historySection("Torrents", torrentHistory, expanded: $torrentsExpanded, clears: false)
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
        .modifier(HomeAlerts(home: self))
    }
    #endif

    /// The questions of the start screen, one set for both platforms.
    private struct HomeAlerts: ViewModifier {
        let home: HomeView
        func body(content: Content) -> some View { home.alerts(content) }
    }

    private func alerts(_ content: some View) -> some View {
        content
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

    #if os(iOS)
    private var foldersSection: some View {
        Section("Folders") {
            ForEach(savedFolders) { folder in
                NavigationLink { SavedFolderView(folder: folder, player: player) } label: { Label(folder.name, systemImage: "folder") }
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            SavedFolders.remove(folder.id)
                            savedFolders = SavedFolders.list
                        }
                    }
            }
        }
    }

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
                DlnaBrowseView(server: server, objectId: DlnaLogic.rootId, title: server.name, player: player)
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
        } else if dlnaSearched, dlnaServers.isEmpty {
            Text("No media servers found").foregroundStyle(.secondary)
        }
        Button(dlnaSearched ? "Search again" : "Search for media servers", systemImage: "magnifyingglass") {
            Task { await searchDlna() }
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

    private func historySection(_ title: LocalizedStringKey, _ all: [HistoryEntry], expanded: Binding<Bool>, clears: Bool) -> some View {
        Section {
            let visible = expanded.wrappedValue ? all : Array(all.prefix(3))
            ForEach(visible, id: \.source) { entry in
                Button { player.open(entry) } label: { HistoryRow(entry: entry, poster: entry.poster ?? HomePosters.poster(for: entry.source)) }
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) { removeHistory(entry) }
                        Button("Clear all", systemImage: "trash.fill", role: .destructive) { confirmClearHistory = true }
                    }
            }
            if all.count > 3 {
                Button(expanded.wrappedValue ? "Collapse" : "All history (\(all.count))") {
                    expanded.wrappedValue.toggle()
                }
            }
            if clears {
                Button("Clear all history", systemImage: "trash", role: .destructive) { confirmClearHistory = true }
            }
        } header: {
            Text(title)
        }
    }
    #endif

    // MARK: - Actions

    private func refresh() {
        #if DEBUG
        // simctl launch <device> io.github.edembey.dddplayer -openSettings 1
        if UserDefaults.standard.bool(forKey: "openSettings") { showingSettings = true }
        #endif
        hasTorBoxKey = TorBox.key != nil
        savedPlaylists = SavedPlaylists.list
        smbServers = SmbServers.list
        #if os(iOS)
        savedFolders = SavedFolders.list
        #endif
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

    private func startPlaylist(_ entries: [M3uItem], start: Int) {
        guard entries.indices.contains(start) else { return }
        if let poster = entries[start].poster?.absoluteString { HomePosters.remember([entries[start].url: poster]) }
        player.open(Playlist.fromM3u(entries, start: start))
    }

    private func openSavedPlaylist(_ saved: SavedPlaylist) {
        guard let url = URL(string: HomeLogic.normalizeStreamUrl(saved.url)), Playlist.isWeb(url.absoluteString) else {
            errorMessage = String(localized: "This link is not supported")
            return
        }
        Task {
            do {
                guard let content = try await M3uParser.download(url), M3uParser.isList(content) else {
                    // The video itself, or an HLS stream
                    return player.open(link: url.absoluteString, title: saved.name)
                }
                // A list from the network must not lead to the files of the device or to the user's network folders
                let entries = M3uParser.parse(content, baseURL: url).filter { !["file", "smb"].contains(URL(string: $0.url)?.scheme?.lowercased()) }
                guard !entries.isEmpty else {
                    errorMessage = String(localized: "Playlist is empty")
                    return
                }
                if entries.count == 1 {
                    startPlaylist(entries, start: 0)
                } else {
                    channels = ChannelSelection(title: saved.name, entries: entries)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    #if os(iOS)
    /// The folder stays on the start screen: the bookmark outlives the restart.
    private func saveFolder(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData() else { return errorMessage = String(localized: "Could not open") }
        SavedFolders.put(SavedFolder(name: url.lastPathComponent, bookmark: bookmark))
        savedFolders = SavedFolders.list
    }
    #endif

    private func searchDlna() async {
        if dlnaSearching { return }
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
        player.forget(entry)
    }

    private func clearHistory() {
        let entries = player.history
        for entry in entries { player.forget(entry) }
    }
}

struct ChannelSelection: Identifiable {
    let id = UUID()
    let title: String
    let entries: [M3uItem]
}

private struct ChannelListView: View {
    let title: String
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
                if let last = LiveChannels.last(in: entries.map(\.url)) {
                    Section { row(last, entries[last]) } header: { SectionTitle(title: Text("Continue watching")) }
                }
                ForEach(sections, id: \.group) { section in
                    Section {
                        ForEach(section.items, id: \.offset) { pair in
                            row(pair.offset, pair.item)
                        }
                    } header: {
                        SectionTitle(title: Text(section.group.isEmpty ? String(localized: "Channels") : section.group))
                    }
                }
            }
            .page(Text(verbatim: title), icon: "list.and.film", detail: Text("Channels: \(entries.count)"))
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            #endif
        }
    }

    private func row(_ index: Int, _ item: M3uItem) -> some View {
        Button {
            onSelect(index)
            dismiss()
        } label: {
            HStack(spacing: ChannelLogo.size / 3) {
                ChannelLogo(url: item.poster)
                Text(item.title?.isEmpty == false ? item.title! : HomeLogic.defaultStreamTitle(item.url))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }
        }
    }
}

private struct ChannelLogo: View {
    #if os(tvOS)
    static let size: CGFloat = 64
    #else
    static let size: CGFloat = 40
    #endif
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Image(systemName: "tv").foregroundStyle(.secondary)
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(RoundedRectangle(cornerRadius: Self.size / 10))
    }
}

private struct PlaylistEditor: View {
    let playlist: SavedPlaylist?
    let onChange: () -> Void
    @State private var name = ""
    @State private var url = ""
    @Environment(\.dismiss) private var dismiss

    private var saveButton: some View {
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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .fieldRow()
                    TextField("M3U link", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .fieldRow()
                } footer: {
                    SectionNote("Name is optional; the host is used when empty")
                }
                #if os(tvOS)
                Section { saveButton }
                #endif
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
            .page(playlist == nil ? Text("Add playlist") : Text("Playlist"), icon: "list.and.film")
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { saveButton }
            }
            #endif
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

    private var saveButton: some View {
        Button("Save") {
            guard SmbLogic.parseAddress(address) != nil else { invalid = true; return }
            let id = server?.id ?? UUID().uuidString
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let account = SmbLogic.account(user: user, domain: domain)
            let saved = SmbServer(id: id, name: trimmedName.isEmpty ? address : trimmedName, address: address.trimmingCharacters(in: .whitespacesAndNewlines), user: account.user, domain: account.domain)
            SmbServers.put(saved, password: password)
            onChange()
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .fieldRow()
                    TextField("smb://server/shared_folder", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .fieldRow()
                    TextField("User (empty for guest, DOMAIN\\user)", text: $user)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .fieldRow()
                    TextField("Domain", text: $domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .fieldRow()
                    SecureField("Password", text: $password)
                        .fieldRow()
                } header: {
                    #if os(iOS)
                    Text("Network folder")
                    #endif
                } footer: {
                    if invalid { Text("Enter an address like smb://server/shared_folder").foregroundStyle(.red) }
                }
                #if os(tvOS)
                Section { saveButton }
                #endif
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
            .page(server == nil ? Text("Add network folder") : Text("Network folder"), icon: "externaldrive.connected.to.line.below.fill")
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { saveButton }
            }
            #endif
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

/// The rows of a folder of a share or of the device: subfolders open inside, videos play as a playlist.
struct FolderList<Child: View>: View {
    let title: Text
    let icon: String
    var detail: Text?
    let id: AnyHashable
    /// The lists (.m3u) are shown too.
    var showsLists = false
    let load: () async throws -> [FileEntry]
    let child: (FileEntry) -> Child
    /// The tapped row and all the files of the folder.
    let play: (FileEntry, [FileEntry]) -> Void
    @State var entries: [FileEntry]?
    @State var error: String?

    private var sorted: [FileEntry] {
        FileBrowserLogic.visibleEntries(entries ?? []).filter { $0.isDirectory || $0.isVideo || (showsLists && $0.isPlaylist) }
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
                    NavigationLink {
                        child(entry)
                    } label: {
                        Label(entry.name, systemImage: "folder")
                    }
                } else {
                    Button {
                        play(entry, entries ?? [])
                    } label: {
                        HStack {
                            Label(entry.name, systemImage: entry.isPlaylist ? "list.and.film" : "film")
                            Spacer()
                            Text(FileBrowserLogic.formatSize(entry.size, units: FileBrowserLogic.sizeUnits))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let entries, sorted.isEmpty {
                Text("No videos here").foregroundStyle(.secondary)
            }
        }
        .page(title, icon: icon, detail: detail)
        .task(id: id) {
            entries = nil
            error = nil
            do {
                entries = try await load()
            } catch {
                self.error = String(localized: "Could not open") + ": \(error.localizedDescription)"
            }
        }
    }
}

/// Folder browser for an SMB share; its videos open as a playlist.
private struct SmbBrowseView: View {
    let server: SmbServer
    let address: SmbAddress
    let player: Player

    private func child(_ name: String) -> SmbAddress {
        SmbAddress(host: address.host, port: address.port, share: address.share, path: SmbLogic.childPath(address.path, name))
    }

    var body: some View {
        FolderList(title: Text(verbatim: address.path.split(separator: "/").last.map(String.init) ?? server.name),
                   icon: "externaldrive.connected.to.line.below.fill", detail: Text(verbatim: SmbLogic.format(address)), id: address) {
            try await SmbBrowser.list(address, server: server).map { FileEntry(name: $0.name, path: $0.name, isDirectory: $0.isDirectory, size: $0.size) }
        } child: { entry in
            SmbBrowseView(server: server, address: child(entry.name), player: player)
        } play: { entry, all in
            play(entry, all)
        }
    }

    /// The videos of the folder are the playlist, with the subtitles next to them.
    private func play(_ entry: FileEntry, _ all: [FileEntry]) {
        let videos = FileBrowserLogic.visibleEntries(all).filter(\.isVideo)
        let names = all.map(\.name)
        let items = videos.compactMap { video in
            child(video.name).url.map { link in
                let base = (video.name as NSString).deletingPathExtension
                // The middle of the name is the name of the track: movie.ru.srt is "ru"
                let subtitles = SmbLogic.subtitlesFor(videoName: video.name, fileNames: names).compactMap { file in
                    child(file).url.map { Playlist.Subtitles(name: SmbLogic.subtitleTag(file, base: base), url: $0.absoluteString) }
                }
                return Playlist.Item(url: link.absoluteString, title: base, subtitles: subtitles)
            }
        }
        player.open(Playlist(items: items, start: videos.firstIndex { $0.name == entry.name } ?? 0))
    }
}

/// Folder browser for a DLNA server; videos play with the server's http links.
private struct DlnaBrowseView: View {
    let server: DlnaServer
    let objectId: String
    let title: String
    let player: Player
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
                        DlnaBrowseView(server: server, objectId: entry.id, title: entry.title, player: player)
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
        .page(Text(verbatim: title), icon: "server.rack", detail: Text(verbatim: server.name))
        .task(id: objectId) {
            entries = nil
            failed = false
            if let result = await DlnaClient.browse(server, objectId: objectId) {
                entries = result.filter { $0.isContainer || $0.url.map(Playlist.isWeb) == true }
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
                subtitles: video.subtitleUrls.map { url in
                    Playlist.Subtitles(name: URL(string: url)?.lastPathComponent ?? "", url: url)
                }
            )
        }
        let playlist = Playlist(items: items, start: index)
        player.open(playlist)
    }
}

#if os(iOS)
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
#else
/// A wide card of "Continue watching": the poster with the progress over it, the name below.
private struct HistoryCard: View {
    let entry: HistoryEntry
    let poster: String?

    var body: some View {
        let left = entry.duration - (entry.positions[entry.file] ?? 0)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(white: 0.3), Color(white: 0.14)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let poster = poster.flatMap(URL.init(string:)) {
                Color.clear.overlay { AsyncImage(url: poster) { $0.resizable().scaledToFill() } placeholder: { Color.clear } }
            } else {
                Image(systemName: "play.rectangle.fill").font(.system(size: 72)).foregroundStyle(.white.opacity(0.25)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                if entry.progress > 0, left > 60 {
                    Text("\(Duration.seconds(left).formatted(.units(allowed: [.hours, .minutes], width: .narrow))) left").font(.system(size: 23, weight: .semibold)).foregroundStyle(.white)
                }
                Capsule().fill(.white.opacity(0.3)).frame(height: 6)
                    .overlay(alignment: .leading) { GeometryReader { Capsule().fill(.white).frame(width: $0.size.width * entry.progress) } }
            }
            .padding(20)
        }
        .frame(width: 413, height: 232)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .hoverEffect(.highlight)
        Text(entry.title).font(.system(size: 27, weight: .medium)).lineLimit(1).frame(width: 413, alignment: .leading)
    }
}
#endif
