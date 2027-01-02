import SwiftUI

/// The torrents of the user's TorBox account: the ready ones open to their files.
struct TorBoxLibraryView: View {
    let player: Player
    @State private var torrents: [TorBox.Torrent]?
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if torrents == nil && error == nil {
                HStack {
                    ProgressView()
                    Text("Loading…").foregroundStyle(.secondary)
                }
            }
            Button("Refresh list", systemImage: "arrow.clockwise") { Task { await load() } }
            ForEach(torrents ?? [], id: \.id) { torrent in
                if torrent.isReady, !torrent.videos.isEmpty {
                    NavigationLink { TorBoxFilesView(torrent: torrent, player: player) } label: { TorBoxRow(torrent: torrent) }
                } else {
                    TorBoxRow(torrent: torrent)
                }
            }
            if let torrents, torrents.isEmpty {
                Text("No torrents in your TorBox account").foregroundStyle(.secondary)
            }
        }
        .page(Text(verbatim: "TorBox"), icon: "icloud.fill")
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            torrents = try await TorBox.torrents()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct TorBoxRow: View {
    let torrent: TorBox.Torrent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(torrent.name).lineLimit(2)
            if torrent.isReady {
                Text("\(torrent.videos.count) videos").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView(value: Double(torrent.percent), total: 100)
                Text("TorBox: downloading \(torrent.percent)%…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The videos of a torrent of the library; they play as a playlist, the last watched one is the start of the torrent.
private struct TorBoxFilesView: View {
    let torrent: TorBox.Torrent
    let player: Player

    var body: some View {
        List(torrent.videos, id: \.id) { video in
            Button { player.open(torBox: torrent, file: video.id) } label: {
                HStack {
                    Label(video.displayName, systemImage: "film")
                    Spacer()
                    Text(FileBrowserLogic.formatSize(video.size, units: FileBrowserLogic.sizeUnits)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .page(Text(verbatim: torrent.name), icon: "icloud.fill")
    }
}
