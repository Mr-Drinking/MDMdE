// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 只处理受信的事件元数据。工作流从 main 运行本文件，不读取 PR 中的文件。
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const REPO = 'Mr-Drinking/MDMdE';
const WEB = `https://github.com/${REPO}`;
const MAINTAINER = 176790195;
const ARCHIVE = 'cla-signatures';
const MARKER = '<!-- mdmde-cla -->';
const CONTEXT = 'MDMdE CLA';
const VERSION = '1.1';
const HASH = '19c826141c2bf57c4c3fdfa27a679cb0d56069d33bdaa3a0b1f1af8855b38c89';
export const statement = `I agree to the MDMdE Contributor Terms version ${VERSION}`;

// 摘要包含英文标题、引文及末尾一个 LF。修改中文说明或参与流程不要求重签。
export function readTerms(text) {
  const start = text.indexOf(`### Contributor Terms (version ${VERSION}, `);
  const end = text.indexOf('\n### 中文说明', start);
  const terms = text.slice(start, end).trimEnd() + '\n';
  if (start < 0 || end < 0 || createHash('sha256').update(terms).digest('hex') !== HASH) {
    throw new Error('贡献者条款与固定的版本或 SHA-256 不符，请核对英文正文和版本号。');
  }
  return { version: VERSION, sha256: HASH, statement, english: terms };
}

export function client(token) {
  if (!token) throw new Error('缺少 GITHUB_TOKEN');
  return async (path, method = 'GET', data, optional = false) => {
    const endpoint = path === 'graphql' ? 'graphql' : `repos/${REPO}/${path}`;
    const response = await fetch(`https://api.github.com/${endpoint}`, {
      method, redirect: 'error', signal: AbortSignal.timeout(30000),
      headers: {
        Authorization: `Bearer ${token}`, Accept: 'application/vnd.github+json',
        'Content-Type': 'application/json', 'User-Agent': 'MDMdE-CLA',
      },
      body: JSON.stringify(data),
    });
    if (optional && response.status === 404) return null;
    if (!response.ok) throw new Error(`${method} ${path}: HTTP ${response.status}`);
    const result = await response.json();
    if (result.errors?.length) throw new Error('GitHub GraphQL 查询不完整');
    return result;
  };
}

async function* pages(api, path) {
  for (let page = 1; ; page++) {
    const items = await api(`${path}${path.includes('?') ? '&' : '?'}per_page=100&page=${page}`);
    yield* items;
    if (items.length < 100) break;
  }
}

// 先给生成的提交写专属状态，再推进存档分支。GitHub 拒绝没有该状态的普通推送。
// 文件存在性检查和树的父版本使用同一 SHA；并发写入由非强制快进检查兜底。
async function append(api, parent, path, content, message) {
  const tree = [{ path, mode: '100644', type: 'blob', content }];
  const base = parent ? (await api(`git/commits/${parent}`)).tree.sha : undefined;
  const { sha: treeSha } = await api('git/trees', 'POST', { tree, base_tree: base });
  const { sha } = await api('git/commits', 'POST', {
    message, tree: treeSha, parents: parent ? [parent] : [],
  });
  await api(`statuses/${sha}`, 'POST', {
    context: 'MDMdE CLA archive', state: 'success', description: 'Generated from MDMdE Contributor Terms workflow',
  });
  if (parent) await api(`git/refs/heads/${ARCHIVE}`, 'PATCH', { sha, force: false });
  else await api('git/refs', 'POST', { ref: `refs/heads/${ARCHIVE}`, sha });
  return sha;
}

// 孤立分支只保留说明、每版英文原文快照和签署记录，不复制源码或工作流。
async function ensureArchive(api, terms) {
  const ref = await api(`git/ref/heads/${ARCHIVE}`, 'GET', undefined, true);
  const head = ref?.object.sha ?? await append(api, null, 'README.md',
    `# MDMdE 贡献者签署记录\n\n[贡献者条款及签署说明](${WEB}/blob/main/CONTRIBUTING.md)\n`,
    '初始化 MDMdE 贡献者签署记录');
  const path = `v${terms.version}/TERMS.md`;
  const file = await api(`contents/${path}?ref=${head}`, 'GET', undefined, true);
  if (!file) await append(api, head, path, terms.english, `存档第 ${terms.version} 版英文贡献者条款`);
  else if (Buffer.from(file.content, 'base64').toString('utf8') !== terms.english) {
    throw new Error('存档中已有不同的同版本条款，拒绝覆盖');
  }
}

// GitHub 把 Git 作者及它能识别的 Co-authored-by 都列在 authors 中。
// 对照 REST 的总数和头提交，分页不完整或中途变更时不允许通过。
const query = `query($number: Int!, $cursor: String) {
  repository(owner: "Mr-Drinking", name: "MDMdE") {
    pullRequest(number: $number) {
      headRefOid
      commits(first: 50, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes { commit {
          oid
          authors(first: 50) { totalCount nodes { user { databaseId login } } }
        } }
      }
    }
  }
}`;

function account(user) {
  return user?.type === 'User' && Number.isSafeInteger(user.id) && user.id > 0 &&
    typeof user.login === 'string' && /^[a-zA-Z0-9-]+$/.test(user.login) && user.login !== 'ghost';
}

export async function participants(api, pr) {
  const people = new Map();
  const unknown = new Set();
  function add(user, source) {
    if (!account(user)) unknown.add(source);
    else if (user.id !== MAINTAINER) people.set(user.id, user.login);
  }
  add(pr.user, 'PR');
  const seen = new Set();
  let cursor = null;
  do {
    const result = await api('graphql', 'POST', { query, variables: { number: pr.number, cursor } });
    const pull = result.data.repository.pullRequest;
    if (pull.headRefOid !== pr.head.sha) throw new Error('分页时 PR 已更新');
    for (const { commit: { oid, authors } } of pull.commits.nodes) {
      seen.add(oid);
      if (!authors.nodes.length || authors.nodes.length !== authors.totalCount) unknown.add(oid);
      for (const { user } of authors.nodes) {
        add({ type: 'User', id: user?.databaseId, login: user?.login }, oid);
      }
    }
    const { hasNextPage, endCursor } = pull.commits.pageInfo;
    cursor = hasNextPage ? endCursor : null;
  } while (cursor);
  if (seen.size !== pr.commits || !seen.has(pr.head.sha)) throw new Error('PR 提交清单不完整');
  return { people, unknown };
}

// 只认新建普通评论的原始事件。签署人来自 GitHub 账号，不能用正文代签。
function signature(event, pr, id, terms, revision) {
  const c = event?.comment;
  if (event?.action !== 'created' || !event.issue?.pull_request || event.issue.number !== pr.number ||
      !account(c?.user) || c.user.id !== id || event.sender?.id !== id ||
      c.body.trimEnd() !== terms.statement || !Number.isSafeInteger(c.id) ||
      c.html_url !== `${WEB}/pull/${pr.number}#issuecomment-${c.id}` ||
      !Number.isFinite(Date.parse(c.created_at))) return null;
  return {
    version: terms.version, sha256: terms.sha256, statement: terms.statement,
    userId: id, login: c.user.login, signedAt: c.created_at,
    pullRequest: pr.number, commentUrl: c.html_url, termsUrl: `${WEB}/blob/${revision}/CONTRIBUTING.md`,
  };
}

async function hasSigned(api, id, terms, record) {
  const path = `v${terms.version}/${id}.json`;
  let refObj = await api(`git/ref/heads/${ARCHIVE}`, 'GET', undefined, true);
  if (!refObj) {
    if (!record) return false;
    await ensureArchive(api, terms);
    refObj = await api(`git/ref/heads/${ARCHIVE}`);
  }
  const ref = refObj.object.sha;
  const file = await api(`contents/${path}?ref=${ref}`, 'GET', undefined, true);
  if (file) {
    const saved = JSON.parse(Buffer.from(file.content, 'base64').toString('utf8'));
    if (saved.userId !== id || saved.version !== terms.version || saved.sha256 !== terms.sha256 ||
        saved.statement !== terms.statement || !Number.isFinite(Date.parse(saved.signedAt)) ||
        !Number.isSafeInteger(saved.pullRequest) || !saved.login ||
        !saved.commentUrl?.startsWith(`${WEB}/pull/${saved.pullRequest}#issuecomment-`) ||
        !saved.termsUrl?.startsWith(`${WEB}/blob/`)) {
      throw new Error(`签署记录与条款不符：${path}`);
    }
    return true;
  }
  if (!record) return false;
  await append(api, ref, path, JSON.stringify(record, null, 2) + '\n',
    `记录贡献者 ${id} 同意第 ${terms.version} 版条款`);
  return true;
}

function notice(missing, unknown, terms, revision) {
  const lines = [MARKER, `### [MDMdE 贡献者条款 / Contributor Terms v${terms.version}](${WEB}/blob/${revision}/CONTRIBUTING.md)`];
  if (missing.length) {
    lines.push('待签署 / Awaiting signatures: ' + missing.map(login => `\`${login}\``).join(', '),
      '请阅读英文条款（含 Apple 分发渠道额外授权）。如同意，请用自己的账号单独回复下行文字。签署记录将公开保存。  \n' +
      'Read the English terms, including the additional grant for Apple distribution. To accept, post only this line in a new comment from your own account. Signatures are public.',
      `\`\`\`text\n${terms.statement}\n\`\`\``);
  }
  if (unknown.size) {
    lines.push('有作者无法核实，请维护者检查账号关联和共同作者。  \n' +
      'Manual review needed. Check account links and co-authors: ' +
      [...unknown].slice(0, 10).map(key => `\`${key.slice(0, 12)}\``).join(', '));
  }
  lines.push(missing.length || unknown.size
    ? '重新检查请回复 `cla recheck`。 / Comment `cla recheck` to retry.'
    : '签署检查通过。 / All required signatures are on file.');
  return lines.join('\n\n');
}

async function updateComment(api, number, body, passed) {
  const path = `issues/${number}/comments`;
  for await (const comment of pages(api, path)) {
    if (comment.user?.id !== 41898282 || !comment.body?.startsWith(MARKER)) continue;
    if (comment.body !== body) await api(`issues/comments/${comment.id}`, 'PATCH', { body });
    return;
  }
  if (!passed) await api(path, 'POST', { body });
}

async function check(api, number, event, terms, revision) {
  const pr = await api(`pulls/${number}`);
  if (pr.state !== 'open' || pr.base.ref !== 'main') return;
  const status = (state, description) => api(`statuses/${pr.head.sha}`, 'POST', {
    context: CONTEXT, state, description, target_url: `${WEB}/pull/${number}`,
  });
  await status('pending', 'Checking contributor signatures');
  try {
    const { people, unknown } = await participants(api, pr);
    const missing = [];
    for (const [id, login] of people) {
      const record = signature(event, pr, id, terms, revision);
      if (!await hasSigned(api, id, terms, record)) missing.push(login);
    }
    const passed = !missing.length && !unknown.size;
    const latest = await api(`pulls/${number}`);
    if (latest.state !== 'open' || latest.base.ref !== 'main' || latest.head.sha !== pr.head.sha ||
        latest.commits !== pr.commits || latest.base.sha !== pr.base.sha) {
      throw new Error('检查期间 PR 已变更，请重新检查');
    }
    await updateComment(api, number, notice(missing, unknown, terms, revision), passed);
    await status(passed ? 'success' : 'failure', passed ? 'All signatures verified' :
      `Missing signatures: ${missing.length}. Manual review: ${unknown.size}.`);
  } catch (error) {
    await status('error', 'Verification incomplete. Review the workflow and retry.');
    throw error;
  }
}

export async function run(api, name, event, terms, revision) {
  if (event.repository?.full_name !== REPO || event.repository.owner.id !== MAINTAINER) return;
  if (name === 'issue_comment') {
    if (event.action !== 'created' || !event.issue?.pull_request || !account(event.comment?.user) ||
        ![terms.statement, 'cla recheck'].includes(event.comment.body.trimEnd())) return;
    await check(api, event.issue.number, event, terms, revision);
  } else if (name === 'pull_request_target') {
    if (event.action === 'edited' && !event.changes?.base) return;
    await check(api, event.number, null, terms, revision);
  } else if (name === 'push' || name === 'workflow_dispatch') {
    await ensureArchive(api, terms);
    // 升版后也要重新检查已经打开的 PR。
    const failures = [];
    for await (const pr of pages(api, 'pulls?base=main&state=open')) {
      try { await check(api, pr.number, null, terms, revision); }
      catch (error) { failures.push(error); }
    }
    if (failures.length) throw new AggregateError(failures, '部分 PR 检查未完成');
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const env = process.env;
  if (env.GITHUB_REPOSITORY !== REPO || env.GITHUB_REF !== 'refs/heads/main') throw new Error('非主仓库 main');
  const revision = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();
  const terms = readTerms(readFileSync('CONTRIBUTING.md', 'utf8'));
  console.log(`贡献者条款 v${terms.version}，SHA-256 ${terms.sha256}`);
  await run(client(env.GITHUB_TOKEN), env.GITHUB_EVENT_NAME,
    JSON.parse(readFileSync(env.GITHUB_EVENT_PATH, 'utf8')), terms, revision);
}
