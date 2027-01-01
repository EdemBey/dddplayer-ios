import Foundation

/// Open source components used by the app ("Application → Licenses").
enum OpenSourceLicenses {
    struct Component {
        let name: String
        let license: String
        let url: String
        var parts: String?
    }

    static let components: [Component] = [
        Component(name: "DDD Video Player", license: "GPL-3.0", url: "https://github.com/usmanec/dddplayer"),
        Component(name: "AetherEngine", license: "LGPL-3.0", url: "https://github.com/superuser404notfound/AetherEngine",
                  parts: "Playback engine, AetherEngineSMB"),
        Component(name: "FFmpeg", license: "LGPL-2.1-or-later", url: "https://ffmpeg.org",
                  parts: "libavcodec, libavformat, libavutil, libswresample, libswscale, libavfilter"),
        Component(name: "dav1d", license: "BSD-2-Clause", url: "https://code.videolan.org/videolan/dav1d", parts: "AV1 decoder"),
        Component(name: "libdovi (dovi_tool)", license: "MIT", url: "https://github.com/quietvoid/dovi_tool",
                  parts: "Dolby Vision RPU tooling"),
        Component(name: "SMBClient", license: "MIT", url: "https://github.com/kishikawakatsumi/SMBClient", parts: "SMB2/3 client"),
        Component(name: "libtorrent", license: "BSD-3-Clause", url: "https://www.libtorrent.org",
                  parts: "BitTorrent engine (Torrent package)"),
        Component(name: "Boost", license: "BSL-1.0", url: "https://www.boost.org", parts: "Asio and others (libtorrent)"),
        Component(name: "OpenSSL", license: "Apache-2.0", url: "https://www.openssl.org", parts: "libcrypto, libssl (libtorrent)"),
    ]
}
