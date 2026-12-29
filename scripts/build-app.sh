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

BUILD_EXTRA_FLAGS=()
if [[ "$CONFIGURATION" == "release" ]]; then
    BUILD_EXTRA_FLAGS=(-Xlinker -dead_strip)
fi

cd "$ROOT"
# macOS 自带的 bash 3.2 里，空数组配 set -u 会报错，所以写成 ${A[@]+"${A[@]}"}
swift build -c "$CONFIGURATION" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} ${BUILD_EXTRA_FLAGS[@]+"${BUILD_EXTRA_FLAGS[@]}"}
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
    local linker_flags=(-Xlinker -dead_strip)
    if [[ "$CONFIGURATION" == "debug" ]]; then
        opt_flag="-Onone"
        linker_flags=()
    fi
    xcrun swiftc -parse-as-library -application-extension "$opt_flag" \
        -module-name PrismKitFinderSync \
        -target "${arch}-apple-macos14.0" \
        -sdk "$SDK_PATH" \
        -framework AppKit -framework FinderSync -framework Foundation \
        ${linker_flags[@]+"${linker_flags[@]}"} \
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

if [[ "$CONFIGURATION" == "release" ]]; then
    strip -x "$APP/Contents/MacOS/PrismKit"
    strip -x "$EXT_APP/Contents/MacOS/PrismKitFinderSync"
fi

# 可选编译并内嵌 Go 版 PrismNode 核心程序（prism-node / prism-node-ui）到 Contents/Helpers/
GO_BIN=""
if command -v go >/dev/null 2>&1; then
    GO_BIN="$(command -v go)"
else
    for candidate in /opt/homebrew/bin/go /usr/local/go/bin/go /usr/local/bin/go "$HOME/.local/share/mise/shims/go"; do
        if [[ -x "$candidate" ]]; then
            GO_BIN="$candidate"
            break
        fi
    done
fi

BUNDLED_HELPERS=()
if [[ -n "$GO_BIN" && -d "$ROOT/clients/prism-node" ]]; then
    HELPERS_DIR="$APP/Contents/Helpers"
    mkdir -p "$HELPERS_DIR"

    map_go_arch() {
        case "$1" in
            arm64|aarch64) echo "arm64" ;;
            x86_64|amd64) echo "amd64" ;;
            *) echo "$1" ;;
        esac
    }

    build_go_binary() {
        local workdir="$1"
        local pkg="$2"
        local out="$3"
        local cgo="${4:-0}"
        if [[ "${UNIVERSAL:-}" == "1" ]]; then
            local arm_tmp="$ROOT/.build/$(basename "$out")-arm64"
            local x86_tmp="$ROOT/.build/$(basename "$out")-amd64"
            if [[ "$cgo" == "1" ]]; then
                (cd "$workdir" && CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 CGO_CFLAGS="-arch arm64" CGO_LDFLAGS="-arch arm64" "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$arm_tmp" "$pkg")
                (cd "$workdir" && CGO_ENABLED=1 GOOS=darwin GOARCH=amd64 CGO_CFLAGS="-arch x86_64" CGO_LDFLAGS="-arch x86_64" "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$x86_tmp" "$pkg")
            else
                (cd "$workdir" && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$arm_tmp" "$pkg")
                (cd "$workdir" && CGO_ENABLED=0 GOOS=darwin GOARCH=amd64 "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$x86_tmp" "$pkg")
            fi
            lipo -create "$arm_tmp" "$x86_tmp" -output "$out"
            rm -f "$arm_tmp" "$x86_tmp"
        else
            local host_goarch
            host_goarch="$(map_go_arch "$(uname -m)")"
            (cd "$workdir" && CGO_ENABLED="$cgo" GOOS=darwin GOARCH="$host_goarch" "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$out" "$pkg")
        fi
    }

    NODE_HELPER="$HELPERS_DIR/prism-node"
    echo "正在编译内嵌核心服务 prism-node ($GO_BIN)..."
    build_go_binary "$ROOT/clients/prism-node" "./cmd/prism-node" "$NODE_HELPER" 0
    BUNDLED_HELPERS+=("$NODE_HELPER")

    # 若存在 prism-node-ui 模块且当前 Go >= 1.27，则一并编译并内嵌桌面工作台（Gio 在 macOS 需 CGO_ENABLED=1）
    UI_DIR="$ROOT/clients/prism-node/ui"
    if [[ -f "$UI_DIR/go.mod" ]]; then
        GO_VER_STR="$("$GO_BIN" env GOVERSION 2>/dev/null || true)"
        GO_VER_OK="$(GO_VER_STR="$GO_VER_STR" python3 - <<'PY' 2>/dev/null || echo 0
import os, re
m = re.match(r'^go(\d+)\.(\d+)', os.environ.get('GO_VER_STR', ''))
if m and (int(m.group(1)), int(m.group(2))) >= (1, 27):
    print(1)
else:
    print(0)
PY
)"
        if [[ "$GO_VER_OK" == "1" ]]; then
            UI_PKG="."
            if [[ -d "$UI_DIR/cmd/prism-node-ui" ]]; then
                UI_PKG="./cmd/prism-node-ui"
            fi
            UI_HELPER="$HELPERS_DIR/prism-node-ui"
            echo "正在编译内嵌桌面工作台 prism-node-ui ($GO_VER_STR)..."
            if build_go_binary "$UI_DIR" "$UI_PKG" "$UI_HELPER" 1; then
                BUNDLED_HELPERS+=("$UI_HELPER")
            else
                echo "警告：prism-node-ui 编译失败，已跳过内嵌工作台（不影响 prism-node 核心服务与主程序打包）。" >&2
                rm -f "$UI_HELPER"
            fi
        else
            echo "提示：检测到 Go 版本为 ${GO_VER_STR:-未知}（prism-node-ui 需要 Go 1.27+），已跳过内嵌桌面工作台。" >&2
        fi
    fi
else
    echo "警告：未检测到 Go 工具链，跳过编译内嵌 Helpers（prism-node / prism-node-ui）。AI 会话核心功能需安装 Go 后重新打包。" >&2
fi

IDENTITIES="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
if [[ -f "$KEYCHAIN" ]] && grep -qF "$IDENTITY" <<< "$IDENTITIES"; then
    security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
    # Inside-Out 逐层签名：Helpers -> PlugIns -> 主 .app
    for helper in ${BUNDLED_HELPERS[@]+"${BUNDLED_HELPERS[@]}"}; do
        codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none "$helper"
    done
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none --entitlements "$EXT_ENT" "$EXT_APP"
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none "$APP"
else
    echo "警告：没有找到开发证书，改用临时签名。这样每次重新编译后都要重新授权。" >&2
    echo "      运行一次 scripts/dev-cert.sh 可以解决。" >&2
    for helper in ${BUNDLED_HELPERS[@]+"${BUNDLED_HELPERS[@]}"}; do
        codesign --force --sign - "$helper"
    done
    codesign --force --sign - --entitlements "$EXT_ENT" "$EXT_APP"
    codesign --force --sign - "$APP"
fi
for helper in ${BUNDLED_HELPERS[@]+"${BUNDLED_HELPERS[@]}"}; do
    codesign --verify --strict "$helper"
done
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
