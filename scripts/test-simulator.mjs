// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用独立的包标识，按模拟器复用构建目录。先在仓库根目录运行 xcodegen generate。
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const [plan, device, ...options] = process.argv.slice(2);
if (!['Models', 'Interaction', 'Full', 'check'].includes(plan) || !/^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/i.test(device ?? '') ||
    (plan === 'check' && options.length)) {
  console.error('用法：node scripts/test-simulator.mjs Models|Interaction|Full|check <模拟器UDID> [xcodebuild测试参数…]');
  process.exit(2);
}

// 跑完要卸的测试包，标识以Testing.xcconfig为准。只认org.local.开头的：卸错会连文稿一起删掉日常使用的斟酌。
const config = readFileSync(join(root, 'Config/Testing.xcconfig'), 'utf8');
function testID(target) {
  const id = config.match(new RegExp(`^TEST_ID_${target} = (org\\.local\\.\\S+)$`, 'm'))?.[1];
  assert.ok(id, `Config/Testing.xcconfig里${target}的包标识要以org.local.开头`);
  return id;
}
// 界面测试装上去的是Xcode生成的运行器。
const testApps = [testID('MDMdE'), testID('MDMdEUITests') + '.xctrunner'];

function run(name, args) {
  const derived = join(homedir(), 'Library/Developer/Xcode/DerivedData', 'MDMdE-Tests-' + device);
  execFileSync('xcodebuild', [
    '-scheme', 'MDMdE', '-testPlan', name, '-xcconfig', 'Config/Testing.xcconfig',
    '-destination', 'platform=iOS Simulator,id=' + device, '-derivedDataPath', derived,
    '-parallel-testing-enabled', 'NO', ...args, 'test',
  ], { cwd: root, stdio: 'inherit' });
}

// 方法名拼错时，xcodebuild也会报TEST SUCCEEDED。读结果包，不匹配本地化的日志文字。
function test(directory) {
  const index = options.indexOf('-resultBundlePath');
  const bundle = index < 0 ? join(directory, 'Tests.xcresult') : resolve(root, options[index + 1]);
  if (index < 0) options.push('-resultBundlePath', bundle);
  run(plan, options);
  const summary = execFileSync('xcrun', ['xcresulttool', 'get', 'test-results', 'summary', '--path', bundle], {
    // xcresulttool会写Library/Caches，给这次核对单独的缓存目录。
    env: { ...process.env, CFFIXED_USER_HOME: directory },
  });
  const { passedTests, skippedTests, failedTests } = JSON.parse(summary);
  console.log(`${plan}：通过${passedTests}条，跳过${skippedTests}条，失败${failedTests}条。`);
  assert.ok(passedTests > 0 && failedTests === 0, '没有用例通过或有失败，请核对方案、设备和用例名');
}

// 以Xcode识别到的方法为准。空的基类（SwipeTestCase）也有一行，只有目标名和类名。
function enumerate(name, directory) {
  const file = join(directory, name + '.json');
  run(name, ['-quiet', '-resultBundlePath', join(directory, name + '.xcresult'), '-enumerate-tests', '-test-enumeration-style', 'flat',
    '-test-enumeration-format', 'json', '-test-enumeration-output-path', file]);
  const { errors, values } = JSON.parse(readFileSync(file, 'utf8'));
  assert.deepEqual(errors, []);
  assert.equal(values.length, 1);
  assert.equal(values[0].testPlan, name);
  if (name === 'Full') assert.deepEqual(values[0].disabledTests, [], '完整方案不能跳过用例');
  const tests = values[0].enabledTests.map(t => t.identifier).filter(id => id.split('/').length >= 3);
  assert.ok(tests.length, name + '没有用例');
  assert.equal(new Set(tests).size, tests.length, name + '重复选取用例');
  return tests;
}

function check(directory) {
  const full = enumerate('Full', directory);
  const models = enumerate('Models', directory);
  const interaction = enumerate('Interaction', directory);
  const ui = full.filter(id => id.startsWith('MDMdEUITests/'));
  assert.ok(ui.length, '完整方案漏了界面回归');
  // 用数组保留重叠项，单纯比较并集会漏掉跑了两遍的用例。
  assert.deepEqual([...models, ...interaction, ...ui].sort(), full.sort(), '模型与交互方案有遗漏或重复');
  const target = name => JSON.parse(readFileSync(new URL(`../Config/${name}.xctestplan`, import.meta.url), 'utf8')).testTargets[0];
  const selected = target('Interaction').selectedTests;
  assert.deepEqual(selected.slice().sort(), target('Models').skippedTests.sort(), '交互组的名单和日常组跳过的名单不一致');
  for (const item of selected) {
    const name = 'MDMdEModelTests/' + item;
    assert.ok(interaction.some(id => id === name || id.startsWith(name + '/')), '无效的交互用例：' + item);
  }
  console.log(`日常模型${models.length}条，交互${interaction.length}条，界面测试目标${ui.length}条，合计${full.length}条。`);
}

const directory = mkdtempSync(join(tmpdir(), 'mdmde-tests-'));
try {
  if (plan === 'check') check(directory);
  else test(directory);
  // 失败时保留结果以便排查；成功时只清理脚本自己的临时文件。
  rmSync(directory, { recursive: true, force: true });
} finally {
  // 不论成败都卸。卸不掉只提醒，不盖住测试本身的结果。
  for (const id of testApps) {
    const { status } = spawnSync('xcrun', ['simctl', 'uninstall', device, id], { stdio: 'inherit' });
    if (status !== 0) console.error(`没能卸掉${id}，请手动卸载。`);
  }
}
