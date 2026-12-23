#!/bin/bash
# SPDX-License-Identifier: MIT
#
# 编译并打包成 build/PrismKit.app，用开发证书签名（先运行一次 scripts/dev-cert.sh）。
#
# 用法：
#   scripts/build-app.sh            编译打包
#   scripts/build-app.sh --install  编译打包，装到“应用程序”文件夹并启动
#   UNIVERSAL=1 scripts/build-app.sh  同时编译 Apple Silicon 和 Intel 版本，合成一个程序（发布用，见 release.sh）

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-release}"
APP_NAME="PrismKit"
APP="$ROOT/build/$APP_NAME.app"
INSTALLED="/Applications/$APP_NAME.app"
# 证书名和钥匙串沿用改名前（Win顺）的：换一张证书签名就变了，所有人都要重新授权
IDENTITY="WinShun Development"
KEYCHAIN="$HOME/Library/Keychains/winshun-dev.keychain-db"
KEYCHAIN_PASSWORD="winshun-dev"

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-}" == "1" ]]; then
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

cd "$ROOT"
# macOS 自带的 bash 3.2 里，空数组配 set -u 会报错，所以写成 ${A[@]+"${A[@]}"}
swift build -c "$CONFIGURATION" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c "$CONFIGURATION" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/PrismKit" "$APP/Contents/MacOS/PrismKit"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
FEED_URL="${PRISMKIT_UPDATE_FEED_URL:-${MACSHUN_UPDATE_FEED_URL:-}}"
if [[ -n "$FEED_URL" ]]; then
    # 写入签名保护的构建配置；只允许 HTTPS 或本机联调 HTTP。
    FEED_URL="$FEED_URL" python3 - <<'PY'
import os, urllib.parse
raw = os.environ['FEED_URL']
assert not any(c.isspace() for c in raw)
u = urllib.parse.urlsplit(raw)
assert not u.username and not u.password and u.hostname
assert u.scheme == 'https' or (u.scheme == 'http' and u.hostname in ('localhost', '127.0.0.1', '::1'))
PY
    plutil -replace PrismKitUpdateFeed -string "$FEED_URL" "$APP/Contents/Info.plist"
fi
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"   # 图标由 scripts/make-icon.py 生成
# 界面文字：英文译文和中文（中文就是代码里的原文），见 scripts/check-l10n.py
for lang in en zh-Hans; do
    cp -R "$ROOT/Resources/$lang.lproj" "$APP/Contents/Resources/$lang.lproj"
done

# 编译并内嵌访达右键扩展 (FinderSync Extension)
EXT_SRC="$ROOT/Sources/PrismKitFinderSync/FinderSyncExtension.swift"
EXT_PLIST="$ROOT/Sources/PrismKitFinderSync/Info.plist"
EXT_ENT="$ROOT/Sources/PrismKitFinderSync/Entitlements.plist"
EXT_APP="$APP/Contents/PlugIns/PrismKitFinderSync.appex"
mkdir -p "$EXT_APP/Contents/MacOS" "$EXT_APP/Contents/Resources"
cp "$EXT_PLIST" "$EXT_APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$EXT_APP/Contents/Resources/AppIcon.icns"

SDK_PATH="$(xcrun --show-sdk-path)"
build_finder_ext() {
    local arch="$1"
    local out="$2"
    local opt_flag="-O"
    if [[ "$CONFIGURATION" == "debug" ]]; then
        opt_flag="-Onone"
    fi
    xcrun swiftc -parse-as-library -application-extension "$opt_flag" \
        -module-name PrismKitFinderSync \
        -target "${arch}-apple-macos14.0" \
        -sdk "$SDK_PATH" \
        -framework AppKit -framework FinderSync -framework Foundation \
        -Xlinker -e -Xlinker _NSExtensionMain \
        "$EXT_SRC" -o "$out"
}

if [[ "${UNIVERSAL:-}" == "1" ]]; then
    EXT_ARM="$ROOT/.build/finder-ext-arm64"
    EXT_X86="$ROOT/.build/finder-ext-x86_64"
    build_finder_ext "arm64" "$EXT_ARM"
    build_finder_ext "x86_64" "$EXT_X86"
    lipo -create "$EXT_ARM" "$EXT_X86" -output "$EXT_APP/Contents/MacOS/PrismKitFinderSync"
    rm -f "$EXT_ARM" "$EXT_X86"
else
    build_finder_ext "$(uname -m)" "$EXT_APP/Contents/MacOS/PrismKitFinderSync"
fi

# 可选随包内嵌 prism-ai Rust Sidecar（无 Rust/Cargo 环境自动跳过，确保纯 swift build 正常通过）
AI_SIDECAR_SRC="${PRISMKIT_AI_SIDECAR:-$ROOT/../prism-ai/target/release/prism-ai}"
AI_HELPER_DST=""
if [[ -f "$AI_SIDECAR_SRC" && -x "$AI_SIDECAR_SRC" ]]; then
    mkdir -p "$APP/Contents/Helpers"
    AI_HELPER_DST="$APP/Contents/Helpers/prism-ai"
    cp "$AI_SIDECAR_SRC" "$AI_HELPER_DST"
    chmod 755 "$AI_HELPER_DST"
    echo "已内嵌 AI Sidecar：$AI_HELPER_DST"
fi

IDENTITIES="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
if [[ -f "$KEYCHAIN" ]] && grep -qF "$IDENTITY" <<< "$IDENTITIES"; then
    security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
    # Inside-Out 逐层签名：Helpers -> PlugIns -> 主 .app
    if [[ -n "$AI_HELPER_DST" ]]; then
        codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none --options runtime "$AI_HELPER_DST"
    fi
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none --entitlements "$EXT_ENT" "$EXT_APP"
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none "$APP"
else
    echo "警告：没有找到开发证书，改用临时签名。这样每次重新编译后都要重新授权。" >&2
    echo "      运行一次 scripts/dev-cert.sh 可以解决。" >&2
    if [[ -n "$AI_HELPER_DST" ]]; then
        codesign --force --sign - "$AI_HELPER_DST"
    fi
    codesign --force --sign - --entitlements "$EXT_ENT" "$EXT_APP"
    codesign --force --sign - "$APP"
fi
if [[ -n "$AI_HELPER_DST" ]]; then
    codesign --verify --strict "$AI_HELPER_DST"
fi
codesign --verify --strict "$EXT_APP"
codesign --verify --strict "$APP"
echo "已生成：$APP"

if [[ "${1:-}" == "--install" ]]; then
    # 改名前的进程叫 MacShun / WinShun、装在 Mac顺.app / Win顺.app，一并退出、删掉
    for process in PrismKitFinderSync PrismKit MacShun WinShun; do
        if pgrep -x "$process" >/dev/null; then
            # 程序收到终止信号后会正常退出，把系统状态恢复原样
            pkill -TERM -x "$process" || true
            sleep 1
        fi
    done
    rm -rf "$INSTALLED" "/Applications/Mac顺.app" "/Applications/Win顺.app"
    ditto "$APP" "$INSTALLED"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED" >/dev/null 2>&1 || true
    /System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
    pluginkit -a "$INSTALLED/Contents/PlugIns/PrismKitFinderSync.appex" >/dev/null 2>&1 || true
    pluginkit -e use -i "io.github.lingcore.winshun.FinderSync" >/dev/null 2>&1 || true
    open "$INSTALLED"
    echo "已安装并启动：$INSTALLED"
fi
