#!/bin/bash
# 在 Mac 上的一键准备：检查工具，重跑已经通过的测试。【未在 Mac 上运行过】
set -uo pipefail
cd "$(dirname "$0")/.."

need() { command -v "$1" >/dev/null 2>&1 && echo "  有   $1" || { echo "  缺少 $1  →  $2"; MISSING=1; }; }
MISSING=0
echo "检查工具："
need swift    "安装 Xcode"
need xcodebuild "安装 Xcode"
need node     "brew install node"
need xcodegen "brew install xcodegen"
need cmake    "brew install cmake（只有实验 04 需要）"
[ "$MISSING" = 1 ] && echo "先装好缺少的工具再继续。" 

echo; echo "1/3 逻辑包单元测试"
(cd Packages/MarkdownCore && swift test 2>&1 | tail -3)

echo; echo "2/3 预览管线"
(cd spikes/02-preview-web && npm install --silent && node build.mjs && echo "构建完成。自动验证需要 Playwright：npx playwright install chromium && node test/verify.mjs")

echo; echo "3/3 链接语言服务"
(cd spikes/03-language-service && npm install --silent && node build.mjs && node test/bare-vm.test.mjs 1000 | tail -9)

echo; echo "接下来：按 spikes/01-editor-textkit2/README.md 做编辑器内核的实验。"
