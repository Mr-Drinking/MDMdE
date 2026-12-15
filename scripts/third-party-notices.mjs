// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 第三方声明：按 esbuild 的 metafile 找出真正打进产物的 npm 包，收集包里自带的许可证文本，
// 生成 THIRD-PARTY-NOTICES.md（给人看），需要时再生成一份 JSON（给 App 的「法律信息」页）。
// 许可证不在 AGENTS.md 第 5 条的白名单里，或者包里找不到许可证文本，就抛错让构建失败。
// MathJax 文件里的字形另按原字体的许可证单独列成组件（见 FONTS、GLYPHS_IN）；
// MathJax 预先构建时打进自己文件里的别的 npm 包也单独列（见 EMBEDDED、EMBEDDED_IN）。
// 只用 Node 自带的模块，两个实验的构建脚本都能直接 import。
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// AGENTS.md 第 5 条的白名单（SPDX 标识）。双许可时按这个顺序选第一个允许的：先选宽松许可，再选 MPL。
export const ALLOWED_LICENSES = [
  'MIT', 'ISC', '0BSD', 'BSD-2-Clause', 'BSD-3-Clause', 'Zlib', 'BSL-1.0',
  'Unlicense', 'CC0-1.0', 'PSF-2.0', 'Apache-2.0', 'MPL-2.0', 'OFL-1.1',
];

// 许可证文件：LICENSE、LICENSE.md、LICENSE-MIT.txt、COPYING、NOTICE 之类；同名前缀的脚本（cytoscape 的 license-update.mjs）不算
const LICENSE_FILE = /^(licen[cs]e|copying|notice)([.\-_].*)?$/i;
const NOT_LICENSE_FILE = /\.(m?js|cjs|ts|json|sh|py)$/i;

// npm 元数据没写许可证、但包里的许可证文件写明了的包。按版本列，升级后要重新看文件；
// check 是许可证文件里必须出现的一句话，对不上就当没声明处理。
const DECLARED_IN_FILE = {
  'khroma@2.1.0': { license: 'MIT', check: 'The MIT License (MIT)' },
};

// npm 包里没带许可证文件、由我们从上游仓库补上全文的包，全文放在 scripts/third-party-licenses/<名称>@<版本>/。
// 按版本列：升级后先看新版本的包里有没有自带，没有再重新从上游取。source 和 fetched（取得日期）写进声明，说明全文从哪里来。
const SUPPLIED_TEXTS = {
  '@mathjax/mathjax-newcm-font@4.1.3': { source: 'https://github.com/mathjax/MathJax/blob/4.1.3/LICENSE', fetched: '2026-12-13' },
  '@mathjax/mathjax-mhchem-font-extension@4.1.3': { source: 'https://github.com/mathjax/MathJax/blob/4.1.3/LICENSE', fetched: '2026-12-13' },
  '@vscode/l10n@0.0.18': { source: 'https://github.com/microsoft/vscode-l10n/blob/main/LICENSE', fetched: '2026-12-09' },
  'boolbase@1.0.0': { source: 'https://github.com/fb55/boolbase/blob/master/LICENSE', fetched: '2026-12-09' },
};
const SUPPLIED_DIR = fileURLToPath(new URL('third-party-licenses/', import.meta.url));

// AGENTS.md 第 5 条另外只对字体放行的许可证。GUST 字体许可证（GFL）在法律上就是 LPPL 1.3c 加一条不强制的改名请求，
// SPDX 没有单独的标识，记作 LPPL-1.3c。只用于下面 FONTS 里的字形：npm 包声明成 LPPL 照样构建失败。
export const ALLOWED_FONT_LICENSES = ['OFL-1.1', 'LPPL-1.3c'];

// 随产物分发的字体字形。MathJax 的 npm 元数据写 Apache-2.0，那只管它的 JavaScript，转换来的字形另按原字体的许可证（docs/decisions.md ADR-009）。
// 文本放在 scripts/third-party-licenses/fonts/<键>/，按这里列的顺序写进声明；source 说明全文从哪里来。
const FONTS = {
  'new-computer-modern': {
    name: 'New Computer Modern（MathJax 转换的 SVG 字形）',
    version: '4.1.3',
    license: 'LPPL-1.3c',
    homepage: 'https://ctan.org/pkg/newcomputermodern',
    texts: [
      { file: 'NOTICE.txt' },
      { file: 'GUST-FONT-LICENSE.txt', source: '2026-12-13 取自 npm 包 mathjax@2.7.9 的 fonts/HTML-CSS/Latin-Modern/，去掉了每行开头的「% 」' },
      { file: 'LPPL-1.3c.txt', source: '2026-12-13 取自 npm 包 spdx-license-list@6.12.0，是 SPDX 收录的正文，段落没有硬折行' },
    ],
  },
  'ams-msam10': {
    name: 'AMS msam10（New Computer Modern 字形里的部分符号）',
    version: '4.1.3',
    license: 'OFL-1.1',
    homepage: 'https://ctan.org/pkg/amsfonts',
    texts: [
      { file: 'NOTICE.txt' },
      { file: 'OFL.txt', source: '2026-12-13 取自 npm 包 mathjax@2.7.9 的 fonts/HTML-CSS/STIX-Web/OFL.txt，从许可证标题那行起' },
    ],
  },
};
const FONTS_DIR = fileURLToPath(new URL('third-party-licenses/fonts/', import.meta.url));

// 哪些包的哪些产物文件含上面的字形。按版本列：mathjax 和 @mathjax/ 下的包没列就构建失败，
// 升级后先核对新版本的字形来源（woff2 字体的 name 表、上游的说明），再改这里；不含字形的包写 fonts: []。
// msam10 的字形据维护者说在默认字体里；mhchem 字形扩展的 woff2 只写了 New Computer Modern。
const GLYPHS_IN = {
  'mathjax@4.1.3': { files: /(^|\/)tex-svg\.js$/, fonts: ['new-computer-modern', 'ams-msam10'] },
  '@mathjax/mathjax-newcm-font@4.1.3': { files: /\/svg\//, fonts: ['new-computer-modern', 'ams-msam10'] },
  '@mathjax/mathjax-mhchem-font-extension@4.1.3': { files: /(^|\/)svg\.js$/, fonts: ['new-computer-modern'] },
};

// 别的包预先构建时打进自己文件里的 npm 包。node_modules 里没有它们，metafile 也看不到，
// 许可证文本从原包取来，放在 scripts/third-party-licenses/<名称>@<版本>/，按这里列的顺序写进声明。
const EMBEDDED = {
  'mhchemparser@4.2.1': {
    name: 'mhchemparser',
    version: '4.2.1',
    license: 'Apache-2.0',
    homepage: 'https://github.com/mhchem/mhchemParser',
    texts: [
      { file: 'NOTICE.txt' },
      { file: 'LICENSE.txt', source: '2026-12-13 取自 npm 包 mhchemparser@4.2.1' },
    ],
  },
};

// 哪些包的哪些产物文件嵌着上面的组件。按版本列：mathjax 和 @mathjax/ 下的包没列就构建失败，
// 升级后先查新版本复制的文件里有没有别人的版权注释（「Copyright」），再改这里；什么都没嵌的写 []。
// mathjax@4.1.3 的 mhchem.js 文件中段保留着 mhchemParser 的文件头：版本 4.2.1，Copyright (c) 2015-2023 Martin Hensel。
const EMBEDDED_IN = {
  'mathjax@4.1.3': [{ files: /(^|\/)input\/tex\/extensions\/mhchem\.js$/, component: 'mhchemparser@4.2.1' }],
  '@mathjax/mathjax-newcm-font@4.1.3': [],
  '@mathjax/mathjax-mhchem-font-extension@4.1.3': [],
};

const readText = (file) => fs.readFileSync(file, 'utf8').replace(/\r\n?/g, '\n').trimEnd();

// metafile 里的输入路径 → 所在 npm 包的目录（相对 root）。不在 node_modules 里的（自己的源码、插件的虚拟模块）返回 null。
function packageDirOf(input) {
  if (input.includes(':')) return null;
  const p = input.split(path.sep).join('/');
  const marker = 'node_modules/';
  const i = p.lastIndexOf(marker);
  if (i < 0) return null;
  const parts = p.slice(i + marker.length).split('/');
  const name = parts[0].startsWith('@') ? `${parts[0]}/${parts[1]}` : parts[0];
  return p.slice(0, i + marker.length) + name;
}

function licenseExpression(pkg) {
  if (typeof pkg.license === 'string') return pkg.license;
  if (pkg.license && typeof pkg.license.type === 'string') return pkg.license.type;
  if (Array.isArray(pkg.licenses)) return pkg.licenses.map((l) => l.type || l).join(' OR ');
  return '';
}

// 「(MPL-2.0 OR Apache-2.0)」选 Apache-2.0；「MIT AND ISC」两项都要在白名单里。
function chooseLicense(expr) {
  const e = expr.replace(/[()]/g, '').trim();
  if (!e) return null;
  if (/ AND /.test(e)) {
    const parts = e.split(/ AND /).map((s) => s.trim());
    return parts.every((x) => ALLOWED_LICENSES.includes(x)) ? parts.join(' AND ') : null;
  }
  const options = e.split(/ OR /).map((s) => s.trim());
  return ALLOWED_LICENSES.find((x) => options.includes(x)) || null;
}

function repoUrl(pkg) {
  let u = pkg.homepage || (typeof pkg.repository === 'string' ? pkg.repository : pkg.repository?.url) || '';
  u = u.replace(/^git\+/, '').replace(/\.git$/, '').replace(/^git:\/\//, 'https://');
  if (/^[\w.-]+\/[\w.-]+$/.test(u)) u = `https://github.com/${u}`;
  if (/^github:/.test(u)) u = `https://github.com/${u.slice(7)}`;
  return u;
}

function readComponent(root, dir) {
  const abs = path.join(root, dir);
  const pkg = JSON.parse(fs.readFileSync(path.join(abs, 'package.json'), 'utf8'));
  const id = `${pkg.name}@${pkg.version}`;
  const read = readText;
  const files = fs.readdirSync(abs)
    .filter((f) => LICENSE_FILE.test(f) && !NOT_LICENSE_FILE.test(f) && fs.statSync(path.join(abs, f)).isFile())
    .sort();
  let texts = files.map((f) => ({ file: f, text: read(path.join(abs, f)) }));
  if (texts.length === 0 && SUPPLIED_TEXTS[id]) {
    const dir = path.join(SUPPLIED_DIR, id);
    const { source, fetched } = SUPPLIED_TEXTS[id];
    texts = fs.readdirSync(dir).sort().map((f) => ({ file: `${f}（npm 包里没有，${fetched} 取自 ${source}）`, text: read(path.join(dir, f)) }));
  }
  if (texts.length === 0) {
    throw new Error(`第三方声明：${id} 的包里没有许可证文件，需要从上游补上全文（见 SUPPLIED_TEXTS）`);
  }
  let expr = licenseExpression(pkg);
  const declared = DECLARED_IN_FILE[id];
  if (!expr && declared && texts.some((t) => t.text.includes(declared.check))) expr = declared.license;
  const chosen = chooseLicense(expr);
  if (!chosen) {
    throw new Error(`第三方声明：${id} 的许可证「${expr || '未声明'}」不在 AGENTS.md 第 5 条的白名单里`);
  }
  if (chosen.split(' AND ').includes('MPL-2.0')
      && texts.some((t) => /exhibit\s+b|incompatible\s+with\s+secondary\s+licenses/i.test(t.text))) {
    throw new Error(`第三方声明：${id} 的 MPL-2.0 文本包含 Exhibit B（与次级许可不兼容），违反 AGENTS.md 第 5 条`);
  }
  return {
    name: pkg.name,
    version: pkg.version,
    license: chosen,
    licenseExpression: expr,
    homepage: repoUrl(pkg),
    files: [],
    texts,
  };
}

function readFont(key) {
  const f = FONTS[key];
  if (!ALLOWED_FONT_LICENSES.includes(f.license)) {
    throw new Error(`第三方声明：字体 ${f.name} 的许可证「${f.license}」不在 AGENTS.md 第 5 条对字体放行的白名单里`);
  }
  return {
    name: f.name,
    version: f.version,
    license: f.license,
    licenseExpression: f.license,
    homepage: f.homepage,
    files: [],
    texts: f.texts.map(({ file, source }) => ({
      file: source ? `${file}（${source}）` : file,
      text: readText(path.join(FONTS_DIR, key, file)),
    })),
  };
}

// 组件 c 的产物文件 file 含哪些字体的字形（FONTS 的键）
function glyphFontsOf(c, file) {
  const id = `${c.name}@${c.version}`;
  const g = GLYPHS_IN[id];
  if (!g) {
    if (c.name === 'mathjax' || c.name.startsWith('@mathjax/')) {
      throw new Error(`第三方声明：${id} 不在 GLYPHS_IN 里。MathJax 的字形另按字体许可证，先核对这个版本的字形来源（ADR-009）再补上`);
    }
    return [];
  }
  return g.files.test(file) ? g.fonts : [];
}

function readEmbedded(id) {
  const e = EMBEDDED[id];
  if (chooseLicense(e.license) !== e.license) {
    throw new Error(`第三方声明：${id} 的许可证「${e.license}」不在 AGENTS.md 第 5 条的白名单里`);
  }
  return {
    name: e.name,
    version: e.version,
    license: e.license,
    licenseExpression: e.license,
    homepage: e.homepage,
    files: [],
    texts: e.texts.map(({ file, source }) => ({
      file: source ? `${file}（${source}）` : file,
      text: readText(path.join(SUPPLIED_DIR, id, file)),
    })),
  };
}

// 组件 c 的产物文件 file 里嵌着哪些组件（EMBEDDED 的键）
function embeddedOf(c, file) {
  const id = `${c.name}@${c.version}`;
  const list = EMBEDDED_IN[id];
  if (!list) {
    if (c.name === 'mathjax' || c.name.startsWith('@mathjax/')) {
      throw new Error(`第三方声明：${id} 不在 EMBEDDED_IN 里。先查这个版本复制的文件里嵌了哪些别的包，再补上`);
    }
    return [];
  }
  return list.filter((x) => x.files.test(file)).map((x) => x.component);
}

/**
 * 生成第三方声明。
 * @param {object} o
 * @param {string} o.root 构建脚本所在目录（esbuild 的 absWorkingDir）
 * @param {Array<{metafile: object, label?: (output: string) => string}>} o.bundles 各次 esbuild 构建的 metafile
 * @param {Array<{dir: string, file: string}>} [o.copied] 整文件复制进产物的包：包目录（相对 root）和产物里的文件名
 * @param {string} o.what 这份声明覆盖什么，写进开头的说明（中文）
 * @param {string} o.whatEn 同上（英文）
 * @param {string} o.generator 生成它的脚本，写进开头的说明
 * @param {string} o.outMarkdown 输出的 Markdown 路径
 * @param {string} [o.outJson] 输出的 JSON 路径（App 用），可省略
 * @returns {Array<object>} 组件列表
 */
export function writeThirdPartyNotices(o) {
  const byDir = new Map();
  const fonts = new Map();
  const embedded = new Map();
  const use = (dir, file) => {
    if (!byDir.has(dir)) byDir.set(dir, readComponent(o.root, dir));
    const c = byDir.get(dir);
    if (!c.files.includes(file)) c.files.push(file);
    for (const key of glyphFontsOf(c, file)) {
      if (!fonts.has(key)) fonts.set(key, readFont(key));
      const f = fonts.get(key);
      if (!f.files.includes(file)) f.files.push(file);
    }
    for (const id of embeddedOf(c, file)) {
      if (!embedded.has(id)) embedded.set(id, readEmbedded(id));
      const e = embedded.get(id);
      if (!e.files.includes(file)) e.files.push(file);
    }
  };
  for (const { metafile, label } of o.bundles) {
    for (const [output, info] of Object.entries(metafile.outputs)) {
      if (output.endsWith('.map')) continue;
      const file = label ? label(output) : path.basename(output);
      for (const [input, { bytesInOutput }] of Object.entries(info.inputs)) {
        // 被摇树摇掉的模块不占产物字节，不算分发
        const dir = bytesInOutput > 0 ? packageDirOf(input) : null;
        if (dir) use(dir, file);
      }
    }
  }
  for (const { dir, file } of o.copied || []) use(dir, file);

  const comps = [...byDir.values(), ...fonts.values(), ...embedded.values()].sort((a, b) => a.name.localeCompare(b.name) || a.version.localeCompare(b.version));
  const md = [];
  md.push('# 第三方组件声明 / Third-Party Notices', '');
  md.push(`下面这些第三方组件随${o.what}一起分发，按各自的许可证提供，不属于斟酌（MDMdE）自己的 \`GPL-3.0-only\` 代码。`);
  md.push(`本文件由 \`${o.generator}\` 按 esbuild 的 metafile 生成，不要手改。`);
  if (fonts.size) md.push('MathJax 的 npm 元数据写的 Apache-2.0 只管它的 JavaScript，它文件里的字形按原字体的许可证另列成组件。');
  if (embedded.size) md.push('别的包预先打进自己文件里的 npm 包（比如 MathJax 的 mhchem 扩展里的 mhchemparser）也另列成组件。');
  md.push('');
  md.push(`The following third-party components are distributed with ${o.whatEn} under their own licenses.`);
  md.push(`This file is generated by \`${o.generator}\` from esbuild's metafile; do not edit it by hand.`);
  if (fonts.size) md.push('The Apache-2.0 license in MathJax\'s npm metadata covers only its JavaScript; the glyph data in its files is listed as separate components under the original fonts\' licenses.');
  if (embedded.size) md.push('npm packages that another package bundled into its own files (such as mhchemparser inside MathJax\'s mhchem extension) are also listed as separate components.');
  md.push('');
  md.push('| 组件 | 版本 | 许可证 | 所在文件 |', '| --- | --- | --- | --- |');
  for (const c of comps) {
    const name = c.homepage ? `[${c.name}](${c.homepage})` : c.name;
    const lic = c.license === c.licenseExpression ? c.license : `${c.license}（原文 \`${c.licenseExpression}\`，选用 ${c.license}）`;
    md.push(`| ${name} | ${c.version} | ${lic} | ${c.files.join('、')} |`);
  }
  for (const c of comps) {
    md.push('', '---', '', `## ${c.name} ${c.version}`, '');
    md.push(`- 许可证：${c.license}${c.license === c.licenseExpression ? '' : `（原文 \`${c.licenseExpression}\`）`}`);
    if (c.homepage) md.push(`- 来源：${c.homepage}`);
    md.push(`- 所在文件：${c.files.join('、')}`);
    for (const t of c.texts) md.push('', `${t.file}：`, '', '````text', t.text, '````');
  }
  fs.writeFileSync(o.outMarkdown, md.join('\n') + '\n');
  if (o.outJson) fs.writeFileSync(o.outJson, JSON.stringify({ generator: o.generator, components: comps }) + '\n');
  return comps;
}
