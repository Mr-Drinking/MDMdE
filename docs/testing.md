# 测试与验收

## 日常怎么选

- 改一处，先跑直接受影响的用例。改纯逻辑收尾跑`./scripts/test-core.sh quick`。改App时按下面的方案选模型用例。改到哪块界面，就跑对应的[界面用例](#界面回归)，并在模拟器构建。
- 涉及读写用户数据、权限、并发、严重回归或共用测试工具，跑`./scripts/test-core.sh full`，按[随机序列](#随机序列)给受影响的组加量，系统接线另跑。反向核对见[工程约定](../AGENTS.md)规则19。
- 发TestFlight前不另外加跑。改动牵连很广，或者上架App Store前，才跑全量：下面的逻辑包、脚本、前端、两台模拟器上的完整方案、构建和产物都要过，不能有源码警告。
- 提交说明写明跑了哪些、失败或跳过了什么、真机还有什么没验证。

## 真机验收

步骤和勾选状态只在斟酌的iCloud文件夹`MDMdE 未来文档/真机清单.md`里。每次交付先从相关章节挑出模拟器覆盖不到的步骤，新行为缺的才补。按下面的顺序交给人在真机上验：

1. 可能丢稿或写错位置的路径先验。用可丢弃的副本，两台设备核对iCloud原件和备份，外部文件夹在实际文件提供器里移动、断开、恢复。重开后核对内容，恢复后再写一次。
2. 输入法、听写、实体键盘、跨App粘贴，按实际改到的输入途径试。涉及窗口与布局，在iPad调整尺寸，试长文、连续操作和中途取消。
3. 视觉和手势看真实触控及动画。发现问题记下设备、系统、构建号、步骤和结果，能用状态断言复现的再补自动化。只在真机实际通过后勾选。

## 准备

模拟器会变，先用`xcrun simctl list devices available`看，型号按本机有的换。以下命令在仓库根目录运行：

```bash
xcodegen generate
# 取模拟器的UDID（同名的取第一台），型号按本机有的换
iphone_id=$(xcrun simctl list devices available | grep -m1 'iPhone 18 Pro Max' | grep -oE '[0-9A-F-]{36}')
ipad_id=$(xcrun simctl list devices available | grep -m1 'iPad Pro 11-inch (M5)' | grep -oE '[0-9A-F-]{36}')
```

## 纯逻辑包、脚本和前端

两档都用SwiftPM并行跑所有用例。快速档只减少部分随机序列的轮数。完整档保留原有轮数，直接在包里跑`swift test`也默认用完整范围。

```bash
./scripts/test-core.sh full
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

脚本用`Config/Testing.xcconfig`隔离包标识，按模拟器复用各自的构建目录，跑完不论成败都卸掉测试包。模拟器里装有日常使用的斟酌，自己调`xcodebuild`也要带`-xcconfig Config/Testing.xcconfig`，跑完自己卸。同一台一次跑一条命令。

| 方案 | 范围 |
| --- | --- |
| `Models` | 日常模型、文件协调、系统文稿等，仍需要App宿主 |
| `Interaction` | 开真实窗口、呈现网页、使用系统剪贴板等交互。与`Models`互补 |
| `Full`（默认） | 全部模型和界面测试，含截图工具 |

```bash
# 日常。改了具体交互可以直接点名，指定用例用Full避免被方案过滤
node scripts/test-simulator.mjs Models "$iphone_id"
node scripts/test-simulator.mjs Full "$iphone_id" -only-testing:MDMdEModelTests/EditorPlaceTests
# 交互改动较广
node scripts/test-simulator.mjs Interaction "$ipad_id"
```

只跑一条可在类名后加`/方法名`。脚本从结果包核对数量，零条通过会报错。指定多条时还要逐条核对实际执行的方法和跳过原因。失败时保留临时结果包；成功也想保留，传`-resultBundlePath`指定一个尚不存在的路径。

用到[系统剪贴板](pitfalls/clipboard-drag-and-files.md)的测试只在一台上串行跑，另一台可以同时跑`Models`。

新模型用例自动进`Models`。需要交互环境的，类名或`类名/方法名()`同时放进`Config/Interaction.xctestplan`的`selectedTests`和`Config/Models.xctestplan`的`skippedTests`。只有个别方法要开窗口或写剪贴板时单列方法。调整分组、增删或改名后，以及跑全量时，让Xcode枚举一次，核对两组合起来恰好是全部模型用例：

```bash
node scripts/test-simulator.mjs check "$iphone_id"
```

每个阶段收尾时按用时看最慢的几类，核对新增用例是否已有相同前提、操作和断言。只差输入的合成表，保留每个输入和失败位置。批量对照先查答案数量，避免只比较一部分。删用例前核对覆盖它的用例仍会抓到原缺陷。

## 界面回归

类是`MDMdEUITests/MDMdERegressionTests`，有的只在iPhone上跑，有的只在iPad上跑。平时只跑改到的那几条：

```bash
node scripts/test-simulator.mjs Full "$iphone_id" \
  -only-testing:MDMdEUITests/MDMdERegressionTests/testCollapsedFileSheetShowsFiveButtons
```

跑全量时两台先后各跑一次`Full`，不要并发，两台合起来每条至少过一次。`MDMdEScenarioTests`是按脚本截图的工具，没给脚本时会跳过，不计入回归。iPad边栏改名另跑五轮：

```bash
node scripts/test-simulator.mjs Full "$iphone_id"
node scripts/test-simulator.mjs Full "$ipad_id"
node scripts/test-simulator.mjs Full "$ipad_id" \
  -only-testing:MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText \
  -test-iterations 5
```

## 构建和产物

Debug、Release都不能有源码警告，包里的预览资源要和仓库里逐文件一致：

```bash
check_dir="$(mktemp -d)"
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

包里的轮数在`SequenceRun.seeds`统一定。`MDMDE_TEST_PROFILE=quick`选快速档。单独重放或加量直接运行`swift test`，种子优先于组数，组数优先于档位，只改变指定的那组。整套脚本会检查有没有遗留的重放变量。

```bash
(cd Packages/MarkdownCore && MDMDE_BACKUP_SEED=673 swift test --filter testRandomBackupSequences)
(cd Packages/MarkdownCore && MDMDE_SYNC_SEQUENCES=5000 swift test --filter testRandomSequencesKeepTheInvariants)
```

几组要同时跑，先编好，再用`xcrun xctest`直接跑（`swift test`一次只能跑一个）。发布版里任务的先后和调试版不一样，撞得到别的次序。类名写错时执行0条，也不报错，要看条数：

```bash
(cd Packages/MarkdownCore && swift build -c release --build-tests -Xswiftc -enable-testing)
(cd Packages/MarkdownCore && MDMDE_BLOCKS_SEQUENCES=500000 xcrun xctest -XCTest MarkdownCoreTests.BlockParityTests .build/release/MarkdownCoreTests.xctest)
```

`MDMDE_<组>_SEED=<种子>`重放一组，`MDMDE_<组>_SEQUENCES=<组数>`改组数。模拟器里跑的，变量名前面都要加`TEST_RUNNER_`。
会话的几组，先后不全由种子决定（[坑](pitfalls/swift-and-system-apis.md)）：报出来的种子用报它的那种构建重放几十遍，过了一遍不算没事。
改到哪一块，就把那一组多跑一些：包里通常至少跑5000组（完整档更多时保留更多的），模拟器上的多跑几百组。升级markdown-it或改了`BlockParser`，`BLOCKS`跑到50万篇（约一分钟）。

| 组 | 测什么 | 用例 |
| --- | --- | --- |
| `SESSION` | 会话打开、保存、关闭 | 包：`testRandomSessionSequences` |
| `DAMAGE` | 原件坏了又修好时的输入、转换、冲突处理 | 包：`testRandomDamageSequencesNeverLoseBytes` |
| `RETENTION` | 会话去留 | 包：`testRandomRetentionSequences` |
| `BACKUP` | 备份写到一半中断 | 包：`testRandomBackupSequences` |
| `RECOVERY` | 重开App后恢复没存的字，途中来文件操作、取消、外部修改、冻结 | 包：`testRandomRecoveryInterruptions` |
| `INTERLEAVE`、`QUEUE` | 等待途中插进别的操作、排队 | 包：`testRandomInterleavedSessionSequences`、`testRandomQueuedSessionSequences` |
| `EXTERNAL_MOVE` | 外部移动、删除 | 包：`testRandomExternalMoveAndDeleteSequences`、`testRandomMoveDuringHeldSave` |
| `FREEZE` | iCloud整块冻结与恢复 | 包：`testRandomICloudFreezeSequences` |
| `SYNC` | 设置与收藏同步 | 包：`testRandomSequencesKeepTheInvariants` |
| `FOLDER_INTERLEAVING`、`FOLDER_RELOCATION` | 外部文件夹换了地方、移除、两行并成一行时的会话和在途操作 | 包：`FolderInterleavingTests`、`FolderRelocationTests` |
| `SCAN` | 各份文件扫描的先后 | 包：`ScanSchedulerTests.testRandomInterleavings` |
| `COORDINATION`、`FILE_OPERATION` | 文件协调、文件操作随机停 | 包：`FileCoordinationTests`、`FileOperationTests` |
| `DIALOG`、`NOTICE` | 弹窗、横幅的先后 | 包：`DialogSequenceTests`、`NoticeBoardTests` |
| `BLOCKS`、`EMPHASIS` | 编辑区切的块、块里的强调和预览一样，一个种子一篇 | 包：`BlockParityTests` |
| `RESTYLE` | 改字以后，变了样的段落都重套，没变的不重套 | 包：`RestyleTests` |
| `FORMAT` | 格式栏加粗、斜体、划掉的正好是选中的字，拿预览的解析器核对 | 包：`FormatBarParityTests` |
| `FORMAT_LINES` | 选中几行、几格时每一截都加上或者都去掉，拿预览的解析器核对 | 包：`FormatBarParityTests.testRandomLines` |
| `LIST_FORMAT` | 统一格式以后预览出来一样，再来一次没有可改的 | 包：`ListFormatTests` |
| `LONG_TEXT` | 长文的快写法和原来的逐项一样 | 包：`LongTextComparisonTests` |
| `TARGET`、`DIALOG_UI` | 回答落在谁身上、真的弹出来 | 模拟器：`WindowDialogTests`、`WindowDialogPresentationTests` |
| `LAUNCH` | 启动时各份数据的先后 | 模拟器：`LaunchStageSequenceTests` |
| `PERMIT` | iCloud的许可还作数，就一定还能写 | 模拟器：`ICloudPermitTests.testAValidPermitMeansICloudCanBeWritten` |
| `MOUNT`、`FOLDER` | 外部文件夹挂载；几个窗口同时打开、重选、移除，外面同时改名 | 模拟器：`ExternalFolderMountTests`、`ExternalFolderSequenceTests` |
