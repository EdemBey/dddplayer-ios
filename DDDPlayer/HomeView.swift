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
    #if os(iOS)
    @State private var isPickingFile = false
    #endif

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
        #endif
        .fullScreenCover(item: Binding(get: { player.session }, set: { if $0 == nil { player.close() } })) { _ in
            PlayerView(player: player, engine: player.engine)
        }
        .alert(player.failure ?? "", isPresented: Binding(
            get: { player.session == nil && player.failure != nil }, set: { if !$0 { player.clearFailure() } }
        )) {}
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
                if !player.history.isEmpty {
                    Section("Continue watching") {
                        ForEach(player.history) { entry in
                            Button { player.open(entry.source, title: entry.title) } label: { HistoryRow(entry: entry) }
                                .contextMenu {
                                    Button("Remove", systemImage: "trash", role: .destructive) { player.forget(entry) }
                                }
                        }
                    }
                }
            }
            .navigationTitle("DDD Player")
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
}

private struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.title).lineLimit(2).foregroundStyle(.primary)
            ProgressView(value: entry.progress).tint(.red)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
