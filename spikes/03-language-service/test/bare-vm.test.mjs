// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 在「裸」的 V8 上下文里运行打包结果：没有 console、setTimeout、URL、process、require。
// 这模拟了 iOS 上 JSContext 的环境（除了引擎本身不同）。
// 用法：node test/bare-vm.test.mjs [笔记数量，默认 1000]
//      node --jitless test/bare-vm.test.mjs      关闭 JIT，粗略模拟 App 内的 JavaScriptCore
import vm from 'node:vm';
import fs from 'node:fs';
import assert from 'node:assert/strict';
import { performance } from 'node:perf_hooks';

const here = new URL('.', import.meta.url);
const N = Number(process.argv[2] || 1000);
const ctx = vm.createContext({});
vm.runInContext(fs.readFileSync(new URL('./make-workspace.js', here), 'utf8'), ctx);
vm.runInContext(fs.readFileSync(new URL('../dist/mdls.js', here), 'utf8'), ctx);
vm.runInContext(`var W = makeWorkspace(${N}); globalThis.MDLSHost = W.host; MDLS.init({ rootUri: W.root });`, ctx);

const run = (expr) => vm.runInContext(expr, ctx);
const timed = async (label, expr) => {
  const t0 = performance.now();
  const result = await run(expr);
  console.log(`${label.padEnd(34)} ${(performance.now() - t0).toFixed(1).padStart(8)} ms`);
  return result;
};
const jitless = process.execArgv.includes('--jitless');
console.log(`笔记 ${N} 篇，${jitless ? '关闭 JIT' : '开启 JIT'}（V8 ${process.versions.v8}）`);

// 1. 首次调用会索引整个工作区
const symbols = await timed('首次索引 + 工作区标题搜索', `MDLS.methods.workspaceSymbols({ query: '小节' })`);
assert.ok(symbols.length >= N, '应能搜到每篇笔记的小节标题');

// 2. 路径补全：scratch.md 第 3 行（从 0 数是 2）"路径补全：[a](./notes/" 的行尾
const line2 = '路径补全：[a](./notes/';
const paths = await timed('路径补全', `MDLS.methods.completions({ uri: W.root + '/scratch.md', line: 2, character: ${line2.length} })`);
const labels = paths.map((p) => p.label);
assert.ok(labels.includes('note-0.md'), '路径补全应包含 note-0.md，实际：' + labels.slice(0, 5));
assert.ok(labels.some((l) => l.includes('中文')), '路径补全应包含中文文件名');

// 3. 锚点补全："锚点补全：[b](#"
const line4 = '锚点补全：[b](#';
const anchors = await timed('标题锚点补全', `MDLS.methods.completions({ uri: W.root + '/scratch.md', line: 4, character: ${line4.length} })`);
assert.ok(anchors.some((a) => /scratch/i.test(a.label)), '应补全出本文件的标题锚点');

// 4. 大纲
const outline = await timed('大纲', `MDLS.methods.outline({ uri: W.root + '/notes/note-0.md' })`);
assert.equal(outline[0].name, '# 笔记 0');
assert.equal(outline[0].children.length, 2);

// 5. 断链诊断
const diags = await timed('断链检查', `MDLS.methods.diagnostics({ uri: W.root + '/scratch.md' })`);
assert.ok(diags.some((d) => d.code === 'link.no-such-file'), '应报告 missing.md 不存在');

// 6. 反向链接
const backlinks = await timed('反向链接', `MDLS.methods.fileReferences({ uri: W.root + '/notes/note-3.md' })`);
assert.ok(backlinks.length >= 1, 'note-3 应至少被一篇笔记引用');

// 7. 改名同步引用：把 notes/note-3.md 移到 archive/note-3.md
run(`W.rename(W.root + '/notes/note-3.md', W.root + '/archive/note-3.md');
     MDLS.didDelete(W.root + '/notes/note-3.md'); MDLS.didCreate(W.root + '/archive/note-3.md');`);
const rename = await timed('移动文件后的引用修改', `MDLS.methods.renameFiles({ renames: [{ oldUri: W.root + '/notes/note-3.md', newUri: W.root + '/archive/note-3.md' }] })`);
const editCount = rename.changes.reduce((sum, c) => sum + c.edits.length, 0);
assert.ok(editCount >= 1, '应产生至少一处引用修改');
assert.ok(rename.changes.some((c) => c.edits.some((e) => e.newText.includes('archive/note-3.md'))), '新路径应指向 archive/');
console.log(`  → ${rename.changes.length} 个文件里的 ${editCount} 处修改，例如：${rename.changes[0].edits[0].newText}`);

// 8. 统一入口（原生宿主用的字符串接口）
const viaCall = await new Promise((resolve, reject) => {
  ctx.__cb = (err, json) => (err ? reject(new Error(err)) : resolve(JSON.parse(json)));
  run(`MDLS.call('outline', JSON.stringify({ uri: W.root + '/scratch.md' }), __cb)`);
});
assert.equal(viaCall[0].name, '# Scratch');

console.log('全部通过');
