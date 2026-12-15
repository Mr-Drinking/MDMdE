// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// TestFlight 命令行工具：查看构建、查看与填写「测试内容」、查看测试员反馈。
// 走 App Store Connect API。密钥由维护者在 App Store Connect 自己建，放在仓库外面：
//   ~/.appstoreconnect/config.json               {"keyId": "…", "issuerId": "…"}
//   ~/.appstoreconnect/private_keys/AuthKey_<keyId>.p8
// 环境变量 ASC_KEY_ID、ASC_ISSUER_ID、ASC_KEY_PATH 可以覆盖上面两处。
import { createPrivateKey, sign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { parseArgs } from 'node:util';

const API = 'https://api.appstoreconnect.apple.com';
const BUNDLE_ID = 'io.github.mr-drinking.mdmde';
const DEFAULT_LOCALE = 'zh-Hans';
// App Store Connect 对「测试内容」的长度上限
const WHATS_NEW_LIMIT = 4000;
const WAIT_INTERVAL_MS = 30_000;
const WAIT_TIMEOUT_MS = 60 * 60_000;

const USAGE = `用法：
  node scripts/testflight.mjs builds [--limit 10]
      最近上传的构建：版本、构建号、处理和测试状态、各语言的测试内容填了没有
  node scripts/testflight.mjs notes <构建号> [--locale zh-Hans]
      查看某个构建的测试内容
  node scripts/testflight.mjs notes <构建号> --set <文件|-> [--locale zh-Hans] [--wait] [--force] [--dry-run]
      填写测试内容（- 表示从标准输入读）；--wait 先等构建出现并处理完；已有不同内容时需 --force 才覆盖；--dry-run 仅预览不提交
  node scripts/testflight.mjs feedback [--limit 20]
      测试员在 TestFlight 里提交的截图反馈和崩溃反馈
  node scripts/testflight.mjs crashlog <崩溃反馈 ID>
      某条崩溃反馈附带的崩溃日志`;

const PROCESSING_STATES = {
  PROCESSING: '处理中',
  FAILED: '处理失败',
  INVALID: '无效',
  VALID: '已处理',
};

const BETA_STATES = {
  PROCESSING: '处理中',
  PROCESSING_EXCEPTION: '处理出错',
  MISSING_EXPORT_COMPLIANCE: '缺出口合规信息',
  READY_FOR_BETA_TESTING: '可以测试',
  IN_BETA_TESTING: '测试中',
  EXPIRED: '已过期',
  IN_EXPORT_COMPLIANCE_REVIEW: '出口合规审核中',
  READY_FOR_BETA_SUBMISSION: '可以提交审核',
  WAITING_FOR_BETA_REVIEW: '等待审核',
  IN_BETA_REVIEW: '审核中',
  BETA_REJECTED: '审核被拒',
  BETA_APPROVED: '审核通过',
};

function fail(message) {
  console.error(message);
  process.exit(1);
}

function loadCredentials() {
  const dir = join(homedir(), '.appstoreconnect');
  let config = {};
  try {
    config = JSON.parse(readFileSync(join(dir, 'config.json'), 'utf8'));
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }
  const keyId = process.env.ASC_KEY_ID ?? config.keyId;
  const issuerId = process.env.ASC_ISSUER_ID ?? config.issuerId;
  if (!keyId || !issuerId) {
    fail('缺少密钥 ID 或 Issuer ID：写进 ~/.appstoreconnect/config.json，或设环境变量 ASC_KEY_ID、ASC_ISSUER_ID。');
  }
  const keyPath = process.env.ASC_KEY_PATH ?? join(dir, 'private_keys', `AuthKey_${keyId}.p8`);
  let key;
  try {
    key = createPrivateKey(readFileSync(keyPath));
  } catch (error) {
    fail(`读不了密钥文件 ${keyPath}：${error.message}`);
  }
  return { keyId, issuerId, key };
}

function createClient(credentials) {
  // 令牌最长 20 分钟有效；这里给 15 分钟，快到期时换新的（--wait 会跑很久）
  let token;
  function authorization() {
    const now = Math.floor(Date.now() / 1000);
    if (!token || token.expires - 60 < now) {
      const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
      const expires = now + 15 * 60;
      const unsigned = `${encode({ alg: 'ES256', kid: credentials.keyId, typ: 'JWT' })}.${encode({
        iss: credentials.issuerId,
        iat: now,
        exp: expires,
        aud: 'appstoreconnect-v1',
      })}`;
      // JWT 的 ES256 签名要 r‖s 原始格式，不是 DER
      const signature = sign('sha256', Buffer.from(unsigned), { key: credentials.key, dsaEncoding: 'ieee-p1363' });
      token = { value: `${unsigned}.${signature.toString('base64url')}`, expires };
    }
    return `Bearer ${token.value}`;
  }

  return async function request(method, path, body) {
    const response = await fetch(API + path, {
      method,
      headers: {
        Authorization: authorization(),
        ...(body && { 'Content-Type': 'application/json' }),
      },
      body: body && JSON.stringify(body),
    });
    if (response.status === 204) return null;
    const text = await response.text();
    let json = null;
    try {
      json = text ? JSON.parse(text) : null;
    } catch {
      // 出错时可能不是 JSON，原样报出来
    }
    if (!response.ok) {
      const detail = json?.errors?.map((error) => `${error.title}：${error.detail}`).join('\n') ?? text;
      fail(`${method} ${path.split('?')[0]} 失败（HTTP ${response.status}）\n${detail}`);
    }
    return json;
  };
}

// 方括号和逗号原样保留，和官方文档里的写法一致
function query(params) {
  return Object.entries(params)
    .filter(([, value]) => value !== undefined)
    .map(([key, value]) => `${key}=${encodeURIComponent(value).replaceAll('%2C', ',')}`)
    .join('&');
}

function formatDate(iso) {
  if (!iso) return '—';
  const date = new Date(iso);
  const pad = (number) => String(number).padStart(2, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function resolver(included = []) {
  const byKey = new Map(included.map((item) => [`${item.type}/${item.id}`, item]));
  return (resource, name) => {
    const link = resource.relationships?.[name]?.data;
    if (!link) return undefined;
    if (Array.isArray(link)) return link.map((item) => byKey.get(`${item.type}/${item.id}`)).filter(Boolean);
    return byKey.get(`${link.type}/${link.id}`);
  };
}

async function findApp(request) {
  const { data } = await request('GET', `/v1/apps?${query({ 'filter[bundleId]': BUNDLE_ID, 'fields[apps]': 'name,bundleId' })}`);
  const app = data.find((item) => item.attributes.bundleId === BUNDLE_ID);
  if (!app) fail(`App Store Connect 里找不到套装 ID 为 ${BUNDLE_ID} 的 App。`);
  return app;
}

async function listBuilds(request, appId, { limit, buildNumber }) {
  const { data, included } = await request(
    'GET',
    `/v1/builds?${query({
      'filter[app]': appId,
      'filter[version]': buildNumber,
      sort: '-uploadedDate',
      limit,
      include: 'preReleaseVersion,buildBetaDetail,betaBuildLocalizations',
      'fields[builds]':
        'version,uploadedDate,expirationDate,expired,processingState,preReleaseVersion,buildBetaDetail,betaBuildLocalizations',
      'fields[preReleaseVersions]': 'version',
      'fields[buildBetaDetails]': 'internalBuildState,externalBuildState',
      'fields[betaBuildLocalizations]': 'locale,whatsNew',
      'limit[betaBuildLocalizations]': 50,
    })}`,
  );
  const related = resolver(included);
  return data.map((build) => {
    const detail = related(build, 'buildBetaDetail')?.attributes;
    return {
      id: build.id,
      number: build.attributes.version,
      version: related(build, 'preReleaseVersion')?.attributes.version ?? '?',
      uploaded: build.attributes.uploadedDate,
      expires: build.attributes.expirationDate,
      expired: build.attributes.expired,
      processing: build.attributes.processingState,
      internal: detail?.internalBuildState,
      external: detail?.externalBuildState,
      localizations: (related(build, 'betaBuildLocalizations') ?? []).map((item) => ({
        id: item.id,
        locale: item.attributes.locale,
        whatsNew: item.attributes.whatsNew ?? '',
      })),
    };
  });
}

function stateLabel(table, value) {
  if (!value) return '—';
  return table[value] ?? value;
}

function buildTitle(build) {
  return `${build.version}（${build.number}）`;
}

async function findBuild(request, appId, buildNumber) {
  const builds = await listBuilds(request, appId, { limit: 10, buildNumber });
  if (builds.length > 1) {
    console.error(`构建号 ${buildNumber} 对应 ${builds.length} 个构建，取最近上传的那个。`);
  }
  return builds[0];
}

function parsePositiveLimit(raw) {
  const n = Number(raw);
  if (!Number.isInteger(n) || n <= 0) {
    fail(`--limit 必须是正整数，收到：${raw}`);
  }
  return n;
}

async function commandBuilds(request, app, options) {
  const builds = await listBuilds(request, app.id, { limit: parsePositiveLimit(options.limit) });
  if (builds.length === 0) {
    console.log('还没有上传过构建。');
    return;
  }
  for (const build of builds) {
    const parts = [
      buildTitle(build),
      `上传 ${formatDate(build.uploaded)}`,
      stateLabel(PROCESSING_STATES, build.processing),
      `内部测试：${stateLabel(BETA_STATES, build.internal)}`,
      `外部测试：${stateLabel(BETA_STATES, build.external)}`,
      build.expired ? '已过期' : `${formatDate(build.expires)} 过期`,
    ];
    console.log(parts.join('  '));
    const filled = build.localizations.filter((item) => item.whatsNew.trim());
    console.log(
      filled.length === 0
        ? '  测试内容：未填'
        : `  测试内容：${filled.map((item) => `${item.locale}（${[...item.whatsNew].length} 字）`).join('、')}`,
    );
  }
}

function readText(source) {
  try {
    return readFileSync(source === '-' ? 0 : source, 'utf8');
  } catch (error) {
    fail(`读不了 ${source === '-' ? '标准输入' : source}：${error.message}`);
  }
}

async function waitForBuild(request, appId, buildNumber) {
  const deadline = Date.now() + WAIT_TIMEOUT_MS;
  for (;;) {
    const build = await findBuild(request, appId, buildNumber);
    if (build && build.processing !== 'PROCESSING') return build;
    if (Date.now() > deadline) fail(`等了 ${WAIT_TIMEOUT_MS / 60_000} 分钟，构建 ${buildNumber} 还没处理完。`);
    console.error(build ? `${buildTitle(build)} 处理中，${WAIT_INTERVAL_MS / 1000} 秒后再看……` : `还看不到构建 ${buildNumber}，${WAIT_INTERVAL_MS / 1000} 秒后再看……`);
    await new Promise((resolve) => setTimeout(resolve, WAIT_INTERVAL_MS));
  }
}

async function commandNotes(request, app, buildNumber, options) {
  if (!buildNumber) fail(USAGE);
  const locale = options.locale;

  if (options.set === undefined) {
    const build = await findBuild(request, app.id, buildNumber);
    if (!build) fail(`找不到构建号 ${buildNumber}。`);
    const localizations = build.localizations.filter((item) => item.whatsNew.trim());
    if (localizations.length === 0) {
      console.log(`${buildTitle(build)} 还没有填测试内容。`);
      return;
    }
    for (const item of localizations) {
      console.log(`${buildTitle(build)} 测试内容（${item.locale}）：\n${item.whatsNew}\n`);
    }
    return;
  }

  const text = readText(options.set).replace(/\r\n?/g, '\n').trimEnd();
  if (!text) fail('测试内容是空的。');
  const length = [...text].length;
  if (length > WHATS_NEW_LIMIT) fail(`测试内容 ${length} 字，超过上限 ${WHATS_NEW_LIMIT} 字。`);

  const build = options.wait
    ? await waitForBuild(request, app.id, buildNumber)
    : await findBuild(request, app.id, buildNumber);
  if (!build) fail(`找不到构建号 ${buildNumber}（刚传上去的话加 --wait 等它出现）。`);
  if (build.processing === 'FAILED' || build.processing === 'INVALID') {
    fail(`${buildTitle(build)} ${stateLabel(PROCESSING_STATES, build.processing)}，不填测试内容。`);
  }

  const existing = build.localizations.find((item) => item.locale === locale);
  const existingText = existing?.whatsNew.replace(/\r\n?/g, '\n').trimEnd() ?? '';
  if (existing && existingText && existingText !== text && !options.force && !options['dry-run']) {
    fail(
      `${buildTitle(build)} 已有不同的 ${locale} 测试内容（${[...existingText].length} 字），已拒绝覆盖（加 --force 强制覆盖）：\n---\n${existingText}\n---`,
    );
  }
  if (options['dry-run']) {
    console.log(
      `[dry-run] 将${existing ? '改写' : '填写'} ${buildTitle(build)} 的测试内容（${locale}，${length} 字）：\n---\n${text}\n---`,
    );
    return;
  }
  if (existing) {
    await request('PATCH', `/v1/betaBuildLocalizations/${existing.id}`, {
      data: { type: 'betaBuildLocalizations', id: existing.id, attributes: { whatsNew: text } },
    });
  } else {
    await request('POST', '/v1/betaBuildLocalizations', {
      data: {
        type: 'betaBuildLocalizations',
        attributes: { locale, whatsNew: text },
        relationships: { build: { data: { type: 'builds', id: build.id } } },
      },
    });
  }
  console.log(`已${existing ? '改写' : '填写'} ${buildTitle(build)} 的测试内容（${locale}，${length} 字）。`);
}

async function commandFeedback(request, app, options) {
  const limit = parsePositiveLimit(options.limit);
  const params = (fields) =>
    query({
      limit,
      sort: '-createdDate',
      include: 'build',
      'fields[builds]': 'version,preReleaseVersion',
      [fields[0]]: fields[1],
    });
  const [screenshots, crashes] = await Promise.all([
    request(
      'GET',
      `/v1/apps/${app.id}/betaFeedbackScreenshotSubmissions?${params([
        'fields[betaFeedbackScreenshotSubmissions]',
        'createdDate,comment,deviceModel,osVersion,screenshots,build',
      ])}`,
    ),
    request(
      'GET',
      `/v1/apps/${app.id}/betaFeedbackCrashSubmissions?${params([
        'fields[betaFeedbackCrashSubmissions]',
        'createdDate,comment,deviceModel,osVersion,build',
      ])}`,
    ),
  ]);
  const entries = [
    ...screenshots.data.map((item) => ({ kind: '截图反馈', item, related: resolver(screenshots.included) })),
    ...crashes.data.map((item) => ({ kind: '崩溃反馈', item, related: resolver(crashes.included) })),
  ].sort((a, b) => (b.item.attributes.createdDate ?? '').localeCompare(a.item.attributes.createdDate ?? ''));

  if (entries.length === 0) {
    console.log('还没有测试员反馈。');
    return;
  }
  for (const { kind, item, related } of entries) {
    const attributes = item.attributes;
    const build = related(item, 'build');
    console.log(
      [
        formatDate(attributes.createdDate),
        kind,
        build ? `构建 ${build.attributes.version}` : '构建 ?',
        `${attributes.deviceModel ?? '?'} · iOS ${attributes.osVersion ?? '?'}`,
        kind === '崩溃反馈' ? `ID ${item.id}` : '',
      ]
        .filter(Boolean)
        .join('  '),
    );
    if (attributes.comment) console.log(`  ${attributes.comment.replaceAll('\n', '\n  ')}`);
    for (const screenshot of attributes.screenshots ?? []) console.log(`  截图：${screenshot.url}`);
  }
}

async function commandCrashLog(request, submissionId) {
  if (!submissionId) fail(USAGE);
  const { data } = await request('GET', `/v1/betaFeedbackCrashSubmissions/${encodeURIComponent(submissionId)}/crashLog`);
  console.log(data.attributes.logText ?? '（这条反馈没有崩溃日志）');
}

async function main() {
  let parsed;
  try {
    parsed = parseArgs({
      allowPositionals: true,
      options: {
        limit: { type: 'string' },
        locale: { type: 'string', default: DEFAULT_LOCALE },
        set: { type: 'string' },
        wait: { type: 'boolean', default: false },
        force: { type: 'boolean', default: false },
        'dry-run': { type: 'boolean', default: false },
        help: { type: 'boolean', short: 'h', default: false },
      },
    });
  } catch (error) {
    fail(`${error.message}\n\n${USAGE}`);
  }
  const { values: options, positionals } = parsed;
  const [command, argument] = positionals;
  if (options.help || !command) {
    console.log(USAGE);
    return;
  }

  const request = createClient(loadCredentials());
  switch (command) {
    case 'builds':
      return commandBuilds(request, await findApp(request), { limit: options.limit ?? '10' });
    case 'notes':
      return commandNotes(request, await findApp(request), argument, options);
    case 'feedback':
      return commandFeedback(request, await findApp(request), { limit: options.limit ?? '20' });
    case 'crashlog':
      return commandCrashLog(request, argument);
    default:
      fail(`不认识的命令：${command}\n\n${USAGE}`);
  }
}

await main();
