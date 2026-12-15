#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Mr. Drinking.
# Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
#
# 在 Mac 上的一键检查：核对工具、重跑逻辑包单元测试与预览/语言服务验证。
set -euo pipefail
cd "$(dirname "$0")/.."

need() { command -v "$1" >/dev/null 2>&1 && echo "  有   $1" || { echo "  缺少 $1  →  $2"; MISSING=1; }; }
# 只有个别实验用得到的工具：缺了只提示，不拦下后面的检查
optional() { command -v "$1" >/dev/null 2>&1 && echo "  有   $1" || echo "  没有 $1（可选）→  $2"; }
MISSING=0
echo "检查工具："
need swift      "安装 Xcode"
need xcodebuild "安装 Xcode"
need xcodegen   "brew install xcodegen"
need node       "brew install node"
optional cmake  "brew install cmake（只有实验 04 编译 libgit2 时需要）"
if [ "$MISSING" = 1 ]; then
  echo "先装好缺少的工具再继续。"
  exit 1
fi

echo; echo "1/3 逻辑包单元测试（Packages/MarkdownCore）"
(cd Packages/MarkdownCore && swift test 2>&1 | tail -5)

echo; echo "2/3 预览管线（spikes/02-preview-web）"
(cd spikes/02-preview-web && npm ci --silent && node build.mjs && echo "构建完成。自动验证：cd spikes/02-preview-web && npx playwright install webkit && node test/verify.mjs")

echo; echo "3/3 链接语言服务（spikes/03-language-service）"
(cd spikes/03-language-service && npm ci --silent && node build.mjs && node test/bare-vm.test.mjs 1000 | tail -9)

echo; echo "构建正式工程（模拟器）：xcodegen generate && xcodebuild -scheme MDMdE -destination 'generic/platform=iOS Simulator' build"
