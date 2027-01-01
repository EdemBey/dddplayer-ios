// swift-tools-version: 6.1
import PackageDescription

// TORRENT_ABI_VERSION and the rest must be the same as in scripts/build-libtorrent.sh's build
let cxx: [CXXSetting] = [
    .headerSearchPath("../../include"),
    .define("BOOST_ASIO_ENABLE_CANCELIO"), .define("BOOST_ASIO_HAS_STD_CHRONO"), .define("BOOST_ASIO_NO_DEPRECATED"),
    .define("OPENSSL_NO_SSL2"), .define("TORRENT_ABI_VERSION", to: "100"), .define("TORRENT_SSL_PEERS"),
    .define("TORRENT_USE_LIBCRYPTO"), .define("TORRENT_USE_OPENSSL"), .define("TORRENT_USE_RTC", to: "0"),
]
let ssl = "https://github.com/mpvkit/openssl-build/releases/download/3.3.5/"

let package = Package(
    name: "Torrent",
    platforms: [.iOS("17.4"), .tvOS("17.4"), .macOS("14.4")],
    products: [.library(name: "Torrent", targets: ["Torrent"])],
    targets: [
        .target(name: "Torrent", dependencies: ["CTorrent"]),
        .target(
            name: "CTorrent", dependencies: ["libtorrent", "Libssl", "Libcrypto"], cxxSettings: cxx,
            linkerSettings: [.linkedFramework("SystemConfiguration"), .linkedLibrary("c++")]
        ),
        .binaryTarget(name: "libtorrent", path: "libtorrent.xcframework"),
        .binaryTarget(name: "Libssl", url: ssl + "Libssl.xcframework.zip",
                      checksum: "ff5ffd43d015d7285fd37e4a3145b25cbd8d2842740bd629a711c299a20e226a"),
        .binaryTarget(name: "Libcrypto", url: ssl + "Libcrypto.xcframework.zip",
                      checksum: "593283be2a90f7fd66f6e6ed331b2f099cf403e0926fe3b4ac09a7062b793965"),
        .testTarget(name: "TorrentTests", dependencies: ["Torrent"]),
    ],
    cxxLanguageStandard: .cxx17
)
