// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

test('预览构建只复制指定资源，--check查出差异且不改写产物', (t) => {
  // 在独立副本里改产物，顺便覆盖路径里有空格和中文、从别处执行的情况。
  const root = fileURLToPath(new URL('..', import.meta.url));
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'mdmde-preview-test-'));
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }));
  const preview = path.join(tmp, 'Web', '预览 前端');
  const file = (name) => path.join(preview, name);
  fs.mkdirSync(preview, { recursive: true });
  fs.symlinkSync(path.resolve(root, '../../scripts'), path.join(tmp, 'scripts'), 'dir');
  fs.symlinkSync(path.join(root, 'node_modules'), file('node_modules'), 'dir');
  for (const name of ['build.mjs', 'src', 'public']) {
    fs.cpSync(path.join(root, name), file(name), { recursive: true });
  }
  fs.writeFileSync(file('public/debug.txt'), '只用于测试');
  const run = (...args) => spawnSync(process.execPath, [file('build.mjs'), ...args], { cwd: tmp, encoding: 'utf8' });
  const build = run();
  assert.equal(build.status, 0, build.stderr);
  assert.deepEqual(fs.readdirSync(file('dist')).sort(),
    ['index.html', 'preview.css', 'preview.js', 'third-party-notices.json', 'vendor']);
  const manifest = JSON.parse(fs.readFileSync(file('dist/third-party-notices.json'), 'utf8'));
  assert.equal(manifest.generator, 'Web/Preview/build.mjs');
  for (const component of manifest.components) {
    for (const name of component.files) assert.ok(fs.statSync(file('dist/' + name)).isFile(), name);
  }
  const notices = 'THIRD-PARTY-NOTICES.md';
  const css = 'dist/vendor/github-markdown.css';
  const extra = 'dist/vendor/多余.txt';
  const missing = 'dist/index.html';
  const check = run('--check');
  assert.equal(check.status, 0, check.stderr);

  fs.appendFileSync(file(notices), '手改');
  fs.writeFileSync(file(css), '改过的样式');
  fs.writeFileSync(file(extra), '多余');
  fs.unlinkSync(file(missing));
  // 在不区分大小写的卷上，逐个按路径打开也能成功，必须核对真实目录项。
  fs.renameSync(file('dist/preview.css'), file('dist/Preview.css'));
  const mismatch = run('--check');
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
