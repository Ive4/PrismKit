#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
NODE_DIR="$ROOT_DIR/clients/prism-node"
DIST_DIR="$NODE_DIR/dist"

resolve_go() {
  if command -v go >/dev/null 2>&1; then
    command -v go
    return 0
  fi
  for candidate in \
    "$HOME"/.local/share/mise/installs/go/*/bin/go \
    /opt/homebrew/bin/go \
    /usr/local/go/bin/go; do
    if [ -x "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

GO_BIN="$(resolve_go)" || {
  echo "error: go binary not found in PATH or standard install locations" >&2
  exit 1
}

echo "Using Go: $GO_BIN ($("$GO_BIN" version))"

mkdir -p "$DIST_DIR"
rm -f "$DIST_DIR"/prism-node-* "$DIST_DIR"/SHA256SUMS.txt

targets=(
  "darwin arm64 prism-node-darwin-arm64"
  "darwin amd64 prism-node-darwin-amd64"
  "windows amd64 prism-node-windows-amd64.exe"
  "linux amd64 prism-node-linux-amd64"
  "linux arm64 prism-node-linux-arm64"
)

(
  cd "$NODE_DIR"
  for entry in "${targets[@]}"; do
    read -r goos goarch outname <<<"$entry"
    echo "Building $outname ($goos/$goarch)..."
    CGO_ENABLED=0 GOOS="$goos" GOARCH="$goarch" \
      "$GO_BIN" build -trimpath -ldflags="-s -w" \
      -o "$DIST_DIR/$outname" ./cmd/prism-node
  done
)

(
  cd "$DIST_DIR"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum prism-node-* > SHA256SUMS.txt
  else
    shasum -a 256 prism-node-* > SHA256SUMS.txt
  fi
)

echo "Built artifacts in $DIST_DIR:"
ls -lh "$DIST_DIR"
cat "$DIST_DIR/SHA256SUMS.txt"
