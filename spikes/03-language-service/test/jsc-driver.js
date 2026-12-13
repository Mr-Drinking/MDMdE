// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 在真正的 JavaScriptCore 里运行同一个打包结果（Linux 上 WebKitGTK 的 jsc 命令行）。
// 用法（在本目录下）：
//   jsc test/jsc-driver.js                     默认开启 JIT
//   jsc --useJIT=false test/jsc-driver.js      关闭 JIT，与 iOS App 内的 JSContext 一致
load('test/make-workspace.js');
load('dist/mdls.js');

var N = 1000;
var W = makeWorkspace(N);
globalThis.MDLSHost = W.host;
MDLS.init({ rootUri: W.root });

var now = (typeof preciseTime === 'function') ? function () { return preciseTime() * 1000; } : function () { return Date.now(); };
function pad(s, n) { s = String(s); while (s.length < n) s += ' '; return s; }
function step(label, make, check) {
  return function () {
    var t0 = now();
    return make().then(function (r) {
      print(pad(label, 30) + (now() - t0).toFixed(1) + ' ms');
      if (check) check(r);
      return r;
    });
  };
}
function must(cond, msg) { if (!cond) throw new Error('断言失败：' + msg); }

var scratch = W.root + '/scratch.md';
print('笔记 ' + N + ' 篇，JavaScriptCore');

step('首次索引 + 标题搜索', function () { return MDLS.methods.workspaceSymbols({ query: '小节' }); },
  function (r) { must(r.length >= N, '标题数量'); })()
.then(step('路径补全', function () { return MDLS.methods.completions({ uri: scratch, line: 2, character: '路径补全：[a](./notes/'.length }); },
  function (r) { must(r.some(function (i) { return i.label === 'note-0.md'; }), '应包含 note-0.md'); }))
.then(step('标题锚点补全', function () { return MDLS.methods.completions({ uri: scratch, line: 4, character: '锚点补全：[b](#'.length }); },
  function (r) { must(r.length > 0, '应有锚点候选'); }))
.then(step('大纲', function () { return MDLS.methods.outline({ uri: W.root + '/notes/note-0.md' }); },
  function (r) { must(r[0].name === '# 笔记 0', '大纲首项是 ' + r[0].name); }))
.then(step('断链检查', function () { return MDLS.methods.diagnostics({ uri: scratch }); },
  function (r) { must(r.some(function (d) { return d.code === 'link.no-such-file'; }), '应报告断链'); }))
.then(function () {
  W.rename(W.root + '/notes/note-3.md', W.root + '/archive/note-3.md');
  MDLS.didDelete(W.root + '/notes/note-3.md');
  MDLS.didCreate(W.root + '/archive/note-3.md');
})
.then(step('移动文件后的引用修改', function () { return MDLS.methods.renameFiles({ renames: [{ oldUri: W.root + '/notes/note-3.md', newUri: W.root + '/archive/note-3.md' }] }); },
  function (r) {
    var n = 0; r.changes.forEach(function (c) { n += c.edits.length; });
    must(n >= 1, '应有引用修改');
    print('  → ' + r.changes.length + ' 个文件里的 ' + n + ' 处修改');
  }))
.then(function () { print('全部通过'); }, function (e) { print('失败：' + e + '\n' + (e && e.stack)); quit(1); });
