#if os(iOS)
import SwiftUI

/// A folder of the device that the user picked: the bookmark keeps the access after a restart.
struct SavedFolder: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var bookmark: Data
}

enum SavedFolders {
    private static let key = "folders"

    static var list: [SavedFolder] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([SavedFolder].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    /// The same folder is kept once.
    static func put(_ folder: SavedFolder) {
        var all = list.filter { $0.bookmark != folder.bookmark }
        all.append(folder)
        list = all
    }

    static func remove(_ id: String) { list = list.filter { $0.id != id } }

    /// Where the folder is now, with its access on; nil when it is gone.
    @MainActor static func url(of folder: SavedFolder) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, bookmarkDataIsStale: &stale) else { return nil }
        FolderScope.keep(url)
        return url
    }
}

/// The folder is looked for when it is opened: a drive of the network may be slow or away.
struct SavedFolderView: View {
    let folder: SavedFolder
    let player: Player
    @State private var url: URL?
    @State private var isGone = false

    var body: some View {
        if let url {
            LocalFolderView(url: url, player: player)
        } else {
            Group { if isGone { Text("Could not open") } else { ProgressView() } }
                .task {
                    url = SavedFolders.url(of: folder)
                    isGone = url == nil
                }
        }
    }
}

/// A folder of the device: subfolders and lists open inside, videos play as a playlist.
struct LocalFolderView: View {
    let url: URL
    let player: Player

    var body: some View {
        FolderList(title: Text(verbatim: url.lastPathComponent), icon: "folder.fill", id: url, showsLists: true) {
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys).map { file in
                let values = try? file.resourceValues(forKeys: Set(keys))
                return FileEntry(name: file.lastPathComponent, path: file.path, isDirectory: values?.isDirectory ?? false, size: Int64(values?.fileSize ?? 0))
            }
        } child: { entry in
            LocalFolderView(url: url.appending(path: entry.name, directoryHint: .isDirectory), player: player)
        } play: { entry, all in
            if entry.isPlaylist { return player.open(file: url.appending(path: entry.name)) }
            let videos = FileBrowserLogic.visibleEntries(all).filter(\.isVideo)
            let items = videos.map { video in
                Playlist.Item(url: URL(fileURLWithPath: video.path).absoluteString, title: (video.name as NSString).deletingPathExtension)
            }
            player.open(Playlist(items: items, start: videos.firstIndex { $0.name == entry.name } ?? 0))
        }
    }
}
#endif
