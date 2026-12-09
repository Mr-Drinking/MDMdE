// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 构建预览页：dist/ 目录可以原样放进 App 包，由自定义协议提供给 WKWebView。
// 同时生成第三方声明（dist/THIRD-PARTY-NOTICES.md 给人看，dist/third-party-notices.json 给 App 的「法律信息」页）。
// 用法：node build.mjs
import { build } from 'esbuild';
import fs from 'node:fs';
import path from 'node:path';
import { gzipSync } from 'node:zlib';
import { writeThirdPartyNotices } from '../../scripts/third-party-notices.mjs';

const root = new URL('.', import.meta.url).pathname;
const dist = path.join(root, 'dist');
const nm = (p) => path.join(root, 'node_modules', p);
fs.rmSync(dist, { recursive: true, force: true });
fs.mkdirSync(path.join(dist, 'vendor'), { recursive: true });

// 包里自带的许可注释（/*! */、@license）挪到产物末尾保留下来；metafile 用来列出真正打进产物的包
const common = {
  absWorkingDir: root,
  bundle: true,
  format: 'iife',
  platform: 'browser',
  target: 'safari17',
  minify: true,
  legalComments: 'eof',
  metafile: true,
  logLevel: 'warning',
};

const previewBuild = await build({ ...common, entryPoints: ['src/preview.js'], outfile: 'dist/preview.js' });

// Eclipse ELK（elkjs，EPL-2.0 OR GPL-3.0-or-later）不打进 App（ADR-009）。Mermaid 12 注册排版器时把 ELK 一并注册，
// 这里打包时去掉这一项：图里写了 `layout: elk` 时，Mermaid 记一条警告，改用默认的 dagre。
// Mermaid 升级后找不到要删的那一句，构建就失败，免得 ELK 悄悄回来。
let elkPatched = 0;
const noElk = {
  name: 'no-elk',
  setup(b) {
    b.onLoad({ filter: /[\\/]node_modules[\\/]mermaid[\\/]dist[\\/].*\.mjs$/ }, async (args) => {
      const src = await fs.promises.readFile(args.path, 'utf8');
      if (!src.includes('var registerDefaultLayoutLoaders')) return undefined;
      const needle = '...elkLayoutLoaders()';
      if (src.split(needle).length !== 2) {
        throw new Error(`${args.path} 里没有唯一的「${needle}」：Mermaid 的写法变了，请更新 build.mjs 的 noElk`);
      }
      elkPatched++;
      return { contents: src.replace(needle, ''), loader: 'js' };
    });
    // 保险：万一别处还引用 elkjs，换成一用就报错的空模块，保证 ELK 的代码打不进来
    b.onResolve({ filter: /^elkjs(\/|$)/ }, () => ({ path: 'elkjs', namespace: 'no-elk' }));
    b.onLoad({ filter: /.*/, namespace: 'no-elk' }, () => ({
      contents: 'export default class ELK { constructor() { throw new Error("ELK 排版没有打进斟酌（ADR-009）"); } }',
      loader: 'js',
    }));
  },
};

// Mermaid：自己打包（入口 src/mermaid-entry.js），单独一个文件，文档里出现 mermaid 代码块时才加载
const mermaidBuild = await build({
  ...common,
  entryPoints: ['src/mermaid-entry.js'],
  outfile: 'dist/vendor/mermaid.min.js',
  define: { 'process.env.NODE_ENV': '"production"' },
  plugins: [noElk],
});
const mermaidOut = fs.readFileSync(path.join(dist, 'vendor/mermaid.min.js'), 'utf8');
const elkInputs = Object.entries(mermaidBuild.metafile.outputs['dist/vendor/mermaid.min.js'].inputs)
  .filter(([input, { bytesInOutput }]) => bytesInOutput > 0 && /elkjs|[\\/]elk-[^\\/]*\.mjs$/.test(input));
if (elkPatched !== 1 || elkInputs.length > 0 || mermaidOut.includes('org.eclipse.elk')) {
  throw new Error(`ELK 没去干净：改了 ${elkPatched} 处注册，产物里还有 ${elkInputs.map(([i]) => i).join('、') || '（无输入）'}`);
}

// 样式：GitHub 样式（自动深浅色）+ 代码着色（浅色 + 深色媒体查询）+ 自己的补充
const hl = (name) => fs.readFileSync(nm(`highlight.js/styles/${name}.min.css`), 'utf8');
fs.writeFileSync(path.join(dist, 'preview.css'),
  hl('github') + '\n@media (prefers-color-scheme: dark){' + hl('github-dark') + '}\n'
  + fs.readFileSync(path.join(root, 'src/extra.css'), 'utf8'));
fs.copyFileSync(nm('github-markdown-css/github-markdown.css'), path.join(dist, 'vendor/github-markdown.css'));

// MathJax（Apache-2.0）：单文件全扩展 SVG 构建 + ui/safe 安全过滤扩展，文档里出现数学公式时才按需加载
fs.copyFileSync(nm('mathjax/es5/tex-svg-full.js'), path.join(dist, 'vendor/mathjax-tex-svg.js'));
fs.copyFileSync(nm('mathjax/es5/ui/safe.js'), path.join(dist, 'vendor/mathjax-safe.js'));

for (const f of fs.readdirSync(path.join(root, 'public'))) fs.copyFileSync(path.join(root, 'public', f), path.join(dist, f));
// 演示和测试用的样例文档
fs.cpSync(path.join(root, '../../samples'), path.join(dist, 'samples'), { recursive: true });

// 第三方声明：打包的按 metafile 列；整文件复制的（MathJax、GitHub 样式、highlight.js 的配色）手工列在这里
const toDist = (output) => path.relative('dist', output).split(path.sep).join('/');
const components = writeThirdPartyNotices({
  root,
  bundles: [
    { metafile: previewBuild.metafile, label: toDist },
    { metafile: mermaidBuild.metafile, label: toDist },
  ],
  copied: [
    { dir: 'node_modules/mathjax', file: 'vendor/mathjax-tex-svg.js' },
    { dir: 'node_modules/mathjax', file: 'vendor/mathjax-safe.js' },
    { dir: 'node_modules/github-markdown-css', file: 'vendor/github-markdown.css' },
    { dir: 'node_modules/highlight.js', file: 'preview.css' },
  ],
  what: '斟酌（MDMdE）的预览页（spikes/02-preview-web/dist）',
  whatEn: "MDMdE's preview page (spikes/02-preview-web/dist)",
  generator: 'spikes/02-preview-web/build.mjs',
  outMarkdown: path.join(dist, 'THIRD-PARTY-NOTICES.md'),
  outJson: path.join(dist, 'third-party-notices.json'),
});
const tally = {};
for (const c of components) tally[c.license] = (tally[c.license] || 0) + 1;
console.log(`第三方声明：${components.length} 个组件`, JSON.stringify(tally));

const size = (p) => {
  const b = fs.readFileSync(path.join(dist, p));
  return `${(b.length / 1024).toFixed(0)} KB（gzip ${(gzipSync(b).length / 1024).toFixed(0)} KB）`;
};
console.log('preview.js               ', size('preview.js'));
console.log('vendor/mathjax-tex-svg.js', size('vendor/mathjax-tex-svg.js'));
console.log('vendor/mermaid.min.js    ', size('vendor/mermaid.min.js'));
console.log('preview.css              ', size('preview.css'));
