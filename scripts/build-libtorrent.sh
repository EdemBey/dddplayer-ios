#!/bin/bash
# Builds Torrent/libtorrent.xcframework (static, arm64) for iOS, tvOS, their simulators and macOS (for `swift test`).
# PLATFORMS="ios tvos" builds only these (the release IPAs need no more).
# Same libtorrent commit and patch as the Android player (EdemBey/libtorrent4j, branch dddplayer-seek): CTorrent needs the patch,
# a stock libtorrent would take its start block for a deadline. OpenSSL is the one Torrent/Package.swift links.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
LT_COMMIT=a01469c8d1f88dd83bed458ffccffab2727b9d2a
BOOST_SHA=9de758db755e8330a01d995b0a24d09798048400ac25c03fc5ea9be364b13c93
SSL=https://github.com/mpvkit/openssl-build/releases/download/3.3.5
JOBS=${JOBS:-3} # per platform; all platforms build at once
PLATFORMS=${PLATFORMS:-ios ios-sim tvos tvos-sim macos}

mkdir -p build && cd build
[ -f boost.tar.gz ] || curl -fL -o boost.tar.gz https://archives.boost.io/release/1.89.0/source/boost_1_89_0.tar.gz
echo "$BOOST_SHA  boost.tar.gz" | shasum -a 256 -c -
[ -d boost_1_89_0/boost ] || tar xzf boost.tar.gz boost_1_89_0/boost
patch=$(shasum -a 256 < "$ROOT/patches/libtorrent-seek.patch")
if [ "$patch" != "$(cat libtorrent/.patch 2>/dev/null)" ]; then
  rm -rf libtorrent.tmp
  git clone -q https://github.com/arvidn/libtorrent.git libtorrent.tmp
  git -C libtorrent.tmp checkout -q "$LT_COMMIT"
  git -C libtorrent.tmp submodule update -q --init deps/try_signal deps/asio-gnutls
  git -C libtorrent.tmp apply "$ROOT/patches/libtorrent-seek.patch"
  echo "$patch" > libtorrent.tmp/.patch
  rm -rf libtorrent
  mv libtorrent.tmp libtorrent
fi
for l in Libssl:ff5ffd43d015d7285fd37e4a3145b25cbd8d2842740bd629a711c299a20e226a Libcrypto:593283be2a90f7fd66f6e6ed331b2f099cf403e0926fe3b4ac09a7062b793965; do
  n=${l%%:*}
  [ -f $n.zip ] || curl -fsSL -o $n.zip "$SSL/$n.xcframework.zip"
  echo "${l##*:}  $n.zip" | shasum -a 256 -c -
  [ -d $n.xcframework ] || unzip -q $n.zip
done

build() { # name, sdk, CMake system, minimum OS, OpenSSL slice
  local fw=$ROOT/build slice=$5
  local ssl=$fw/Libssl.xcframework/$slice/Libssl.framework crypto=$fw/Libcrypto.xcframework/$slice/Libcrypto.framework
  cmake -S libtorrent -B "lt-$1" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME="$3" \
    -DCMAKE_OSX_SYSROOT="$2" -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$4" \
    -DCMAKE_CXX_STANDARD=17 -DCMAKE_CXX_FLAGS="-fvisibility=hidden -ffile-prefix-map=$ROOT=." -DBUILD_SHARED_LIBS=OFF -Ddeprecated-functions=OFF \
    -Dpython-bindings=OFF -DBoost_INCLUDE_DIR="$fw/boost_1_89_0" -DBOOST_ROOT="$fw/boost_1_89_0" -DBoost_NO_BOOST_CMAKE=ON \
    -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON -DOPENSSL_INCLUDE_DIR="$ssl/Headers" \
    -DOPENSSL_SSL_LIBRARY="$ssl/Libssl" -DOPENSSL_CRYPTO_LIBRARY="$crypto/Libcrypto" > "lt-$1.log" 2>&1
  cmake --build "lt-$1" -j "$JOBS" --target torrent-rasterbar >> "lt-$1.log" 2>&1
}
pids=()
for n in $PLATFORMS; do
  case $n in
    ios) build ios iphoneos iOS 16.0 ios-arm64 & ;;
    ios-sim) build ios-sim iphonesimulator iOS 16.0 ios-arm64_x86_64-simulator & ;;
    tvos) build tvos appletvos tvOS 16.0 tvos-arm64_arm64e & ;;
    tvos-sim) build tvos-sim appletvsimulator tvOS 16.0 tvos-arm64_x86_64-simulator & ;;
    macos) build macos macosx Darwin 13.0 macos-arm64_x86_64 & ;;
    *) echo "unknown platform $n" >&2; exit 1 ;;
  esac
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || { echo "failed, see build/lt-*.log" >&2; exit 1; }; done

args=()
for n in $PLATFORMS; do
  libs=$(find "lt-$n" -name '*.a')
  mkdir -p "out/$n" && xcrun libtool -static -o "out/$n/libtorrent.a" $libs 2>/dev/null
  args+=(-library "out/$n/libtorrent.a")
done
rm -rf "$ROOT/Torrent/libtorrent.xcframework"
xcodebuild -create-xcframework "${args[@]}" -output "$ROOT/Torrent/libtorrent.xcframework"
mkdir -p "$ROOT/Torrent/include"
ln -sfn "$ROOT/build/libtorrent/include/libtorrent" "$ROOT/Torrent/include/libtorrent"
ln -sfn "$ROOT/build/boost_1_89_0/boost" "$ROOT/Torrent/include/boost"
ln -sfn "$ROOT/build/Libssl.xcframework/macos-arm64_x86_64/Libssl.framework/Headers/openssl" "$ROOT/Torrent/include/openssl"
