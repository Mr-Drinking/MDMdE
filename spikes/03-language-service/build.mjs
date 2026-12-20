// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 把桥接层和语言服务打成一个独立脚本 dist/mdls.js（IIFE，无外部依赖），同时生成第三方声明 dist/THIRD-PARTY-NOTICES.md。
// 用法：node build.mjs [--minify]
import { build } from 'esbuild';
import { statSync, mkdirSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { writeThirdPartyNotices } from '../../scripts/third-party-notices.mjs';

const minify = process.argv.includes('--minify');
mkdirSync(new URL('./dist/', import.meta.url), { recursive: true });

// 模块URL里的空格和中文是转义过的，转回文件路径再交给esbuild。
const root = fileURLToPath(new URL('.', import.meta.url));
const result = await build({
  absWorkingDir: root,
  entryPoints: ['src/bridge.js'],
  outfile: 'dist/mdls.js',
  bundle: true,
  format: 'iife',
  platform: 'browser',
  target: 'es2020',
  minify,
  // 包里自带的许可注释挪到产物末尾保留下来；metafile 用来列出真正打进产物的包
  legalComments: 'eof',
  metafile: true,
  // 语言服务里唯一的 Node 内置依赖是 node:path
  alias: { 'node:path': 'path-browserify', path: 'path-browserify' },
  // picomatch 会读取 process.platform
  define: { 'process.platform': '"linux"', 'process.env.NODE_ENV': '"production"' },
  mainFields: ['browser', 'module', 'main'],
  conditions: ['browser'],
  logLevel: 'warning',
});

// 第三方声明：许可证不在 AGENTS.md 第 5 条的白名单里、或者包里没有许可证文本，这一步会抛错
const components = writeThirdPartyNotices({
  root,
  bundles: [{ metafile: result.metafile, label: (output) => path.relative('dist', output).split(path.sep).join('/') }],
  what: '斟酌（MDMdE）的 Markdown 语言服务（spikes/03-language-service/dist/mdls.js）',
  whatEn: "MDMdE's Markdown language service (spikes/03-language-service/dist/mdls.js)",
  generator: 'spikes/03-language-service/build.mjs',
  outMarkdown: path.join(root, 'dist/THIRD-PARTY-NOTICES.md'),
});
const tally = {};
for (const c of components) tally[c.license] = (tally[c.license] || 0) + 1;
console.log(`第三方声明：${components.length} 个组件`, JSON.stringify(tally));

const file = new URL('./dist/mdls.js', import.meta.url);
const raw = statSync(file).size;
const gz = gzipSync(readFileSync(file)).length;
console.log(`dist/mdls.js  ${(raw / 1024).toFixed(0)} KB（gzip ${(gz / 1024).toFixed(0)} KB）${minify ? ' minified' : ''}`);
