#!/bin/bash
# SPDX-License-Identifier: MIT
#
# 真机自测：PrismKit 自己模拟按键，经过事件拦截后检查效果。
# 需要先授权（辅助功能、输入监控），并先运行 scripts/build-app.sh。
# 运行期间约一分钟，不要操作键盘和鼠标。会弹出测试窗口、打开 Finder 和聚焦搜索，并切换一次程序。

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/PrismKit.app"
LOG="$(mktemp -t prismkit-selftest)"

WAS_RUNNING=0
if pgrep -x PrismKit >/dev/null; then
    WAS_RUNNING=1
    pkill -TERM -x PrismKit || true
    sleep 1
fi

# scripts/selftest.sh search 只测文件搜索
ARG="--self-test"
[[ "${1:-}" == "keyboard" ]] && ARG="--self-test-keyboard"
[[ "${1:-}" == "terminal" ]] && ARG="--self-test-terminal"
[[ "${1:-}" == "composition" ]] && ARG="--self-test-composition"
[[ "${1:-}" == "search" ]] && ARG="--self-test-search"
[[ "${1:-}" == "system-search" ]] && ARG="--self-test-system-search"
ARCH_ARGS=()
TEST_ARCH="${PRISMKIT_TEST_ARCH:-${MACSHUN_TEST_ARCH:-}}"
[[ -n "$TEST_ARCH" ]] && ARCH_ARGS=(--arch "$TEST_ARCH")
open -n -W ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --stdout "$LOG" --stderr "$LOG" "$APP" --args "$ARG" || true
cat "$LOG"

if [[ $WAS_RUNNING == 1 ]]; then
    open "$APP"
fi

grep -q "失败 0 项" "$LOG"
