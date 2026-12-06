// 纯 SwiftUI 标签页与工作区交互原型（第 4 轮：按新版手绘草图重构）。
// 最低系统 iOS / iPadOS 27.2，优先使用原生 SwiftUI 控件、Liquid Glass 与流畅动画。

import SwiftUI

@main
struct TabsSpikeApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            WorkspaceShell()
                .environment(model)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建标签页") {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.newTab()
                    }
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("重新打开已关闭的标签页") {
                    if let first = model.recentlyClosed.first {
                        withAnimation(.snappy(duration: 0.22)) {
                            model.reopenClosedTab(first.id)
                        }
                    }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.recentlyClosed.isEmpty)

                Button("新建文稿") {
                    model.createDocument()
                }
                .keyboardShortcut("n", modifiers: .command)

                Divider()

                Button("关闭标签页") {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.closeCurrentTab()
                    }
                }
                .keyboardShortcut("w", modifiers: .command)
            }

            CommandMenu("导航") {
                Button("聚焦搜索与路径栏") {
                    model.beginAddressEditing(mode: .files)
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("快速打开文件") {
                    model.beginAddressEditing(mode: .files)
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("全局搜索") {
                    model.beginAddressEditing(mode: .text)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Button("打开 Git 工作台") {
                    if let firstRepo = model.gitWorkspaces.first?.name {
                        model.openGitTab(repo: firstRepo)
                    }
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                Divider()

                Button("切换预览") {
                    model.tapPreview(regularWidth: true)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.currentDocument == nil)

                Button("上一个标签页") {
                    model.selectAdjacentTab(delta: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])

                Button("下一个标签页") {
                    model.selectAdjacentTab(delta: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            }
        }
    }
}
