// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 第三方声明：按 esbuild 的 metafile 找出真正打进产物的 npm 包，收集包里自带的许可证文本，
// 生成 THIRD-PARTY-NOTICES.md（给人看），需要时再生成一份 JSON（给 App 的「法律信息」页）。
// 许可证不在 AGENTS.md 第 5 条的白名单里，或者包里找不到许可证文本，就抛错让构建失败。
// MathJax 文件里的字形另按原字体的许可证单独列成组件（见 FONTS、GLYPHS_IN）；
// MathJax 预先构建时打进自己文件里的别的 npm 包也单独列（见 EMBEDDED、EMBEDDED_IN）。
// 只用 Node 自带的模块，预览和语言服务的构建脚本都能直接 import。
//
// 直接运行时离线校验已经生成的声明，不用 node_modules，也不用 esbuild：
//   node scripts/third-party-notices.mjs --check                        校验仓库里已提交的（DEFAULT_CHECK_TARGETS）
//   node scripts/third-party-notices.mjs --check 声明.md [声明.json] …   校验指定的文件，JSON 跟在它对应的 Markdown 后面
// 查的是：格式（按生成规则重新排一遍要一字不差）、许可证白名单、许可证全文不为空、Markdown 和 JSON 一致。
// 漏了依赖、和产物对不上，要重新构建才查得出来，预览页用node Web/Preview/build.mjs --check。
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// AGENTS.md 第 5 条的白名单（SPDX 标识）。双许可时按这个顺序选第一个允许的：先选宽松许可，再选 MPL。
// OFL-1.1 只对字体放行，在下面的 ALLOWED_FONT_LICENSES 里：npm 包声明成 OFL-1.1 照样构建失败。
export const ALLOWED_LICENSES = [
  'MIT', 'ISC', '0BSD', 'BSD-2-Clause', 'BSD-3-Clause', 'Zlib', 'BSL-1.0',
  'Unlicense', 'CC0-1.0', 'PSF-2.0', 'Apache-2.0', 'MPL-2.0',
];

// MPL-2.0 只放行不带 Exhibit B（「与次级许可不兼容」声明）的（AGENTS.md 第 5 条）。SPDX 把带 Exhibit B 的记作这个标识。
const MPL_WITH_EXHIBIT_B = 'MPL-2.0-no-copyleft-exception';
// 宣告 Exhibit B 生效的那句话。MPL-2.0 原文用直引号、逗号在引号外；折行、缩进、弯引号、逗号写在引号里也都认，
// 词和词之间隔着源文件注释折行的前缀（*、#、//、>、;）也认。
const QUOTE = '["“”]';
const GAP = '[\\s*#/>;]+';
const EXHIBIT_B_NOTICE = new RegExp(
  `${['This', 'Source', 'Code', 'Form', 'is'].join(GAP)}${GAP}${QUOTE}\\s*`
  + `${['Incompatible', 'With', 'Secondary', 'Licenses'].join(GAP)}\\s*,?\\s*${QUOTE}`, 'i');
// MPL-2.0 正文末尾自带的 Exhibit B 模板：标题、下划线和模板里的那句话。它是正文的一部分，不是声明，查之前先去掉；
// 一份文本只去掉一处，同样的标题和那句话再出现一次就当成声明。
// 正文别处（1.5 节的定义、3.3 节、10.4 节）也提到 Exhibit B 和「Incompatible With Secondary Licenses」，
// 只要标准全文就会命中，所以不能按这两个词拦（原先的写法，修复重构计划 2C）。
const EXHIBIT_B_TEMPLATE = new RegExp(
  `Exhibit\\s+B\\s*[-–—]+\\s*${QUOTE}\\s*Incompatible\\s+With\\s+Secondary\\s+Licenses\\s*${QUOTE}\\s*Notice[\\s#>*_=-]*`
  + `${EXHIBIT_B_NOTICE.source}\\s*,?\\s*as\\s+defined\\s+by\\s+the\\s+Mozilla\\s+Public\\s+License\\s*,?\\s*v\\.?\\s*2\\.0\\.?`, 'i');

// 选用 MPL-2.0 的包要先人工确认：只看许可证文件，证明不了它打进产物的源文件头里没附 Exhibit B 声明。
// 逐个查过以后按版本列在这里（升级后重新查），写上查的日期和查了什么；没列的构建失败。目前没有选用 MPL-2.0 的包。
export const APPROVED_MPL_NO_EXHIBIT_B = {
  // 'name@version': { checked: 'YYYY-MM-DD', note: '查了哪些文件' },
};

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
// SPDX 没有单独的标识，记作 LPPL-1.3c。只用于下面 FONTS 里的字形：npm 包声明成这两种照样构建失败。
export const ALLOWED_FONT_LICENSES = ['OFL-1.1', 'LPPL-1.3c'];

// 随产物分发的字体字形。MathJax 的 npm 元数据写 Apache-2.0，那只管它的 JavaScript，转换来的字形另按原字体的许可证（docs/decisions/009-license/dependencies.md）。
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

// 组件按名称排序，同名按版本。排序规则固定用英文的，不跟着系统的语言环境（LC_ALL、LANG）变：
// 换个环境重新生成，声明也要一字不差（不带参数的 localeCompare 跟着环境走，比如丹麦语把 aa 排在 z 后面）。
const collator = new Intl.Collator('en');
export const compareComponents = (a, b) => collator.compare(a.name, b.name) || collator.compare(a.version, b.version);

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

// 按 SPDX 表达式选许可证。选不出来时 problem 说明原因（id 是「名称@版本」）。
function licenseChoice(id, expr) {
  const chosen = chooseLicense(expr);
  if (chosen) return { chosen };
  if (expr.includes(MPL_WITH_EXHIBIT_B)) {
    return { problem: `${id} 的许可证「${expr}」是带 Exhibit B 的 MPL-2.0（与次级许可不兼容），违反 AGENTS.md 第 5 条` };
  }
  return { problem: `${id} 的许可证「${expr || '未声明'}」不在 AGENTS.md 第 5 条的白名单里` };
}

/** 文本里有没有真的附上 Exhibit B 声明。MPL-2.0 正文末尾的模板不算。 */
export function hasExhibitBNotice(text) {
  return EXHIBIT_B_NOTICE.test(text.replace(EXHIBIT_B_TEMPLATE, ''));
}

/**
 * 选用的许可证含 MPL-2.0 时：许可证文本里不能附 Exhibit B 声明，包要在人工确认表里。
 * @returns {string|null} 问题说明，没问题是 null
 */
export function mplProblem(id, license, texts, approved = APPROVED_MPL_NO_EXHIBIT_B) {
  if (!license.split(' AND ').includes('MPL-2.0')) return null;
  const marked = texts.find((t) => hasExhibitBNotice(t.text));
  if (marked) return `${id} 的 ${marked.file} 附了 Exhibit B 声明（与次级许可不兼容），违反 AGENTS.md 第 5 条`;
  if (!Object.hasOwn(approved, id)) {
    return `${id} 选用 MPL-2.0：先人工确认它打进产物的源文件头里没有 Exhibit B 声明，再列进 APPROVED_MPL_NO_EXHIBIT_B`;
  }
  return null;
}

function repoUrl(pkg) {
  let u = pkg.homepage || (typeof pkg.repository === 'string' ? pkg.repository : pkg.repository?.url) || '';
  u = u.replace(/^git\+/, '').replace(/\.git$/, '').replace(/^git:\/\//, 'https://');
  if (/^[\w.-]+\/[\w.-]+$/.test(u)) u = `https://github.com/${u}`;
  if (/^github:/.test(u)) u = `https://github.com/${u.slice(7)}`;
  return u;
}

function readComponent(abs) {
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
  const { chosen, problem } = licenseChoice(id, expr);
  if (problem) throw new Error(`第三方声明：${problem}`);
  const mpl = mplProblem(id, chosen, texts);
  if (mpl) throw new Error(`第三方声明：${mpl}`);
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
  const { chosen, problem } = licenseChoice(id, e.license);
  if (problem || chosen !== e.license) {
    throw new Error(`第三方声明：${problem || `${id} 的许可证「${e.license}」要写成选定的那一项（${chosen}）`}`);
  }
  const texts = e.texts.map(({ file, source }) => ({
    file: source ? `${file}（${source}）` : file,
    text: readText(path.join(SUPPLIED_DIR, id, file)),
  }));
  const mpl = mplProblem(id, chosen, texts);
  if (mpl) throw new Error(`第三方声明：${mpl}`);
  return {
    name: e.name,
    version: e.version,
    license: e.license,
    licenseExpression: e.license,
    homepage: e.homepage,
    files: [],
    texts,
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

const isFontComponent = (c) => Object.values(FONTS).some((f) => f.name === c.name);
const isEmbeddedComponent = (c) => Object.values(EMBEDDED).some((e) => e.name === c.name && e.version === c.version);

const TITLE = '# 第三方组件声明 / Third-Party Notices';
const TABLE_HEAD = '| 组件 | 版本 | 许可证 | 所在文件 |';

/**
 * 按生成规则排出整份 Markdown（写文件和离线校验共用这一份规则）。
 * @param {{what: string, whatEn: string, generator: string}} header 开头说明里的三项，见 writeThirdPartyNotices
 * @param {Array<object>} comps 排好序的组件
 */
export function renderMarkdown(header, comps) {
  const fonts = comps.some(isFontComponent);
  const embedded = comps.some(isEmbeddedComponent);
  const md = [];
  md.push(TITLE, '');
  md.push(`下面这些第三方组件随${header.what}一起分发，按各自的许可证提供，不属于斟酌（MDMdE）自己的 \`GPL-3.0-only\` 代码。`);
  md.push(`本文件由 \`${header.generator}\` 按 esbuild 的 metafile 生成，不要手改。`);
  if (fonts) md.push('MathJax 的 npm 元数据写的 Apache-2.0 只管它的 JavaScript，它文件里的字形按原字体的许可证另列成组件。');
  if (embedded) md.push('别的包预先打进自己文件里的 npm 包（比如 MathJax 的 mhchem 扩展里的 mhchemparser）也另列成组件。');
  md.push('');
  md.push(`The following third-party components are distributed with ${header.whatEn} under their own licenses.`);
  md.push(`This file is generated by \`${header.generator}\` from esbuild's metafile; do not edit it by hand.`);
  if (fonts) md.push('The Apache-2.0 license in MathJax\'s npm metadata covers only its JavaScript; the glyph data in its files is listed as separate components under the original fonts\' licenses.');
  if (embedded) md.push('npm packages that another package bundled into its own files (such as mhchemparser inside MathJax\'s mhchem extension) are also listed as separate components.');
  md.push('');
  md.push(TABLE_HEAD, '| --- | --- | --- | --- |');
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
  return md.join('\n') + '\n';
}

/** App 读的 JSON：生成器和组件列表，单行。 */
export function renderJson(generator, comps) {
  return JSON.stringify({ generator, components: comps }) + '\n';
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
    // esbuild会展开软链接，整文件复制则保留原路径。两者按同一实际包目录归并。
    const realDir = fs.realpathSync(path.resolve(o.root, dir));
    if (!byDir.has(realDir)) byDir.set(realDir, readComponent(realDir));
    const c = byDir.get(realDir);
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
      const dirs = new Set();
      for (const [input, { bytesInOutput }] of Object.entries(info.inputs)) {
        // 被摇树摇掉的模块不占产物字节，不算分发
        const dir = bytesInOutput > 0 ? packageDirOf(input) : null;
        if (dir) dirs.add(dir);
      }
      for (const dir of dirs) use(dir, file);
    }
  }
  for (const { dir, file } of o.copied || []) use(dir, file);

  const comps = [...byDir.values(), ...fonts.values(), ...embedded.values()].sort(compareComponents);
  const markdown = renderMarkdown(o, comps);
  const json = o.outJson ? renderJson(o.generator, comps) : undefined;
  const { problems } = checkNoticesText(markdown, json);
  if (problems.length) throw new Error(`第三方声明校验失败：${problems.join('、')}`);
  fs.writeFileSync(o.outMarkdown, markdown);
  if (o.outJson) fs.writeFileSync(o.outJson, json);
  return comps;
}

// MARK: - 离线校验（--check）

// 仓库里已提交的声明，路径相对仓库根目录。
export const DEFAULT_CHECK_TARGETS = [
  { markdown: 'Web/Preview/THIRD-PARTY-NOTICES.md', json: 'Web/Preview/dist/third-party-notices.json' },
  { markdown: 'spikes/03-language-service/dist/THIRD-PARTY-NOTICES.md' },
];
const REPO_ROOT = fileURLToPath(new URL('../', import.meta.url));

/**
 * 把生成的 Markdown 拆回开头说明里的三项和组件列表。只认生成规则排出来的样子，拆不开就抛错。
 * 表格不拆：组件的各项在后面每一节里都有，表格靠重新排一遍去比。
 */
export function parseNoticesMarkdown(md) {
  const lines = md.split('\n');
  const tableAt = lines.indexOf(TABLE_HEAD);
  if (lines[0] !== TITLE) throw new Error(`第一行应当是「${TITLE}」`);
  if (tableAt < 0) throw new Error('找不到组件表格的表头');
  const intro = lines.slice(0, tableAt);
  const pick = (re, what) => {
    for (const line of intro) {
      const m = re.exec(line);
      if (m) return m[1];
    }
    throw new Error(`开头的说明里找不到${what}`);
  };
  const header = {
    what: pick(/^下面这些第三方组件随(.+)一起分发，按各自的许可证提供，不属于斟酌（MDMdE）自己的 `GPL-3.0-only` 代码。$/, '中文的覆盖范围'),
    whatEn: pick(/^The following third-party components are distributed with (.+) under their own licenses\.$/, '英文的覆盖范围'),
    generator: pick(/^本文件由 `(.+)` 按 esbuild 的 metafile 生成，不要手改。$/, '生成它的脚本'),
  };

  let i = tableAt + 2;
  while (i < lines.length && lines[i].startsWith('| ')) i++;
  const comps = [];
  const at = (k) => `第 ${k + 1} 行`;
  while (!(i === lines.length - 1 && lines[i] === '') && i < lines.length) {
    if (lines[i] !== '' || lines[i + 1] !== '---' || lines[i + 2] !== '') throw new Error(`${at(i)}应当是分隔线，开始下一个组件`);
    i += 3;
    const heading = /^## (.+) (\S+)$/.exec(lines[i] ?? '');
    if (!heading) throw new Error(`${at(i)}应当是「## 名称 版本」`);
    i += 2;
    const lic = /^- 许可证：(.+?)(?:（原文 `(.+)`）)?$/.exec(lines[i] ?? '');
    if (!lic) throw new Error(`${at(i)}应当是「- 许可证：」`);
    i++;
    let homepage = '';
    if ((lines[i] ?? '').startsWith('- 来源：')) homepage = lines[i++].slice('- 来源：'.length);
    const files = /^- 所在文件：(.*)$/.exec(lines[i] ?? '');
    if (!files) throw new Error(`${at(i)}应当是「- 所在文件：」`);
    i++;
    const texts = [];
    while (i < lines.length - 1 && lines[i] === '' && lines[i + 1] !== '---') {
      const label = lines[i + 1];
      if (!label.endsWith('：') || lines[i + 2] !== '' || lines[i + 3] !== '````text') {
        throw new Error(`${at(i + 1)}应当是「文件名：」，后面空一行接「\`\`\`\`text」`);
      }
      const end = lines.indexOf('````', i + 4);
      if (end < 0) throw new Error(`${at(i + 3)}开始的许可证全文没有结束的「\`\`\`\`」`);
      texts.push({ file: label.slice(0, -1), text: lines.slice(i + 4, end).join('\n') });
      i = end + 1;
    }
    comps.push({
      name: heading[1],
      version: heading[2],
      license: lic[1],
      licenseExpression: lic[2] ?? lic[1],
      homepage,
      files: files[1] ? files[1].split('、') : [],
      texts,
    });
  }
  return { header, components: comps };
}

// 两段文字第一处不一样的行，写进问题说明
function firstDifference(actual, expected) {
  const a = actual.split('\n');
  const e = expected.split('\n');
  const show = (s) => (s === undefined ? '（没有这一行）' : `「${s.length > 60 ? `${s.slice(0, 60)}…` : s}」`);
  for (let k = 0; k < Math.max(a.length, e.length); k++) {
    if (a[k] !== e[k]) return `第 ${k + 1} 行是${show(a[k])}，按规则应当是${show(e[k])}`;
  }
  return '';
}

// 一个组件的许可证、所在文件和全文有没有问题
function componentProblems(c) {
  const id = `${c.name}@${c.version}`;
  const problems = [];
  const font = Object.values(FONTS).find((f) => f.name === c.name);
  if (font) {
    if (c.license !== font.license || c.licenseExpression !== font.license) {
      problems.push(`字体 ${id} 的许可证应当是 ${font.license}（FONTS），声明里写的是「${c.licenseExpression}」`);
    } else if (!ALLOWED_FONT_LICENSES.includes(c.license)) {
      problems.push(`字体 ${id} 的许可证「${c.license}」不在 AGENTS.md 第 5 条对字体放行的白名单里`);
    }
  } else {
    const { chosen, problem } = licenseChoice(id, c.licenseExpression);
    if (problem) problems.push(problem);
    else if (chosen !== c.license) problems.push(`${id} 的许可证按「${c.licenseExpression}」应当选 ${chosen}，声明里写的是 ${c.license}`);
    else {
      const mpl = mplProblem(id, chosen, c.texts);
      if (mpl) problems.push(mpl);
    }
  }
  if (c.files.length === 0 || c.files.some((f) => !f.trim())) problems.push(`${id} 没写所在文件`);
  if (c.texts.length === 0) problems.push(`${id} 没有许可证全文`);
  for (const t of c.texts) {
    if (!t.file.trim()) problems.push(`${id} 有一份许可证全文没写文件名`);
    else if (NOT_LICENSE_FILE.test(t.file)) problems.push(`${id} 把脚本 ${t.file} 当成了许可证`);
    if (!t.text.trim()) problems.push(`${id} 的 ${t.file || '许可证全文'} 是空的`);
  }
  return problems;
}

// JSON 和按 Markdown 排出来的哪里对不上
function jsonMismatch(json, generator, comps) {
  if (json.generator !== generator) return `generator 是「${json.generator}」，Markdown 里写的是「${generator}」`;
  const list = Array.isArray(json.components) ? json.components : [];
  if (list.length !== comps.length) return `JSON 有 ${list.length} 个组件，Markdown 有 ${comps.length} 个`;
  for (let k = 0; k < comps.length; k++) {
    const keys = new Set([...Object.keys(list[k] ?? {}), ...Object.keys(comps[k])]);
    for (const key of keys) {
      if (JSON.stringify(list[k]?.[key]) !== JSON.stringify(comps[k][key])) {
        return `第 ${k + 1} 个组件（${comps[k].name}@${comps[k].version}）的 ${key} 不一样`;
      }
    }
  }
  return '内容一样，排版和生成器写的不一样（应当是一行，末尾一个换行）';
}

/**
 * 离线校验一份声明的文字（Markdown，配套的 JSON 可省略）。
 * @returns {{components: Array<object>, problems: string[]}} problems 为空就是通过
 */
export function checkNoticesText(markdown, json) {
  let parsed;
  try {
    parsed = parseNoticesMarkdown(markdown);
  } catch (e) {
    return { components: [], problems: [`Markdown 拆不开：${e.message}`] };
  }
  const { header, components: comps } = parsed;
  const problems = [];
  if (comps.length === 0) problems.push('一个组件都没有');
  const expected = renderMarkdown(header, comps);
  if (expected !== markdown) problems.push(`Markdown 和生成规则排出来的不一样，是不是手改过：${firstDifference(markdown, expected)}`);
  const ids = new Set();
  for (const c of comps) {
    const id = `${c.name}@${c.version}`;
    if (ids.has(id)) problems.push(`${id} 列了两次`);
    ids.add(id);
  }
  for (let k = 1; k < comps.length; k++) {
    if (compareComponents(comps[k - 1], comps[k]) > 0) {
      problems.push(`组件没按名称排序：${comps[k - 1].name} 排在了 ${comps[k].name} 前面`);
      break;
    }
  }
  for (const c of comps) problems.push(...componentProblems(c));
  if (json !== undefined && renderJson(header.generator, comps) !== json) {
    let data;
    try {
      data = JSON.parse(json);
    } catch (e) {
      problems.push(`JSON 解析不了：${e.message}`);
    }
    if (data) problems.push(`JSON 和 Markdown 对不上：${jsonMismatch(data, header.generator, comps)}`);
  }
  return { components: comps, problems };
}

/** 读文件再校验。target.json 可省略。 */
export function checkNoticesFiles(target) {
  const markdown = fs.readFileSync(target.markdown, 'utf8');
  const json = target.json ? fs.readFileSync(target.json, 'utf8') : undefined;
  return checkNoticesText(markdown, json);
}

const USAGE = '用法：node scripts/third-party-notices.mjs --check [声明.md [声明.json]]…（不写文件就校验仓库里已提交的）';

// --check 后面的参数：每份 Markdown 后面可以跟它的 JSON
function checkTargets(args) {
  const targets = [];
  for (const arg of args) {
    if (/\.md$/i.test(arg)) targets.push({ markdown: arg });
    else if (/\.json$/i.test(arg)) {
      const last = targets.at(-1);
      if (!last || last.json) throw new Error(`${arg} 前面要先写它对应的 Markdown`);
      last.json = arg;
    } else {
      throw new Error(`不认识的参数「${arg}」`);
    }
  }
  if (targets.length > 0) return targets;
  return DEFAULT_CHECK_TARGETS.map((t) => ({
    markdown: path.join(REPO_ROOT, t.markdown),
    json: t.json && path.join(REPO_ROOT, t.json),
  }));
}

function main(args) {
  if (args[0] !== '--check') {
    console.error(USAGE);
    return 2;
  }
  let targets;
  try {
    targets = checkTargets(args.slice(1));
  } catch (e) {
    console.error(`${e.message}\n${USAGE}`);
    return 2;
  }
  let failed = false;
  for (const target of targets) {
    const shown = [target.markdown, target.json].filter(Boolean).map((p) => path.relative(process.cwd(), p) || p).join(' + ');
    let result;
    try {
      result = checkNoticesFiles(target);
    } catch (e) {
      result = { components: [], problems: [`读不了：${e.message}`] };
    }
    if (result.problems.length > 0) {
      failed = true;
      console.error(`✗ ${shown}`);
      for (const p of result.problems) console.error(`  - ${p}`);
    } else {
      console.log(`✓ ${shown}（${result.components.length} 个组件）`);
    }
  }
  return failed ? 1 : 0;
}

// 只有直接运行本文件时才执行：构建脚本 import 它（以后 node build.mjs --check 也会带着 --check）不能触发。
// 比真实路径：从软链接或 /tmp 这类本身是链接的目录运行时，import.meta.url 是解析过链接的路径。
function isMain() {
  if (!process.argv[1]) return false;
  try {
    return fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url);
  } catch {
    return false;
  }
}

if (isMain()) process.exitCode = main(process.argv.slice(2));
