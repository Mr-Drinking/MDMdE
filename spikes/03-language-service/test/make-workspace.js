// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 生成一个内存里的测试工作区。普通脚本（不是模块），Node 的 vm 和 jsc 命令行都能直接加载。
// makeWorkspace(n) 返回 { root, files, host, rename(oldUri, newUri) }

function makeWorkspace(n) {
  var root = 'file:///ws';
  var files = {};        // uri -> 文本
  var dirs = {};         // 目录 uri -> { 名称: 是否目录 }

  function folderOf(i) {
    return i % 3 === 0 ? 'notes' : (i % 3 === 1 ? 'journal' : 'projects/alpha');
  }
  function rel(fromFolder, toPath) {
    var depth = fromFolder.split('/').length;
    var up = '';
    for (var d = 0; d < depth; d++) up += '../';
    return up + toPath;
  }
  function index(uri) {
    var rest = uri.slice(root.length + 1).split('/');
    var dir = root;
    for (var s = 0; s < rest.length; s++) {
      if (!dirs[dir]) dirs[dir] = {};
      dirs[dir][rest[s]] = s < rest.length - 1;
      dir = dir + '/' + rest[s];
    }
  }
  function rebuild() {
    dirs = {};
    for (var u in files) index(u);
  }
  function add(path, text) {
    files[root + '/' + encodeURI(path)] = text;
  }

  var filler = '';
  for (var f = 0; f < 40; f++) filler += '这是一段用来撑长度的正文。';

  for (var i = 0; i < n; i++) {
    var folder = folderOf(i);
    var j = (i * 7 + 3) % n;
    var k = (i * 13 + 5) % n;
    var text = '---\ntitle: 笔记 ' + i + '\n---\n\n# 笔记 ' + i + '\n\n'
      + '正文第一段，链接到[另一篇](' + rel(folder, folderOf(j) + '/note-' + j + '.md') + '#小节-a)'
      + '和[第三篇](' + rel(folder, folderOf(k) + '/note-' + k + '.md') + ')。\n\n'
      + '## 小节 A\n\n' + filler + '\n\n'
      + '## 小节 B\n\n![图](' + rel(folder, 'assets/pic-' + (i % 20) + '.png') + ')\n';
    add(folder + '/note-' + i + '.md', text);
  }
  for (var a = 0; a < 20; a++) add('assets/pic-' + a + '.png', '');
  add('notes/中文 笔记.md', '# 中文文件名\n\n回到[第一篇](./note-0.md)。\n');
  add('scratch.md', '# Scratch\n\n路径补全：[a](./notes/\n\n锚点补全：[b](#\n\n断链：[c](./missing.md)\n');
  rebuild();

  var host = {
    readFile: function (uri) {
      return Object.prototype.hasOwnProperty.call(files, uri) ? files[uri] : null;
    },
    listMarkdownFiles: function () {
      var out = [];
      for (var u in files) if (/\.md$/.test(u)) out.push(u);
      return out;
    },
    stat: function (uri) {
      if (Object.prototype.hasOwnProperty.call(files, uri)) return 1;
      var d = uri.replace(/\/$/, '');
      return dirs[d] ? 2 : 0;
    },
    readDirectory: function (uri) {
      var d = dirs[uri.replace(/\/$/, '')];
      var out = [];
      if (d) for (var name in d) out.push([decodeURIComponent(name), d[name]]);
      return out;
    }
  };

  return {
    root: root,
    files: files,
    host: host,
    rename: function (oldUri, newUri) {
      files[newUri] = files[oldUri];
      delete files[oldUri];
      rebuild();
    }
  };
}
