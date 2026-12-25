// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { checkNoticesFiles } from '../../../scripts/third-party-notices.mjs';

const root = fs.realpathSync(fileURLToPath(new URL('..', import.meta.url)));
const notices = 'THIRD-PARTY-NOTICES.md';
const manifest = 'dist/third-party-notices.json';

// 在独立副本里改产物。外部依赖与样例用软链接，入口另有一条深度不同的路径。
function fixture(t) {
  const tmp = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'mdmde-preview-test-'));
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }));
  const repo = path.join(tmp, '仓库');
  const alias = path.join(tmp, '路径', '别名');
  const preview = path.join('Web', '预览 前端');
  const file = (name) => path.join(repo, preview, name);
  fs.mkdirSync(file('test'), { recursive: true });
  fs.mkdirSync(path.dirname(alias));
  fs.symlinkSync(repo, alias, 'dir');
  for (const name of ['scripts', 'samples']) {
    fs.symlinkSync(path.resolve(root, '../..', name), path.join(repo, name), 'dir');
  }
  fs.symlinkSync(path.join(root, 'node_modules'), file('node_modules'), 'dir');
  for (const name of ['build.mjs', 'src', 'public', 'test/verify.mjs']) {
    fs.cpSync(path.join(root, name), file(name), { recursive: true });
  }
  const build = (...args) => spawnSync(process.execPath, [file('build.mjs'), ...args], {
    cwd: tmp, env: { ...process.env, TMPDIR: tmp }, encoding: 'utf8',
  });
  return { tmp, file, build, linked: path.join(alias, preview) };
}

test('预览构建只复制指定资源，软链接依赖生成的两份声明与仓库一致', (t) => {
  const { file, build } = fixture(t);
  fs.writeFileSync(file('public/debug.txt'), '只用于测试');
  const result = build();
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(fs.readdirSync(file('dist')).sort(),
    ['index.html', 'links.js', 'preview.css', 'preview.js', 'third-party-notices.json', 'vendor']);
  const { problems, components } = checkNoticesFiles({ markdown: file(notices), json: file(manifest) });
  assert.deepEqual(problems, []);
  assert.equal(JSON.parse(fs.readFileSync(file(manifest), 'utf8')).generator, 'Web/Preview/build.mjs');
  for (const component of components) {
    for (const name of component.files) assert.ok(fs.statSync(file('dist/' + name)).isFile(), name);
  }
  const parser = components.find((component) => component.name === 'markdown-it');
  assert.deepEqual(parser.files, ['preview.js', 'links.js'], '每个打包出来的脚本都要列进声明');
  for (const name of [notices, manifest]) {
    assert.ok(fs.readFileSync(file(name)).equals(fs.readFileSync(path.join(root, name))), name);
  }
});

test('--check查出差异且不改写产物', (t) => {
  const { file, build } = fixture(t);
  const result = build();
  assert.equal(result.status, 0, result.stderr);
  const css = 'dist/vendor/github-markdown.css';
  const extra = 'dist/vendor/多余.txt';
  const missing = 'dist/index.html';
  const check = build('--check');
  assert.equal(check.status, 0, check.stderr);

  fs.appendFileSync(file(notices), '手改');
  fs.writeFileSync(file(css), '改过的样式');
  fs.writeFileSync(file(extra), '多余');
  fs.unlinkSync(file(missing));
  // 在不区分大小写的卷上，逐个按路径打开也能成功，必须核对真实目录项。
  fs.renameSync(file('dist/preview.css'), file('dist/Preview.css'));
  const mismatch = build('--check');
  assert.equal(mismatch.status, 1);
  for (const name of [notices, css, extra, missing, 'dist/preview.css', 'dist/Preview.css']) {
    assert.ok(mismatch.stderr.includes(name), mismatch.stderr);
  }
  assert.ok(fs.readFileSync(file(notices), 'utf8').endsWith('手改'));
  assert.equal(fs.readFileSync(file(css), 'utf8'), '改过的样式');
  assert.equal(fs.readFileSync(file(extra), 'utf8'), '多余');
  assert.equal(fs.existsSync(file(missing)), false);
  assert.ok(fs.readdirSync(file('dist')).includes('Preview.css'));
});

test('--check从软链接启动时支持相对TMPDIR，临时产物不落进源码目录', (t) => {
  const { tmp, file, linked } = fixture(t);
  for (const name of ['dist', notices]) {
    fs.cpSync(path.join(root, name), file(name), { recursive: true });
  }
  const temp = '临 时 目录';
  fs.mkdirSync(path.join(tmp, temp));
  const result = spawnSync(process.execPath, ['--preserve-symlinks-main', path.join(linked, 'build.mjs'), '--check'], {
    cwd: tmp, env: { ...process.env, TMPDIR: temp }, encoding: 'utf8',
  });
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(fs.readdirSync(path.join(tmp, temp)), []);
  assert.equal(fs.existsSync(file(temp)), false);
});

test('构建中途失败保留上次输出，不留下半套资源', (t) => {
  const { file, build } = fixture(t);
  fs.mkdirSync(file('dist'));
  fs.writeFileSync(file('dist/index.html'), '旧页面');
  fs.writeFileSync(file(notices), '旧声明');
  fs.unlinkSync(file('public/index.html'));
  const before = fs.readdirSync(file(''));
  const result = build();
  assert.equal(result.status, 1);
  assert.match(result.stderr, /index\.html/);
  assert.deepEqual(fs.readdirSync(file('')), before);
  assert.deepEqual(fs.readdirSync(file('dist')), ['index.html']);
  assert.equal(fs.readFileSync(file('dist/index.html'), 'utf8'), '旧页面');
  assert.equal(fs.readFileSync(file(notices), 'utf8'), '旧声明');
});

test('声明无法替换时还原旧资源目录', (t) => {
  const { file, build } = fixture(t);
  fs.mkdirSync(file('dist'));
  fs.writeFileSync(file('dist/index.html'), '旧页面');
  fs.mkdirSync(file(notices));
  const before = fs.readdirSync(file(''));
  const result = build();
  assert.equal(result.status, 1);
  assert.match(result.stderr, /THIRD-PARTY-NOTICES/);
  assert.ok(fs.statSync(file(notices)).isDirectory());
  assert.deepEqual(fs.readdirSync(file('')), before);
  assert.deepEqual(fs.readdirSync(file('dist')), ['index.html']);
  assert.equal(fs.readFileSync(file('dist/index.html'), 'utf8'), '旧页面');
});

test('演示服务允许链接的仓库、资源和样例，拒绝越界读取', async (t) => {
  const { file, linked } = fixture(t);
  fs.symlinkSync(path.join(root, 'dist'), file('dist'), 'dir');
  const server = spawn(process.execPath, ['--preserve-symlinks-main', path.join(linked, 'test/verify.mjs'), '--serve'],
    { stdio: ['ignore', 'pipe', 'inherit'] });
  t.after(async () => {
    if (server.kill()) await once(server, 'exit');
  });
  const [line] = await once(server.stdout, 'data', { signal: AbortSignal.timeout(10000) });
  const origin = line.toString().match(/http:\/\/127\.0\.0\.1:\d+/)[0];
  for (const name of ['demo.html', 'index.html', 'samples/gfm-kitchen-sink.md', 'samples/assets/sample.svg']) {
    const res = await fetch(origin + '/' + name);
    assert.equal(res.status, 200, name);
    await res.body.cancel();
  }
  for (const name of ['samples/', 'samples/..%2fWeb/Preview/build.mjs', notices, '%xx']) {
    assert.equal((await fetch(origin + '/' + name)).status, 404, name);
  }
});
