/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// 链接语言服务的桥接层：把 vscode-markdown-languageservice 包成一个不依赖 Node / 浏览器全局对象的脚本。
// 宿主（Swift 的 JSContext、隐藏的 WKWebView，或测试脚本）只需提供 globalThis.MDLSHost 的四个同步函数：
//   readFile(uri)          -> string | null
//   listMarkdownFiles()    -> string[]            工作区内全部 Markdown 文件的 URI
//   stat(uri)              -> 0 不存在 | 1 文件 | 2 文件夹
//   readDirectory(uri)     -> [[name, isDirectory], ...]
// URI 一律是 URI.parse(x).toString() 的规范形式（非 ASCII 字符按百分号编码）。

import {
  createLanguageService,
  githubSlugifier,
  DiagnosticLevel,
  LogLevel,
} from 'vscode-markdown-languageservice';
import MarkdownIt from 'markdown-it';
import frontMatter from 'markdown-it-front-matter';
import { TextDocument } from 'vscode-languageserver-textdocument';
import { URI } from 'vscode-uri';

class Emitter {
  constructor() {
    this._listeners = new Set();
    this.event = (listener, thisArg, disposables) => {
      const fn = thisArg ? listener.bind(thisArg) : listener;
      this._listeners.add(fn);
      const disposable = { dispose: () => { this._listeners.delete(fn); } };
      if (Array.isArray(disposables)) disposables.push(disposable);
      return disposable;
    };
  }
  fire(value) {
    for (const fn of Array.from(this._listeners)) fn(value);
  }
}

const NoneToken = Object.freeze({
  isCancellationRequested: false,
  onCancellationRequested: () => ({ dispose() {} }),
});

const canon = (u) => (typeof u === 'string' ? URI.parse(u) : u).toString();

class HostWorkspace {
  constructor(rootUri, host) {
    this._root = URI.parse(rootUri);
    this._host = host;
    this._docs = new Map();
    this._onChange = new Emitter();
    this._onCreate = new Emitter();
    this._onDelete = new Emitter();
    this.onDidChangeMarkdownDocument = this._onChange.event;
    this.onDidCreateMarkdownDocument = this._onCreate.event;
    this.onDidDeleteMarkdownDocument = this._onDelete.event;
  }
  get workspaceFolders() { return [this._root]; }

  async getAllMarkdownDocuments() {
    const out = [];
    for (const u of this._host.listMarkdownFiles()) {
      const d = this._open(canon(u));
      if (d) out.push(d);
    }
    return out;
  }
  hasMarkdownDocument(resource) {
    const k = canon(resource);
    return this._docs.has(k) || this._host.stat(k) === 1;
  }
  async openMarkdownDocument(resource) { return this._open(canon(resource)); }
  async stat(resource) {
    const s = this._host.stat(canon(resource));
    return s === 0 || s == null ? undefined : { isDirectory: s === 2 };
  }
  async readDirectory(resource) {
    const entries = this._host.readDirectory(canon(resource)) || [];
    return entries.map((e) => [e[0], { isDirectory: !!e[1] }]);
  }

  _open(k) {
    let d = this._docs.get(k);
    if (d) return d;
    const text = this._host.readFile(k);
    if (text == null) return undefined;
    d = TextDocument.create(k, 'markdown', 1, text);
    this._docs.set(k, d);
    return d;
  }

  // 宿主在文件变化后调用。text 省略时回调 readFile 读取。
  didChange(uri, text) {
    const k = canon(uri);
    const old = this._docs.get(k);
    const content = text != null ? text : this._host.readFile(k);
    if (content == null) return;
    const d = TextDocument.create(k, 'markdown', (old ? old.version : 0) + 1, content);
    this._docs.set(k, d);
    (old ? this._onChange : this._onCreate).fire(d);
  }
  didCreate(uri) {
    const k = canon(uri);
    this._docs.delete(k);
    const d = this._open(k);
    if (d) this._onCreate.fire(d);
  }
  didDelete(uri) {
    const k = canon(uri);
    this._docs.delete(k);
    this._onDelete.fire(URI.parse(k));
  }
}

let workspace = null;
let service = null;

// 必须识别 YAML 头，否则「title: … 加 ---」会被当成 Setext 二级标题混进大纲。
const markdownIt = MarkdownIt({ html: true }).use(frontMatter, () => {});
const parser = {
  slugifier: githubSlugifier,
  tokenize: async (document) => markdownIt.parse(document.getText(), {}),
};
const logger = { level: LogLevel.Off, log() {} };

const diagnosticOptions = {
  validateReferences: DiagnosticLevel.warning,
  validateFragmentLinks: DiagnosticLevel.warning,
  validateFileLinks: DiagnosticLevel.warning,
  validateMarkdownFileLinkFragments: DiagnosticLevel.warning,
  validateUnusedLinkDefinitions: DiagnosticLevel.hint,
  validateDuplicateLinkDefinitions: DiagnosticLevel.warning,
  ignoreLinks: [],
};

async function open(uri) {
  const d = await workspace.openMarkdownDocument(URI.parse(uri));
  if (!d) throw new Error('document not found: ' + uri);
  return d;
}

function flattenEdit(edit) {
  const out = [];
  if (edit.changes) {
    for (const uri of Object.keys(edit.changes)) out.push({ uri, edits: edit.changes[uri] });
  }
  if (edit.documentChanges) {
    for (const c of edit.documentChanges) {
      if (c.textDocument && c.edits) out.push({ uri: c.textDocument.uri, edits: c.edits });
    }
  }
  return out;
}

const methods = {
  // 路径、标题锚点、引用式链接的补全
  async completions({ uri, line, character }) {
    const items = await service.getCompletionItems(
      await open(uri), { line, character },
      { includeWorkspaceHeaderCompletions: 'onDoubleHash' }, NoneToken);
    return items.map((i) => ({
      label: typeof i.label === 'string' ? i.label : i.label.label,
      kind: i.kind,
      detail: i.detail,
      insertText: i.insertText,
      filterText: i.filterText,
      sortText: i.sortText,
      textEdit: i.textEdit,
      additionalTextEdits: i.additionalTextEdits,
    }));
  },
  // 文件或文件夹改名、移动之后调用，返回需要同步修改的引用
  async renameFiles({ renames }) {
    const result = await service.getRenameFilesInWorkspaceEdit(
      renames.map((r) => ({ oldUri: URI.parse(r.oldUri), newUri: URI.parse(r.newUri) })), NoneToken);
    if (!result) return { participating: [], changes: [] };
    return {
      participating: result.participatingRenames.map((r) => ({
        oldUri: r.oldUri.toString(), newUri: r.newUri.toString(),
      })),
      changes: flattenEdit(result.edit),
    };
  },
  // 大纲树
  async outline({ uri }) {
    return service.getDocumentSymbols(await open(uri), { includeLinkDefinitions: false }, NoneToken);
  },
  // 断链检查
  async diagnostics({ uri }) {
    return service.computeDiagnostics(await open(uri), diagnosticOptions, NoneToken);
  },
  // 文档内全部链接（点按跳转、长按菜单用）
  async links({ uri }) {
    return service.getDocumentLinks(await open(uri), NoneToken);
  },
  async references({ uri, line, character }) {
    return service.getReferences(await open(uri), { line, character }, { includeDeclaration: true }, NoneToken);
  },
  // 反向链接：哪些文件引用了这个文件
  async fileReferences({ uri }) {
    return service.getFileReferences(URI.parse(uri), NoneToken);
  },
  // 全工作区的标题搜索（快速打开用）
  async workspaceSymbols({ query }) {
    return service.getWorkspaceSymbols(query || '', NoneToken);
  },
};

function init({ rootUri }) {
  const host = globalThis.MDLSHost;
  if (!host) throw new Error('globalThis.MDLSHost is not set');
  if (service) service.dispose();
  workspace = new HostWorkspace(rootUri, host);
  service = createLanguageService({ workspace, parser, logger });
  return true;
}

// 原生宿主用的统一入口：字符串进、字符串出，结果经回调返回。
function call(method, paramsJson, callback) {
  let params;
  try {
    params = paramsJson ? JSON.parse(paramsJson) : {};
  } catch (e) {
    callback('bad params: ' + e, null);
    return;
  }
  const fn = methods[method];
  if (!fn) {
    callback('unknown method: ' + method, null);
    return;
  }
  fn(params).then(
    (result) => callback(null, JSON.stringify(result === undefined ? null : result)),
    (error) => callback(String((error && error.stack) || error), null));
}

globalThis.MDLS = {
  init,
  call,
  methods,
  didChange: (uri, text) => workspace.didChange(uri, text),
  didCreate: (uri) => workspace.didCreate(uri),
  didDelete: (uri) => workspace.didDelete(uri),
};
