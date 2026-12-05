#!/bin/bash
# 构建 iOS 用的 libgit2.xcframework（只含 HTTPS，不含 SSH）。只能在装有 Xcode 和 cmake 的 Mac 上运行。
# 【未实际运行过】写这个脚本的环境没有 macOS，第一次运行请准备好排错；结构参考了公有领域的
# light-tech/LibGit2-On-iOS 构建脚本，去掉了 OpenSSL、libssh2、PCRE 三个外部依赖。
#
# 用法：./build-libgit2.sh            产物在 out/libgit2.xcframework
#      LIBGIT2_VERSION=1.9.7 MIN_IOS=27.0 ./build-libgit2.sh
set -euo pipefail

LIBGIT2_VERSION="${LIBGIT2_VERSION:-1.9.7}"   # 1.9.2、1.9.5、1.9.7 都是安全更新，不要用更早的版本
MIN_IOS="${MIN_IOS:-27.0}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
WORK="$ROOT/build"
OUT="$ROOT/out"

command -v cmake >/dev/null || { echo "需要 cmake：brew install cmake"; exit 1; }
command -v xcodebuild >/dev/null || { echo "需要 Xcode 命令行工具"; exit 1; }

mkdir -p "$WORK" "$OUT"
cd "$WORK"
if [ ! -d "libgit2-$LIBGIT2_VERSION" ]; then
  curl -L "https://github.com/libgit2/libgit2/archive/refs/tags/v$LIBGIT2_VERSION.tar.gz" | tar xz
fi

# $1 名称  $2 SDK  $3 架构
build() {
  local name="$1" sdk="$2" archs="$3"
  cmake -S "libgit2-$LIBGIT2_VERSION" -B "b-$name" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$sdk" \
    -DCMAKE_OSX_ARCHITECTURES="$archs" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$WORK/i-$name" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DBUILD_EXAMPLES=OFF \
    -DUSE_SSH=OFF \
    -DUSE_HTTPS=SecureTransport \
    -DREGEX_BACKEND=builtin \
    -DUSE_BUNDLED_ZLIB=ON
  cmake --build "b-$name" --target install -j "$(sysctl -n hw.ncpu)"
  # 让 Swift 能 import Clibgit2
  cp "$ROOT/module.modulemap" "$WORK/i-$name/include/module.modulemap"
}

build device    iphoneos        "arm64"
build simulator iphonesimulator "arm64;x86_64"

rm -rf "$OUT/libgit2.xcframework"
xcodebuild -create-xcframework \
  -library "$WORK/i-device/lib/libgit2.a"    -headers "$WORK/i-device/include" \
  -library "$WORK/i-simulator/lib/libgit2.a" -headers "$WORK/i-simulator/include" \
  -output "$OUT/libgit2.xcframework"

echo "完成：$OUT/libgit2.xcframework"
echo "链接时还需要：Security.framework、CoreFoundation.framework、libiconv.tbd"
