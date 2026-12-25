# 全量验收

发布前，或者改动牵连很广时跑。平时按改动范围跑受影响的那几条，见`AGENTS.md`「常用命令」。全部通过且没有源码警告才算过。
跑过的结果写进提交说明，不记在这里。真机要看的在斟酌的iCloud文件夹里的`MDMdE 未来文档/真机清单.md`。

## 准备

模拟器会变，用之前先`xcrun simctl list devices available`看；同名的一律用`id=<UDID>`。
模拟器上装着作者在用的App，跑测试一律用独立包标识，临时的`Testing.xcconfig`不提交：

```bash
check_dir="$(mktemp -d)"
cat > "$check_dir/Testing.xcconfig" <<'XCCONFIG'
PRODUCT_BUNDLE_IDENTIFIER = $(TEST_ID_$(TARGET_NAME))
TEST_ID_MDMdE = org.local.mdmde.refactor
TEST_ID_MDMdEUITests = org.local.mdmde.refactor.uitests
TEST_ID_MDMdEModelTests = org.local.mdmde.refactor.modeltests
XCCONFIG
# 取模拟器的UDID（同名的取第一台），型号按本机有的换
iphone_id=$(xcrun simctl list devices available | grep -m1 'iPhone 18 Pro Max' | grep -oE '[0-9A-F-]{36}')
ipad_id=$(xcrun simctl list devices available | grep -m1 'iPad Pro 11-inch (M5)' | grep -oE '[0-9A-F-]{36}')
```

## 纯逻辑包、脚本和前端

```bash
(cd Packages/MarkdownCore && swift test)
```

```bash
node --test scripts/cla.test.mjs scripts/third-party-notices.test.mjs && node scripts/third-party-notices.mjs --check
```

先核对工作树，不要提前覆盖产物（`AGENTS.md`规则10）：

```bash
(cd Web/Preview && npm ci && node build.mjs --check && npm test)
```

链接语言服务只在改动或迁移时跑，两套测试都关JIT，macOS上`jsc`要写系统框架的全路径：

```bash
(cd spikes/03-language-service && node build.mjs \
  && node test/bare-vm.test.mjs 1000 \
  && node --jitless test/bare-vm.test.mjs 1000 \
  && /System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc --useJIT=false test/jsc-driver.js)
```

## 模型测试

iPhone、iPad各跑一遍：换`id`，`-derivedDataPath`也换一个目录。

```bash
xcodegen generate
xcodebuild -scheme MDMdE -xcconfig "$check_dir/Testing.xcconfig" \
  -destination "platform=iOS Simulator,id=$iphone_id" \
  -derivedDataPath "$check_dir/dd" -only-testing:MDMdEModelTests test
```

- 只跑某几个用例用`-only-testing:MDMdEModelTests/<类名>/<方法名>`，并核对确实执行了，别把零用例当通过。
- `AttachmentPasteTests`、`EditorInteractionTests`放在同一台上先后跑，两台同时跑会互相顶掉剪贴板（[坑](pitfalls/clipboard-drag-and-files.md)）。

## 界面回归

类是`MDMdEUITests/MDMdERegressionTests`，有的只在iPhone上跑，有的只在iPad上跑，两台合起来每条至少过一次。
两台同时跑时各自指定`-resultBundlePath`，不然Xcode报路径重名。iPad边栏改名那条容易不稳，多跑几轮：

```bash
xcodebuild -scheme MDMdE -xcconfig "$check_dir/Testing.xcconfig" \
  -destination "platform=iOS Simulator,id=$ipad_id" -derivedDataPath "$check_dir/dd-ipad" \
  -only-testing:MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText \
  -test-iterations 5 test
```

## 构建和产物

Debug、Release都不能有源码警告，包里的预览资源要和仓库里逐文件一致：

```bash
xcodebuild -scheme MDMdE -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$check_dir/debug" build-for-testing
xcodebuild -scheme MDMdE -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$check_dir/rel" build
DEBUG_APP="$check_dir/debug/Build/Products/Debug-iphonesimulator/MDMdE.app"
APP="$check_dir/rel/Build/Products/Release-iphonesimulator/MDMdE.app"
test -d "$DEBUG_APP/samples" && test ! -e "$APP/samples"
diff -qr Web/Preview/dist "$DEBUG_APP/dist" && diff -qr Web/Preview/dist "$APP/dist"
test "$(ls -1A "$APP/dist" | LC_ALL=C sort | paste -sd ' ' -)" = 'index.html links.js preview.css preview.js third-party-notices.json vendor'
test "$(plutil -extract LSSupportsOpeningDocumentsInPlace raw "$APP/Info.plist")" = true
```

改了预览或样例的位置，另跑一次DeviceBench：

```bash
(cd spikes/06-device-bench && xcodegen generate \
  && xcodebuild -scheme DeviceBench -destination 'generic/platform=iOS Simulator' build)
```

## 随机序列

失败时打印种子和步骤。`MDMDE_<组>_SEED=<种子>`重放一组，`MDMDE_<组>_SEQUENCES=<组数>`改组数。模拟器里跑的，变量名前面都要加`TEST_RUNNER_`。
改到哪一块，就把那一组多跑一些：包里的跑到5000组，模拟器上的多跑几百组。升级markdown-it或改了`BlockParser`，`BLOCKS`跑到50万篇（约一分钟）。

| 组 | 测什么 | 用例 |
| --- | --- | --- |
| `SESSION` | 会话打开、保存、关闭 | 包：`testRandomSessionSequences` |
| `DAMAGE` | 原件坏了又修好时的输入、转换、冲突处理 | 包：`testRandomDamageSequencesNeverLoseBytes` |
| `RETENTION` | 会话去留 | 包：`testRandomRetentionSequences` |
| `BACKUP` | 备份写到一半中断 | 包：`testRandomBackupSequences` |
| `INTERLEAVE`、`QUEUE` | 等待途中插进别的操作、排队 | 包：`testRandomInterleavedSessionSequences`、`testRandomQueuedSessionSequences` |
| `EXTERNAL_MOVE` | 外部移动、删除 | 包：`testRandomExternalMoveAndDeleteSequences`、`testRandomMoveDuringHeldSave` |
| `FREEZE` | iCloud整块冻结与恢复 | 包：`testRandomICloudFreezeSequences` |
| `SYNC` | 设置与收藏同步 | 包：`testRandomSequencesKeepTheInvariants` |
| `RENAME_INTERLEAVING`、`WORKSPACE_RENAME` | 外部文件夹换名时的在途操作 | 包：`RenameInterleavingTests`、`WorkspaceRenameTests` |
| `COORDINATION`、`FILE_OPERATION` | 文件协调、文件操作随机停 | 包：`FileCoordinationTests`、`FileOperationTests` |
| `DIALOG`、`NOTICE` | 弹窗、横幅的先后 | 包：`DialogSequenceTests`、`NoticeBoardTests` |
| `BLOCKS`、`EMPHASIS` | 编辑区切的块、块里的强调和预览一样，一个种子一篇 | 包：`BlockParityTests` |
| `RESTYLE` | 改字以后，变了样的段落都重套，没变的不重套 | 包：`RestyleTests` |
| `FORMAT` | 格式栏加粗、斜体、划掉的正好是选中的字，拿预览的解析器核对 | 包：`FormatBarParityTests` |
| `LONG_TEXT` | 长文的快写法和原来的逐项一样 | 包：`LongTextComparisonTests` |
| `TARGET`、`DIALOG_UI` | 回答落在谁身上、真的弹出来 | 模拟器：`WindowDialogTests`、`WindowDialogPresentationTests` |
| `LAUNCH` | 启动时各份数据的先后 | 模拟器：`LaunchStageSequenceTests` |
| `MOUNT`、`FOLDER` | 外部文件夹挂载、换名 | 模拟器：`ExternalFolderMountTests`、`ExternalFolderSequenceTests` |
