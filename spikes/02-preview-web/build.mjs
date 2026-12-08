// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 构建预览页：dist/ 目录可以原样放进 App 包，由自定义协议提供给 WKWebView。
// 用法：node build.mjs
import { build } from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';
import { gzipSync } from 'node:zlib';

const root = new URL('.', import.meta.url).pathname;
const dist = path.join(root, 'dist');
const nm = (p) => path.join(root, 'node_modules', p);
fs.rmSync(dist, { recursive: true, force: true });
fs.mkdirSync(path.join(dist, 'vendor'), { recursive: true });

await build({
  absWorkingDir: root,
  entryPoints: ['src/preview.js'],
  outfile: 'dist/preview.js',
  bundle: true,
  format: 'iife',
  platform: 'browser',
  target: 'safari17',
  minify: true,
  legalComments: 'none',
  logLevel: 'warning',
});

// 样式：GitHub 样式（自动深浅色）+ 代码着色（浅色 + 深色媒体查询）+ 自己的补充
const hl = (name) => fs.readFileSync(nm(`highlight.js/styles/${name}.min.css`), 'utf8');
fs.writeFileSync(path.join(dist, 'preview.css'),
  hl('github') + '\n@media (prefers-color-scheme: dark){' + hl('github-dark') + '}\n'
  + fs.readFileSync(path.join(root, 'src/extra.css'), 'utf8'));
fs.copyFileSync(nm('github-markdown-css/github-markdown.css'), path.join(dist, 'vendor/github-markdown.css'));

// MathJax（Apache-2.0）：单文件全扩展 SVG 构建，文档里出现数学公式时才按需加载，不额外请求外部字体
fs.copyFileSync(nm('mathjax/es5/tex-svg-full.js'), path.join(dist, 'vendor/mathjax-tex-svg.js'));
// Mermaid：单独一个文件，文档里出现 mermaid 代码块时才加载
fs.copyFileSync(nm('mermaid/dist/mermaid.min.js'), path.join(dist, 'vendor/mermaid.min.js'));

for (const f of fs.readdirSync(path.join(root, 'public'))) fs.copyFileSync(path.join(root, 'public', f), path.join(dist, f));
// 演示和测试用的样例文档
fs.cpSync(path.join(root, '../../samples'), path.join(dist, 'samples'), { recursive: true });

const size = (p) => {
  const b = fs.readFileSync(path.join(dist, p));
  return `${(b.length / 1024).toFixed(0)} KB（gzip ${(gzipSync(b).length / 1024).toFixed(0)} KB）`;
};
console.log('preview.js               ', size('preview.js'));
console.log('vendor/mathjax-tex-svg.js', size('vendor/mathjax-tex-svg.js'));
console.log('vendor/mermaid.min.js    ', size('vendor/mermaid.min.js'));
console.log('preview.css              ', size('preview.css'));
