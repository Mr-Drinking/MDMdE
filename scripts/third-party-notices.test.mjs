// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 第三方声明脚本的测试：MPL-2.0 的 Exhibit B 判定、npm 包不能用只对字体放行的许可证、离线 --check 入口。
// 只用 Node 自带的模块，不需要 node_modules。用法：node --test scripts/third-party-notices.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  APPROVED_MPL_NO_EXHIBIT_B, DEFAULT_CHECK_TARGETS, checkNoticesText, hasExhibitBNotice,
  parseNoticesMarkdown, renderJson, renderMarkdown, writeThirdPartyNotices,
} from './third-party-notices.mjs';

const script = fileURLToPath(new URL('third-party-notices.mjs', import.meta.url));
const repo = fileURLToPath(new URL('../', import.meta.url));
// 标准的 MPL-2.0 全文，原样取自 npm 包 dompurify@3.5.1 的 LICENSE-MPL
const mpl = fs.readFileSync(new URL('fixtures/MPL-2.0.txt', import.meta.url), 'utf8');
// 真正宣告 Exhibit B 生效的那句话，照 MPL-2.0 正文里模板的样子折行
const notice = 'This Source Code Form is "Incompatible With Secondary Licenses", as\ndefined by the Mozilla Public License, v. 2.0.';
const preview = {
  markdown: path.join(repo, DEFAULT_CHECK_TARGETS[0].markdown),
  json: path.join(repo, DEFAULT_CHECK_TARGETS[0].json),
};

const run = (args, cwd = repo) => spawnSync(process.execPath, args, { cwd, encoding: 'utf8' });

function tempDir(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mdmde-notices-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

// 在临时目录里假造一个 npm 包，当成整文件复制进产物，生成声明
function generate(t, pkg, files) {
  const root = tempDir(t);
  const dir = path.join(root, 'node_modules', pkg.name);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'package.json'), JSON.stringify({ version: '1.0.0', ...pkg }));
  for (const [file, text] of Object.entries(files)) fs.writeFileSync(path.join(dir, file), text);
  const out = { markdown: path.join(root, 'NOTICES.md'), json: path.join(root, 'notices.json') };
  writeThirdPartyNotices({
    root,
    bundles: [],
    copied: [{ dir: `node_modules/${pkg.name}`, file: 'vendor/x.js' }],
    what: '测试产物',
    whatEn: 'the test output',
    generator: 'scripts/third-party-notices.test.mjs',
    outMarkdown: out.markdown,
    outJson: out.json,
  });
  return out;
}

test('标准 MPL-2.0 全文自带的 Exhibit B 模板不算声明', () => {
  assert.ok(mpl.startsWith('Mozilla Public License Version 2.0\n'));
  assert.ok(mpl.includes('Exhibit B - "Incompatible With Secondary Licenses" Notice'));
  // 原先按这两个词拦，标准全文一定命中
  assert.match(mpl, /exhibit\s+b|incompatible\s+with\s+secondary\s+licenses/i);
  assert.equal(hasExhibitBNotice(mpl), false);
  // 换成 CRLF、重新折行、标题写成 Markdown 都一样
  assert.equal(hasExhibitBNotice(mpl.replace(/\n/g, '\r\n')), false);
  assert.equal(hasExhibitBNotice(mpl.replace(/\s+/g, ' ')), false);
  assert.equal(hasExhibitBNotice(mpl.replace('Exhibit B - ', '## Exhibit B - ')), false);
});

test('附上的 Exhibit B 声明认得出来：折行、注释前缀、弯引号、附在全文前后', () => {
  assert.equal(hasExhibitBNotice(notice), true);
  assert.equal(hasExhibitBNotice(notice.replace(/\s+/g, ' ')), true);
  // 源文件头，折行落在引号里面
  assert.equal(hasExhibitBNotice('/* This Source Code Form is "Incompatible With\n * Secondary Licenses", as defined by the Mozilla Public License, v. 2.0. */'), true);
  assert.equal(hasExhibitBNotice('# This Source Code Form is\n# "Incompatible With Secondary Licenses", as defined by\n# the Mozilla Public License, v. 2.0.'), true);
  assert.equal(hasExhibitBNotice('This Source Code Form is “Incompatible With Secondary Licenses,” as defined by the Mozilla Public License, v. 2.0.'), true);
  assert.equal(hasExhibitBNotice(`${mpl}\n\n${notice}`), true);
  assert.equal(hasExhibitBNotice(`${notice}\n\n${mpl}`), true);
  // 带标题的模板只当一处是正文，再附一次就算声明
  assert.equal(hasExhibitBNotice(`${mpl}\n\n${mpl.slice(mpl.indexOf('Exhibit B - '))}`), true);
});

test('生成声明：选用 MPL-2.0 的包，附了 Exhibit B 或没经人工确认都构建失败', (t) => {
  // 标准全文：失败的原因是还没人工确认，不是 Exhibit B
  assert.throws(
    () => generate(t, { name: 'mpl-pkg', license: 'MPL-2.0' }, { LICENSE: mpl }),
    (e) => /APPROVED_MPL_NO_EXHIBIT_B/.test(e.message) && !/附了 Exhibit B/.test(e.message),
  );
  // 人工确认过就通过，生成的声明也过得了离线校验
  APPROVED_MPL_NO_EXHIBIT_B['mpl-pkg@1.0.0'] = { checked: '2026-12-16', note: '测试用' };
  t.after(() => delete APPROVED_MPL_NO_EXHIBIT_B['mpl-pkg@1.0.0']);
  const out = generate(t, { name: 'mpl-pkg', license: 'MPL-2.0' }, { LICENSE: mpl });
  const result = checkNoticesText(fs.readFileSync(out.markdown, 'utf8'), fs.readFileSync(out.json, 'utf8'));
  assert.deepEqual(result.problems, []);
  assert.equal(result.components[0].license, 'MPL-2.0');
  // 确认过也不行：许可证文件里附了声明
  assert.throws(() => generate(t, { name: 'mpl-pkg', license: 'MPL-2.0' }, { LICENSE: mpl, NOTICE: notice }), /NOTICE 附了 Exhibit B/);
  // SPDX 标识直接写明带 Exhibit B
  assert.throws(
    () => generate(t, { name: 'mpl-pkg', license: 'MPL-2.0-no-copyleft-exception' }, { LICENSE: mpl }),
    /带 Exhibit B 的 MPL-2.0/,
  );
  // 双许可选了 Apache-2.0，MPL 那一边附的声明管不到（DOMPurify 就是这样选的）
  const dual = generate(t, { name: 'dual-pkg', license: '(MPL-2.0 OR Apache-2.0)' }, {
    LICENSE: 'Apache License, Version 2.0',
    'LICENSE-MPL': `${mpl}\n\n${notice}`,
  });
  assert.equal(JSON.parse(fs.readFileSync(dual.json, 'utf8')).components[0].license, 'Apache-2.0');
});

test('生成声明：npm 包声明成只对字体放行的 OFL-1.1、LPPL-1.3c 也构建失败', (t) => {
  for (const license of ['OFL-1.1', 'LPPL-1.3c']) {
    assert.throws(
      () => generate(t, { name: 'font-pkg', license }, { LICENSE: 'SIL Open Font License' }),
      new RegExp(`「${license}」不在 AGENTS.md 第 5 条的白名单里`),
    );
  }
});

test('生成声明：同一个包的真实路径和软链接共用一项，保留两处用途', (t) => {
  const root = tempDir(t);
  const modules = path.join(root, 'shared/node_modules');
  const pkg = path.join(modules, 'example');
  fs.mkdirSync(pkg, { recursive: true });
  fs.writeFileSync(path.join(pkg, 'package.json'), JSON.stringify({ name: 'example', version: '1.0.0', license: 'MIT' }));
  fs.writeFileSync(path.join(pkg, 'LICENSE'), 'MIT License');
  const link = path.join(root, 'node_modules');
  fs.symlinkSync(modules, link, 'dir');

  const inputs = { 'shared/node_modules/example/index.js': { bytesInOutput: 1 } };
  const options = {
    root,
    bundles: [{ metafile: { outputs: { 'dist/preview.js': { inputs } } } }],
    copied: [{ dir: 'node_modules/example', file: 'preview.css' }],
    what: '测试产物', whatEn: 'the test output', generator: 'test',
    outMarkdown: path.join(root, 'NOTICES.md'),
  };
  const components = writeThirdPartyNotices(options);
  assert.deepEqual(components.map((c) => c.files), [['preview.js', 'preview.css']]);

  // 换成另一份同名同版本的包，不能跳过独立核对或写出重复的组件标识。
  const original = fs.readFileSync(options.outMarkdown);
  fs.unlinkSync(link);
  fs.cpSync(modules, link, { recursive: true });
  assert.throws(() => writeThirdPartyNotices(options), /example@1\.0\.0 列了两次/);
  assert.deepEqual(fs.readFileSync(options.outMarkdown), original);
});

test('生成声明：组件排序不跟着系统语言环境变（丹麦语环境下 aa 照样排在 b 前面）', (t) => {
  const root = tempDir(t);
  for (const name of ['b-pkg', 'aa-pkg']) {
    const dir = path.join(root, 'node_modules', name);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'package.json'), JSON.stringify({ name, version: '1.0.0', license: 'MIT' }));
    fs.writeFileSync(path.join(dir, 'LICENSE'), 'MIT License');
  }
  const out = path.join(root, 'NOTICES.md');
  const child = path.join(root, 'generate.mjs');
  fs.writeFileSync(child, [
    `import { writeThirdPartyNotices } from ${JSON.stringify(pathToFileURL(script).href)};`,
    `writeThirdPartyNotices(${JSON.stringify({
      root,
      bundles: [],
      copied: [{ dir: 'node_modules/b-pkg', file: 'x.js' }, { dir: 'node_modules/aa-pkg', file: 'x.js' }],
      what: '测试产物',
      whatEn: 'the test output',
      generator: 'test',
      outMarkdown: out,
    })});`,
  ].join('\n'));
  const r = spawnSync(process.execPath, [child], { encoding: 'utf8', env: { ...process.env, LANG: 'da_DK.UTF-8', LC_ALL: 'da_DK.UTF-8' } });
  assert.equal(r.status, 0, r.stderr);
  const md = fs.readFileSync(out, 'utf8');
  assert.ok(md.indexOf('## aa-pkg 1.0.0') < md.indexOf('## b-pkg 1.0.0'), md);
});

test('--check 不带文件：校验仓库里已提交的声明', () => {
  const r = run([script, '--check']);
  assert.equal(r.status, 0, r.stderr);
  for (const target of DEFAULT_CHECK_TARGETS) assert.ok(r.stdout.includes(`✓ ${target.markdown}`), r.stdout);
});

test('离线校验查得出手改、白名单、空全文、排序、重复和 Markdown 与 JSON 不一致', () => {
  const md = fs.readFileSync(preview.markdown, 'utf8');
  const json = fs.readFileSync(preview.json, 'utf8');
  assert.deepEqual(checkNoticesText(md, json).problems, []);
  const { header, components } = parseNoticesMarkdown(md);
  const problemsOf = (comps) => checkNoticesText(renderMarkdown(header, comps)).problems.join('\n');
  const edit = (k, change) => components.map((c, i) => (i === k ? { ...c, ...change } : c));
  const dompurify = components.findIndex((c) => c.name === 'dompurify');
  const ams = components.findIndex((c) => c.name.startsWith('AMS msam10'));
  assert.ok(dompurify >= 0 && ams >= 0);

  // 手改过 Markdown：表格里的版本和下面那一节对不上
  const row = '| [dompurify](https://github.com/cure53/DOMPurify) | 3.5.1 |';
  assert.ok(md.includes(row));
  assert.match(checkNoticesText(md.replace(row, row.replace('3.5.1', '3.5.2'))).problems.join('\n'), /是不是手改过：第 \d+ 行是「\| \[dompurify\]/);
  // 白名单外的许可证、npm 包用只对字体放行的、字体的许可证和 FONTS 对不上、双许可选错了那一项、选用 MPL-2.0 且附了声明
  assert.match(problemsOf(edit(0, { license: 'GPL-3.0-only', licenseExpression: 'GPL-3.0-only' })), /「GPL-3\.0-only」不在 AGENTS\.md 第 5 条的白名单里/);
  assert.match(problemsOf(edit(0, { license: 'OFL-1.1', licenseExpression: 'OFL-1.1' })), /「OFL-1\.1」不在 AGENTS\.md 第 5 条的白名单里/);
  assert.match(problemsOf(edit(ams, { license: 'MIT', licenseExpression: 'MIT' })), /字体 AMS msam10.*应当是 OFL-1\.1/);
  assert.match(problemsOf(edit(dompurify, { license: 'MPL-2.0' })), /应当选 Apache-2\.0，声明里写的是 MPL-2\.0/);
  assert.match(
    problemsOf(edit(0, { license: 'MPL-2.0', licenseExpression: 'MPL-2.0', texts: [{ file: 'LICENSE', text: `${notice}\n\n${mpl}` }] })),
    /LICENSE 附了 Exhibit B/,
  );
  // 全文是空的、没有全文、没写所在文件、把脚本当成许可证
  assert.match(problemsOf(edit(0, { texts: [{ file: 'LICENSE', text: '' }] })), /LICENSE 是空的/);
  assert.match(problemsOf(edit(0, { texts: [] })), /没有许可证全文/);
  assert.match(problemsOf(edit(0, { files: [] })), /没写所在文件/);
  assert.match(problemsOf(edit(0, { texts: [{ file: 'license-update.mjs', text: 'x' }] })), /把脚本 license-update\.mjs 当成了许可证/);
  // 排序乱了、同一个组件列了两次
  assert.match(problemsOf([components[1], components[0], ...components.slice(2)]), /没按名称排序/);
  assert.match(problemsOf([components[0], ...components]), /列了两次/);
  // Markdown 和 JSON 对不上
  assert.match(
    checkNoticesText(md, renderJson(header.generator, edit(0, { version: '9.9.9' }))).problems.join('\n'),
    /第 1 个组件（@braintree\/sanitize-url@7\.1\.2）的 version 不一样/,
  );
  assert.match(checkNoticesText(md, renderJson('别的脚本', components)).problems.join('\n'), /generator 是「别的脚本」/);
  assert.match(checkNoticesText(md, JSON.stringify(JSON.parse(json), null, 2)).problems.join('\n'), /排版和生成器写的不一样/);
  assert.match(checkNoticesText(md, '{').problems.join('\n'), /JSON 解析不了/);
  assert.match(checkNoticesText('随便写的说明\n').problems.join('\n'), /Markdown 拆不开：第一行应当是/);
});

test('--check 的参数和退出码：JSON 跟在对应的 Markdown 后面，有问题是 1，用法不对是 2', (t) => {
  const dir = tempDir(t);
  const { header, components } = parseNoticesMarkdown(fs.readFileSync(preview.markdown, 'utf8'));
  const bad = path.join(dir, 'bad.md');
  fs.writeFileSync(bad, renderMarkdown(header, components.map((c, i) => (i === 0 ? { ...c, texts: [{ file: 'LICENSE', text: '' }] } : c))));

  const r = run([script, '--check', preview.markdown, preview.json, bad]);
  assert.equal(r.status, 1);
  assert.match(r.stdout, /✓ .*THIRD-PARTY-NOTICES\.md \+ .*third-party-notices\.json（\d+ 个组件）/);
  assert.match(r.stderr, /✗ .*bad\.md\n {2}- .*LICENSE 是空的/);
  const missing = run([script, '--check', path.join(dir, 'missing.md')]);
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /读不了/);

  for (const args of [[], ['--check', preview.json], ['--check', preview.markdown, preview.json, preview.json], ['--check', 'notes.txt']]) {
    const usage = run([script, ...args]);
    assert.equal(usage.status, 2, args.join(' '));
    assert.match(usage.stderr, /用法：/);
  }
});

test('只有直接运行才执行 --check：被 import 时不执行，从软链接运行照样执行', (t) => {
  const dir = tempDir(t);
  // 构建脚本 import 它、自己带着 --check（node Web/Preview/build.mjs --check）
  const importer = path.join(dir, 'build.mjs');
  fs.writeFileSync(importer, `import ${JSON.stringify(pathToFileURL(script).href)};\nconsole.log('imported');\n`);
  const imported = run([importer, '--check'], dir);
  assert.equal(imported.status, 0, imported.stderr);
  assert.equal(imported.stdout, 'imported\n');
  assert.equal(imported.stderr, '');
  // 从软链接运行（macOS 的临时目录本身也在链接后面）：按真实路径比，照样执行
  const link = path.join(dir, 'notices.mjs');
  fs.symlinkSync(script, link);
  const linked = run([link, '--check'], dir);
  assert.equal(linked.status, 0, linked.stderr);
  assert.match(linked.stdout, /✓ .*THIRD-PARTY-NOTICES\.md/);
});
