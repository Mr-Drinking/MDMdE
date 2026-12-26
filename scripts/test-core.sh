#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Mr. Drinking.
# Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

set -euo pipefail
cd "$(dirname "$0")/../Packages/MarkdownCore"

if [[ $# != 1 || ( $1 != quick && $1 != full ) ]]; then
  echo "用法：$0 quick|full" >&2
  exit 2
fi
export MDMDE_TEST_PROFILE="$1"
# 防止上次重放留下的环境变量让完整验收只跑一个种子。
for name in "${!MDMDE_@}"; do
  case "$name" in
    MDMDE_*_SEED|MDMDE_*_SEQUENCES)
      echo "发现 ${name}。单独重放或调整组数用 swift test，跑整套前请先 unset ${name}。" >&2
      exit 2 ;;
  esac
done

# 并行时SwiftPM末行可能只报Swift Testing的0条。按实际写出的XCTest结果计数。
results="$(mktemp -d)"
trap 'rm -rf "$results"' EXIT
swift test --parallel --xunit-output "$results/core.xml"
count="$(grep -c '<testcase ' "$results/core.xml" || true)"
if [[ ! "$count" -gt 0 ]]; then
  echo "没有找到MarkdownCore的XCTest结果。" >&2
  exit 1
fi
echo "MarkdownCore（$1）：${count}条XCTest执行完毕"
