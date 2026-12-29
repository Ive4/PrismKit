#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
NODE_DIR="$ROOT_DIR/clients/prism-node"
UI_DIR="$NODE_DIR/ui"
DIST_DIR="$NODE_DIR/dist"

resolve_go() {
  local cmd_go=""
  if command -v go >/dev/null 2>&1; then
    cmd_go="$(command -v go)"
    if "$cmd_go" version >/dev/null 2>&1; then
      echo "$cmd_go"
      return 0
    fi
  fi
  local mise_data="${MISE_DATA_DIR:-}"
  if [ -n "$mise_data" ] && command -v cygpath >/dev/null 2>&1; then
    mise_data="$(cygpath -u "$mise_data")"
  fi
  local shim_root=""
  if [ -n "$cmd_go" ]; then
    shim_root="$(cd "$(dirname "$cmd_go")/.." 2>/dev/null && pwd || true)"
  fi
  local win_local="${LOCALAPPDATA:-}"
  if [ -n "$win_local" ] && command -v cygpath >/dev/null 2>&1; then
    win_local="$(cygpath -u "$win_local")"
  fi
  for candidate in \
    "${mise_data:-/nonexistent}"/installs/go/latest/bin/go \
    "${mise_data:-/nonexistent}"/installs/go/latest/bin/go.exe \
    "${mise_data:-/nonexistent}"/installs/go/*/bin/go \
    "${mise_data:-/nonexistent}"/installs/go/*/bin/go.exe \
    "${shim_root:-/nonexistent}"/installs/go/latest/bin/go \
    "${shim_root:-/nonexistent}"/installs/go/latest/bin/go.exe \
    "${shim_root:-/nonexistent}"/installs/go/*/bin/go \
    "${shim_root:-/nonexistent}"/installs/go/*/bin/go.exe \
    "$HOME"/.local/share/mise/installs/go/latest/bin/go \
    "$HOME"/.local/share/mise/installs/go/*/bin/go \
    "${win_local:-$HOME/AppData/Local}"/mise/installs/go/latest/bin/go.exe \
    "${win_local:-$HOME/AppData/Local}"/mise/installs/go/*/bin/go.exe \
    /opt/homebrew/bin/go \
    /usr/local/go/bin/go \
    "/c/Program Files/Go/bin/go.exe"; do
    if [ -x "$candidate" ] && "$candidate" version >/dev/null 2>&1; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

GO_BIN="$(resolve_go)" || {
  echo "error: go binary not found" >&2
  exit 1
}

INCLUDE_MACOS=0
for arg in "$@"; do
  case "$arg" in
    --include-macos) INCLUDE_MACOS=1 ;;
    *)
      echo "usage: $0 [--include-macos]" >&2
      exit 2
      ;;
  esac
done

mkdir -p "$DIST_DIR"
rm -f "$DIST_DIR"/prism-node-ui-* "$DIST_DIR"/UI-SHA256SUMS.txt

echo "Using Go: $GO_BIN ($("$GO_BIN" version))"

# 1. Windows amd64 (100% pure Go, CGO_ENABLED=0, GUI subsystem without console)
echo "Building prism-node-ui-windows-amd64.exe (windows/amd64, pure Go)..."
(
  cd "$UI_DIR"
  CGO_ENABLED=0 GOOS=windows GOARCH=amd64 \
    "$GO_BIN" build -trimpath -ldflags="-s -w -H windowsgui" \
    -o "$DIST_DIR/prism-node-ui-windows-amd64.exe" .
)

# 2. Optional macOS build (macOS uses integrated PrismKit.app by default)
if [ "$INCLUDE_MACOS" = "1" ] && [ "$(uname -s)" = "Darwin" ]; then
  ARCH="$(uname -m)"
  OUT_MAC="prism-node-ui-darwin-arm64"
  if [ "$ARCH" = "x86_64" ]; then
    OUT_MAC="prism-node-ui-darwin-amd64"
  fi
  echo "Building $OUT_MAC (darwin/$ARCH)..."
  (
    cd "$UI_DIR"
    CGO_ENABLED=1 "$GO_BIN" build -trimpath -ldflags="-s -w" \
      -o "$DIST_DIR/$OUT_MAC" .
  )
fi

resolve_docker() {
  if command -v docker >/dev/null 2>&1; then
    command -v docker
    return 0
  fi
  for candidate in \
    "$HOME/.kiri/bin/docker" \
    /usr/local/bin/docker \
    /opt/homebrew/bin/docker; do
    if [ -x "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

# 3. Linux amd64 (native on Linux, or via Docker on macOS)
if [ "$(uname -s)" = "Linux" ]; then
  echo "Building prism-node-ui-linux-amd64 (linux/amd64, native)..."
  (
    cd "$UI_DIR"
    CGO_ENABLED=1 GOOS=linux GOARCH=amd64 \
      "$GO_BIN" build -trimpath -ldflags="-s -w" \
      -o "$DIST_DIR/prism-node-ui-linux-amd64" .
  )
elif DOCKER_BIN="$(resolve_docker)"; then
  DOCKER_IMAGE="${PRISM_GO_DOCKER_IMAGE:-golang:1.27-bookworm}"
  if ! "$DOCKER_BIN" image inspect "$DOCKER_IMAGE" >/dev/null 2>&1; then
    echo "Pulling $DOCKER_IMAGE..."
    if ! "$DOCKER_BIN" pull --platform linux/amd64 "$DOCKER_IMAGE"; then
      for fallback in golang:bookworm golang:latest; do
        echo "Falling back to $fallback..."
        if "$DOCKER_BIN" pull --platform linux/amd64 "$fallback"; then
          DOCKER_IMAGE="$fallback"
          break
        fi
      done
    fi
  fi
  GOMODCACHE_DIR="$("$GO_BIN" env GOMODCACHE 2>/dev/null || true)"
  MOD_MOUNT_ARGS=()
  if [ -n "$GOMODCACHE_DIR" ] && [ -d "$GOMODCACHE_DIR" ]; then
    MOD_MOUNT_ARGS=(-v "$GOMODCACHE_DIR:/go/pkg/mod")
  fi
  echo "Building prism-node-ui-linux-amd64 (linux/amd64 via Docker $DOCKER_IMAGE)..."
  "$DOCKER_BIN" run --rm --platform linux/amd64 \
    -v "$NODE_DIR:/src" \
    "${MOD_MOUNT_ARGS[@]}" \
    -w /src/ui \
    -e CGO_ENABLED=1 \
    -e PATH="/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    "$DOCKER_IMAGE" \
    bash -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends libwayland-dev libx11-dev libx11-xcb-dev libxkbcommon-dev libxkbcommon-x11-dev libegl1-mesa-dev libgles2-mesa-dev libxcursor-dev libxfixes-dev libvulkan-dev pkg-config >/dev/null && /usr/local/go/bin/go build -trimpath -ldflags="-s -w" -o /src/dist/prism-node-ui-linux-amd64 .'
else
  echo "warning: skipping linux/amd64 GUI build (no Linux host or docker available)" >&2
fi

(
  cd "$DIST_DIR"
  shopt -s nullglob
  ui_files=(prism-node-ui-*)
  if [ "${#ui_files[@]}" -gt 0 ]; then
    if command -v sha256sum >/dev/null 2>&1; then
      sha256sum "${ui_files[@]}" > UI-SHA256SUMS.txt
    else
      shasum -a 256 "${ui_files[@]}" > UI-SHA256SUMS.txt
    fi
  fi
)

echo "Built GUI artifacts in $DIST_DIR:"
ls -lh "$DIST_DIR"/prism-node-ui-* 2>/dev/null || true
cat "$DIST_DIR/UI-SHA256SUMS.txt" 2>/dev/null || true
