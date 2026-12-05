# 实验 05：Safari 式标签页

**状态：只有交互原型的源码，通过了语法检查，未编译。** 这一块没有可以直接复用的轮子，要自己画。

## 要回答的问题（结论写进 `docs/decisions.md` 的 ADR-006）

1. 「起始页就是文件列表、在起始页里打开文件会替换当前标签页」这套模型用起来顺不顺？
2. iPhone 上「顶部标题栏 + 底部工具栏 + 总览网格」够不够用，要不要像 iPad 一样加标签条？
3. 预览、差异作为独立标签页打开，还是与编辑器并排，哪种是默认？

## 怎么跑

```bash
brew install xcodegen
```

```bash
xcodegen generate
```

```bash
open TabsSpike.xcodeproj
```

在 iPad 模拟器上看到的是侧边栏加标签条，在 iPhone 模拟器上看到的是顶部标题栏、底部工具栏和总览网格。

## 关于「逆向 Safari」

- **调用 Safari 的私有类或接口不可行。** 审核指南 2.5.1 只允许公开接口，私有接口也随时会变。
- **反编译 Safari 来抄实现没有必要，也有许可协议上的问题。**
- **可行的做法是照着行为重做。** 录屏逐帧量尺寸和动画曲线，对照《iPhone 使用手册》里对各布局的描述，
  用公开的集合视图、拖放和 Liquid Glass 接口实现。Safari 的行为拆解见 `docs/safari-tabs.md`。
- **更省事的是读开源浏览器的代码。** 它们已经用公开接口做出了同类界面：

| 项目 | 许可证 | 值得看的部分 |
| --- | --- | --- |
| [Firefox for iOS](https://github.com/mozilla-mobile/firefox-ios) | MPL-2.0 | `firefox-ios/Client/Frontend/Browser/Tabs/Views/` 下的标签页总览（`TabDisplayView.swift`、`TabTrayViewController.swift`） |
| [DuckDuckGo](https://github.com/duckduckgo/apple-browsers) | Apache-2.0 | `iOS/DuckDuckGo/TabSwitcher/TabSwitcherViewController.swift` |
| [Chromium](https://github.com/chromium/chromium) | BSD | `ios/chrome/browser/tab_switcher/ui_bundled/tab_grid/`，同级目录里还有 iPad 的标签条 |

以上三个路径在 2026-12-05 确认存在。MPL-2.0、Apache-2.0、BSD 的代码都可以并入本项目选定的 GPLv3。

调研细节见 `docs/research/apple_platform.md` 第 3 节。
