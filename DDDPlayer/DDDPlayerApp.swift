import SwiftUI
import Torrent

@main
struct DDDPlayerApp: App {
    @StateObject private var player = Player()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Settings.register()
        _ = LocalServer.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            HomeView(player: player)
                .preferredColorScheme(.dark)
                .onOpenURL { player.open(url: $0) }
                #if DEBUG
                // simctl launch <device> io.github.edembey.dddplayer -open <link>
                .task { if let link = UserDefaults.standard.string(forKey: "open"), let url = URL(string: link) { url.scheme == "ddd" ? player.open(url: url) : player.open(link: link) } }
                #endif
        }
        .onChange(of: scenePhase) { previous, phase in
            if phase == .background { player.savePosition() }
            if previous == .background { Torrent.reopenNetwork() }
        }
    }
}
