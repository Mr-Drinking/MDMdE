// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 构建预览页：dist/ 目录可以原样放进 App 包，由自定义协议提供给 WKWebView。
// 同时生成第三方声明（THIRD-PARTY-NOTICES.md 给人看，dist/third-party-notices.json 给 App 的「法律信息」页）。
// 用法：node build.mjs 生成产物，node build.mjs --check 在临时目录重建并逐字节核对。
import { build } from 'esbuild';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { gzipSync } from 'node:zlib';
import { writeThirdPartyNotices } from '../../scripts/third-party-notices.mjs';
import { texExtensions } from './src/mathjax.mjs';

const root = fs.realpathSync(fileURLToPath(new URL('.', import.meta.url)));
const notices = 'THIRD-PARTY-NOTICES.md';
const nm = (p) => path.join(root, 'node_modules', p);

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

async function buildPreview(outputRoot) {
  const dist = path.join(outputRoot, 'dist');
  fs.mkdirSync(path.join(dist, 'vendor'), { recursive: true });
  const previewBuild = await build({
    ...common, entryPoints: ['src/preview.js'], outfile: path.join(dist, 'preview.js'),
  });
  // 链接分析：和预览共用一份解析规则，App 放进 JSContext 里跑，网页不加载它
  const linksBuild = await build({
    ...common, entryPoints: ['src/links.mjs'], outfile: path.join(dist, 'links.js'),
  });

  const mermaidFile = path.join(dist, 'vendor/mermaid.min.js');
  // Mermaid：自己打包（入口 src/mermaid-entry.js），单独一个文件，文档里出现 mermaid 代码块时才加载
  const mermaidBuild = await build({
    ...common,
    entryPoints: ['src/mermaid-entry.js'],
    outfile: mermaidFile,
    define: { 'process.env.NODE_ENV': '"production"' },
    plugins: [noElk],
  });
  // esbuild的输出键相对absWorkingDir，临时目录可能在仓库外。
  const mermaidKey = path.relative(root, mermaidFile).split(path.sep).join('/');
  const mermaidOutput = mermaidBuild.metafile.outputs[mermaidKey];
  if (!mermaidOutput) throw new Error(`esbuild的输出清单里找不到${mermaidKey}，无法核对ELK`);
  const mermaidOut = fs.readFileSync(mermaidFile, 'utf8');
  const elkInputs = Object.entries(mermaidOutput.inputs)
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

  // MathJax 4 的 tex-svg 已带 NewCM 基本字形。保留加载器的目录结构，只分发 SVG 用到的脚本。
  const mathFiles = [];
  function copyMathFile(pkg, source) {
    const dir = 'node_modules/' + pkg;
    const prefix = pkg === 'mathjax' ? '' : 'fonts/' + path.basename(pkg) + '/';
    const file = 'vendor/mathjax/' + prefix + source;
    fs.mkdirSync(path.dirname(path.join(dist, file)), { recursive: true });
    fs.copyFileSync(path.join(root, dir, source), path.join(dist, file));
    mathFiles.push({ dir, file });
  }
  for (const file of ['tex-svg.js', 'ui/safe.js', 'a11y/assistive-mml.js']) copyMathFile('mathjax', file);
  for (const name of texExtensions) copyMathFile('mathjax', 'input/tex/extensions/' + name + '.js');
  const newcm = '@mathjax/mathjax-newcm-font';
  const glyphs = fs.readdirSync(nm(newcm + '/svg/dynamic')).filter((f) => f.endsWith('.js')).sort();
  if (!glyphs.length) throw new Error('没有找到 NewCM 的 SVG 字形数据');
  for (const file of glyphs) copyMathFile(newcm, 'svg/dynamic/' + file);
  copyMathFile('@mathjax/mathjax-mhchem-font-extension', 'svg.js');

  fs.copyFileSync(path.join(root, 'public/index.html'), path.join(dist, 'index.html'));

  // 第三方声明：打包的按 metafile 列；整文件复制的（MathJax、GitHub 样式、highlight.js 的配色）手工列在这里
  const toDist = (output) => path.relative(dist, path.resolve(root, output)).split(path.sep).join('/');
  const components = writeThirdPartyNotices({
    root,
    bundles: [
      { metafile: previewBuild.metafile, label: toDist },
      { metafile: linksBuild.metafile, label: toDist },
      { metafile: mermaidBuild.metafile, label: toDist },
    ],
    copied: [
      ...mathFiles,
      { dir: 'node_modules/github-markdown-css', file: 'vendor/github-markdown.css' },
      { dir: 'node_modules/highlight.js', file: 'preview.css' },
    ],
    what: '斟酌（MDMdE）的预览页（Web/Preview/dist）',
    whatEn: "MDMdE's preview page (Web/Preview/dist)",
    generator: 'Web/Preview/build.mjs',
    outMarkdown: path.join(outputRoot, notices),
    outJson: path.join(dist, 'third-party-notices.json'),
  });
  const tally = {};
  for (const c of components) tally[c.license] = (tally[c.license] || 0) + 1;
  console.log(`第三方声明：${components.length} 个组件`, JSON.stringify(tally));

  const size = (...files) => {
    let raw = 0, gz = 0;
    for (const file of files) {
      const b = fs.readFileSync(path.join(dist, file));
      raw += b.length;
      gz += gzipSync(b).length;
    }
    return `${(raw / 1024).toFixed(0)} KiB（gzip ${(gz / 1024).toFixed(0)} KiB）`;
  };
  console.log('preview.js               ', size('preview.js'));
  console.log('links.js                 ', size('links.js'));
  console.log('vendor/mathjax/tex-svg.js', size('vendor/mathjax/tex-svg.js'));
  console.log('MathJax（含扩展和字形）   ', size(...mathFiles.map(({ file }) => file)));
  console.log('vendor/mermaid.min.js    ', size('vendor/mermaid.min.js'));
  console.log('preview.css              ', size('preview.css'));
}

// 不区分大小写的卷上，按预期文件名打开也可能读到拼写不同的文件。按真实目录项逐层比较。
function compareOutput(outputRoot, dir = '') {
  const entries = (base) => new Map(fs.readdirSync(path.join(base, dir), { withFileTypes: true })
    .map((entry) => [entry.name, entry]));
  const actual = entries(root);
  const expected = entries(outputRoot);
  // 根目录还有源码和依赖，只核对两份产物。dist内部连多出的空目录也报错。
  const names = dir ? new Set([...actual.keys(), ...expected.keys()]) : ['dist', notices];
  for (const name of names) {
    const file = path.join(dir, name);
    const a = actual.get(name);
    const b = expected.get(name);
    if (a?.isDirectory() && b?.isDirectory()) {
      compareOutput(outputRoot, file);
      continue;
    }
    if (a?.isFile() && b?.isFile()
        && fs.readFileSync(path.join(root, file)).equals(fs.readFileSync(path.join(outputRoot, file)))) continue;
    console.error(`${!a ? '缺少' : !b ? '多余' : '内容或类型不同'}：${file}`);
    process.exitCode = 1;
  }
}

// 两份产物都生成并校验后才替换。旧目录放在临时目录旁，回滚失败时仍能取回。
function installOutput(tmp) {
  const current = path.join(root, 'dist');
  const next = path.join(tmp, 'dist');
  const previous = tmp + '-previous';
  const hasPrevious = fs.lstatSync(current, { throwIfNoEntry: false }) !== undefined;
  if (hasPrevious) fs.renameSync(current, previous);
  let installed = false;
  try {
    fs.renameSync(next, current);
    installed = true;
    fs.renameSync(path.join(tmp, notices), path.join(root, notices));
  } catch (error) {
    if (installed) fs.renameSync(current, next);
    if (hasPrevious) fs.renameSync(previous, current);
    throw error;
  }
  if (hasPrevious) fs.rmSync(previous, { recursive: true });
}

const args = process.argv.slice(2);
const check = args.length === 1 && args[0] === '--check';
if (args.length && !check) throw new Error('用法：node build.mjs [--check]');

// 普通构建在同一卷内改名。核对用系统临时目录，先把相对TMPDIR和软链接解析成绝对路径。
const base = check ? fs.realpathSync(os.tmpdir()) : root;
const tmp = fs.mkdtempSync(path.join(base, '.mdmde-preview-'));
try {
  await buildPreview(tmp);
  if (check) {
    compareOutput(tmp);
    if (!process.exitCode) console.log('预览产物与第三方声明一致');
  } else {
    installOutput(tmp);
  }
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}
