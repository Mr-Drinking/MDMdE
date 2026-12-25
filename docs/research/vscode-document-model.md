# VS Code的文稿模型与FSNotes的反例

文稿会话、备份、同步、弹窗和启动的设计（[ADR-007](../decisions/007-workspace/README.md)）借鉴了VS Code。只借设计，没有搬代码；以后要移植代码段，按[ADR-009](../decisions/009-license/dependencies.md)登记，并重新生成第三方声明。

路径在`src/vs/`下，核对的是2026-12-18的`main`分支。

| 机制 | 做法 | 源码 |
| --- | --- | --- |
| 热退出备份 | 有改动后约1秒（开自动保存时2秒）写备份，持续打字往后推；保存成功或「不保存」才删；关窗口、退出不问，下次自动恢复；备份写不进才弹框 | `workbench/services/workingCopy/common/workingCopyBackupTracker.ts`、`electron-browser/workingCopyBackupTracker.ts` |
| 文稿有主人，标签页只是引用 | 有改动的模型只能「保存」或「还原」才离开 | `workbench/services/workingCopy/common/workingCopyService.ts`、`textfile/common/textFileEditorModelManager.ts` |
| 外部删除成「孤儿」 | 不跟随外部改名；内容留着可另存；判定前等100毫秒再查 | `textfile/common/textFileEditorModel.ts` |
| 保存串行、带版本号 | 同一篇一次只跑一个保存；存完版本变了不标已保存；磁盘被改过就报冲突 | `textFileEditorModel.ts`、`base/common/async.ts` |
| 同步三方合并 | 本机、云端、基线；带版本号写，被拒重读重并；写成功以后才存基线；内容有错就中止，不当成空；登录失效关同步、清基线 | `platform/userDataSync/common/`（`settingsSync.ts`、`abstractSynchronizer.ts`、`userDataAutoSyncService.ts`） |
| 文件变化合并 | 先删后加算修改、先加后删忽略、文件夹删除折叠 | `platform/files/common/watcher.ts` |
| 路径身份 | 大小写看文件系统能力；第一次出现的写法作标准写法 | `platform/uriIdentity/common/uriIdentityService.ts` |
| 弹窗排队 | 一次一个，后来的等；后台错误走通知 | `workbench/common/dialogs.ts`、`textFileSaveErrorHandler.ts` |
| 启动阶段 | Starting、Ready、Restored、Eventually | `workbench/services/lifecycle/common/lifecycle.ts` |
| 测试工具 | 内存文件系统、假时钟 | `platform/files/common/inMemoryFilesystemProvider.ts`、`base/test/common/timeTravelScheduler.ts` |

VS Code不管云盘账号，iCloud整块冻结没有对应的机制，参考的是FSNotes的反例：拿不到iCloud容器就悄悄改用本机目录，用户以为笔记丢了（问题记录#1864、#1892）。
见`FSNotesCore/Business/Storage.swift`的`getRoot()`、`FSNotes iOS/Preferences/SettingsViewController.swift`的`switchValueDidChange`。斟酌不悄悄换，页面留在原处、说清楚。
