// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { readTerms, run, statement } from './cla.mjs';

const text = readFileSync(new URL('../CONTRIBUTING.md', import.meta.url), 'utf8');
const terms = readTerms(text);
const owner = { id: 176790195, login: 'Mr-Drinking', type: 'User' };
const repository = { full_name: 'Mr-Drinking/MDMdE', owner };
const alice = { id: 10, login: 'alice', type: 'User' };
const bob = { id: 20, login: 'bob', type: 'User' };
const head = 'a'.repeat(40);
const revision = 'b'.repeat(40);
const prEvent = { repository, number: 7, action: 'opened' };

function comment(user, body = statement) {
  return {
    repository, action: 'created', sender: user, issue: { number: 7, pull_request: {} },
    comment: {
      user, body, id: user.id, created_at: '2026-12-13T12:00:00Z',
      html_url: `https://github.com/Mr-Drinking/MDMdE/pull/7#issuecomment-${user.id}`,
    },
  };
}

function commit(oid, people) {
  const nodes = people.map(user => ({ user: user && { databaseId: user.id, login: user.login } }));
  return { commit: { oid, authors: { totalCount: nodes.length, nodes } } };
}

// 只模拟 GitHub 接口；实际工作流的测试不能写仓库或发布评论。
function fixture(user = alice, authors = [alice]) {
  const pr = { user, state: 'open', number: 7, base: { ref: 'main', sha: revision }, head: { sha: head }, commits: 1 };
  const commits = [commit(head, authors)];
  const files = new Map(), comments = [], calls = [], states = [];
  let pendingFile, archiveStatus;
  const archiveHead = 'e'.repeat(40), next = 'f'.repeat(40);
  const api = async (path, method = 'GET', body, optional) => {
    calls.push({ path, method, body });
    if (path === 'pulls/7') return structuredClone(pr);
    if (path === 'graphql') {
      assert.equal(body.variables.number, 7);
      const index = Number(body.variables.cursor);
      const pageInfo = { hasNextPage: index + 1 < commits.length, endCursor: String(index + 1) };
      return { data: { repository: { pullRequest: {
        headRefOid: pr.head.sha, commits: { nodes: [commits[index]], pageInfo },
      } } } };
    }
    if (path === 'statuses/' + head && method === 'POST') {
      assert.equal(body.context, 'MDMdE CLA');
      states.push(body.state);
      return {};
    }
    if (path.startsWith('contents/')) {
      assert.ok(optional && path.endsWith('?ref=' + archiveHead));
      return files.get(path.split('?')[0]) ?? null;
    }
    if (path === 'git/ref/heads/cla-signatures') return { object: { sha: archiveHead } };
    if (path === 'git/commits/' + archiveHead) return { tree: { sha: 'tree' } };
    if (path === 'git/trees') {
      assert.equal(body.base_tree, 'tree');
      assert.equal(body.tree.length, 1);
      pendingFile = body.tree[0];
      archiveStatus = null;
      return { sha: 'newTree' };
    }
    if (path === 'git/commits') {
      assert.deepEqual(body.parents, [archiveHead]);
      assert.equal(body.tree, 'newTree');
      return { sha: next };
    }
    if (path === 'statuses/' + next) {
      assert.equal(body.context, 'MDMdE CLA archive');
      archiveStatus = body.state;
      return {};
    }
    if (path === 'git/refs/heads/cla-signatures') {
      assert.equal(method, 'PATCH');
      assert.deepEqual(body, { sha: next, force: false });
      assert.equal(archiveStatus, 'success');
      const path = 'contents/' + pendingFile.path;
      assert.ok(!files.has(path));
      files.set(path, { content: Buffer.from(pendingFile.content).toString('base64') });
      return {};
    }
    if (path === 'issues/7/comments?per_page=100&page=1') return comments;
    if (path === 'issues/7/comments' && method === 'POST') {
      comments.push({ user: { id: 41898282 }, id: 123, ...body });
      return {};
    }
    if (path === 'issues/comments/123' && method === 'PATCH') {
      comments.find(c => c.id === 123).body = body.body;
      return {};
    }
    if (path === 'pulls?base=main&state=open&per_page=100&page=1') return [pr];
    assert.fail(`意外请求 ${method} ${path}`);
  };
  const send = (event = prEvent, request = api, policy = terms) =>
    run(request, event.comment ? 'issue_comment' : 'pull_request_target', event, policy, revision);
  return { pr, commits, files, comments, calls, states, send, api };
}

test('只固定英文条款，正文或版本变化时停止', () => {
  assert.deepEqual(readTerms(text + '\n附记'), terms);
  assert.throws(() => readTerms(text.replace('irrevocable', 'revocable')));
  assert.throws(() => readTerms(text.replace('### Contributor Terms (version ', '### Terms (version ')));
  assert.ok(text.includes(statement));
});

test('按 ID 豁免维护者，维护者自己提交的 PR 也要检查外部作者', async () => {
  const f = fixture({ ...owner, login: 'new-name' }, [owner]);
  await f.send();
  assert.deepEqual(f.states, ['pending', 'success']);
  assert.equal(f.comments.length, 0);
  f.commits[0] = commit(head, [{ ...alice, login: owner.login }]);
  await f.send();
  assert.equal(f.states.at(-1), 'failure');
});

test('分页、共同作者、去重、逐个签署、只更新机器人自己的一条评论', async () => {
  const f = fixture();
  f.comments.push({ user: alice, body: '<!-- mdmde-cla -->' });
  f.commits.unshift(commit('c'.repeat(40), [alice, bob, owner]));
  f.pr.commits++;
  await f.send();
  assert.equal(f.states.at(-1), 'failure');
  assert.match(f.comments[1].body, /alice.*bob/);
  assert.ok(f.comments[1].body.includes(statement));
  await f.send(comment(alice));
  assert.equal(f.states.at(-1), 'failure');
  assert.doesNotMatch(f.comments[1].body, /alice/);
  await f.send(comment(bob));
  assert.equal(f.states.at(-1), 'success');
  assert.equal(f.comments.length, 2);
  assert.match(f.comments[1].body, /检查通过/);
  assert.equal(f.files.size, 2);
  const file = f.files.get(`contents/v${terms.version}/10.json`);
  const saved = JSON.parse(Buffer.from(file.content, 'base64'));
  assert.deepEqual(saved, {
    version: terms.version, sha256: terms.sha256, statement,
    userId: alice.id, login: alice.login, signedAt: comment(alice).comment.created_at,
    pullRequest: 7, commentUrl: comment(alice).comment.html_url,
    termsUrl: `https://github.com/Mr-Drinking/MDMdE/blob/${revision}/CONTRIBUTING.md`,
  });
  f.pr.user = { ...alice, login: 'renamed' };
  await f.send(comment(alice));
  await f.send(comment(alice, 'cla recheck'));
  assert.equal(f.files.size, 2);
  assert.equal(f.states.at(-1), 'success');
});

test('旧条款、引用、编辑评论、普通 issue、其他仓库和机器人不能签署', async () => {
  const f = fixture();
  for (const event of [
    comment(alice, statement + '0'), comment(alice, '> ' + statement), comment(alice, statement + '\nextra'),
    { ...comment(alice), action: 'edited' }, { ...comment(alice), issue: { number: 7 } },
    { ...comment(alice), repository: { ...repository, full_name: 'other/fork' } },
    comment({ ...alice, type: 'Bot' }),
  ]) await f.send(event);
  assert.equal(f.calls.length, 0);
});

test('无关用户、发送人不匹配及评论链接不匹配不能代签', async () => {
  const f = fixture();
  await f.send(comment(bob));
  await f.send({ ...comment(alice), sender: bob });
  const event = comment(alice);
  event.comment.html_url += '1';
  await f.send(event);
  assert.equal(f.files.size, 0);
  assert.ok(!f.states.includes('success'));
});

test('无法识别或截断的作者需要人工核实，不在评论中披露邮箱', async () => {
  for (const authors of [[owner, null], []]) {
    const f = fixture(owner, authors);
    await f.send();
    assert.equal(f.states.at(-1), 'failure');
    assert.match(f.comments[0].body, /Manual review/);
    assert.ok(!f.comments[0].body.includes('@'));
  }
  const f = fixture(owner, [owner]);
  f.commits[0].commit.authors.totalCount = 51;
  await f.send();
  assert.equal(f.states.at(-1), 'failure');
});

test('升版后重查打开的 PR，旧记录不得复用', async () => {
  const f = fixture();
  await f.send(comment(alice));
  assert.equal(f.states.at(-1), 'success');
  await run(f.api, 'push', { repository }, { ...terms, version: '9.9', statement: 'new' }, revision);
  assert.equal(f.states.at(-1), 'failure');
  assert.ok(f.files.has('contents/v9.9/TERMS.md'));
  assert.ok(!f.files.has('contents/v9.9/10.json'));
});

test('关闭的 PR 和其他目标分支不写入任何内容', async () => {
  const f = fixture();
  f.pr.state = 'closed';
  await f.send(comment(alice));
  f.pr.state = 'open';
  f.pr.base.ref = 'cla-signatures';
  await f.send(comment(alice));
  assert.ok(f.calls.every(c => c.method === 'GET'));
});

test('写入失败、记录损坏、漏页及检查时推送均不得成功', async () => {
  for (const scenario of ['write', 'corrupt', 'missing', 'push']) {
    const f = fixture();
    if (scenario === 'missing') f.pr.commits++;
    if (scenario === 'corrupt') f.files.set(`contents/v${terms.version}/10.json`, { content: 'e30=' });
    const api = async (...args) => {
      if (scenario === 'write' && args[0] === 'git/refs/heads/cla-signatures') throw new Error('拒绝写入');
      const result = await f.api(...args);
      if (scenario === 'push' && args[0] === 'graphql') f.pr.head.sha = 'd'.repeat(40);
      return result;
    };
    await assert.rejects(f.send(comment(alice), api));
    assert.deepEqual(f.states, ['pending', 'error']);
  }
});

test('首次建分支，初始提交无父提交，第二个提交保存英文条款快照', async () => {
  const calls = [];
  await run(async (path, method, body) => {
    calls.push({ path, method, body });
    if (path === 'git/ref/heads/cla-signatures' || path.startsWith('contents/')) return null;
    if (path.startsWith('pulls?')) return [];
    return { sha: head, tree: { sha: 'tree' } };
  }, 'workflow_dispatch', { repository }, terms, revision);
  assert.deepEqual(calls[1].body.tree.map(f => f.path), ['README.md']);
  assert.deepEqual(calls[2].body.parents, []);
  assert.equal(calls[3].body.context, 'MDMdE CLA archive');
  assert.equal(calls[4].body.ref, 'refs/heads/cla-signatures');
  const snapshot = calls.filter(c => c.path === 'git/trees')[1].body.tree[0];
  assert.equal(snapshot.content, terms.english);
  assert.equal(snapshot.path, `v${terms.version}/TERMS.md`);
  assert.equal(calls.at(-2).body.force, false);
});

test('存档中已有不同的同版本条款，拒绝覆盖', async () => {
  const f = fixture();
  f.files.set(`contents/v${terms.version}/TERMS.md`, { content: 'e30=' });
  await assert.rejects(run(f.api, 'push', { repository }, terms, revision), /拒绝覆盖/);
  assert.ok(f.calls.every(c => c.method === 'GET'));
});

test('存档分支尚未建立时打开 PR 正常记为待签署，不因 404 报错', async () => {
  const f = fixture();
  // 分支不存在时照真实客户端回应：带 optional 才把 404 当成 null，否则抛错。
  // 不带 optional 时不能转给 f.api，那里分支是存在的，f22f4d6 版漏传 optional 的读取就测不出来。
  const api = async (path, method = 'GET', body, optional) => {
    if (path === 'git/ref/heads/cla-signatures') {
      if (optional) return null;
      throw new Error(`${method} ${path}: HTTP 404`);
    }
    return f.api(path, method, body, optional);
  };
  await f.send(prEvent, api);
  assert.deepEqual(f.states, ['pending', 'failure']);
  assert.equal(f.comments.length, 1);
  assert.match(f.comments[0].body, /alice/);
});
