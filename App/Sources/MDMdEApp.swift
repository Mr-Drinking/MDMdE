// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 斟酌（MDMdE）正式应用入口（iOS / iPadOS 27.2，Swift 6，默认 MainActor 隔离）。
// 多窗口（作者定：保留）：应用级 SharedAppStore 跨窗口共享工作区、会话池与偏好；
// 每个窗口一个 WindowModel，标签页、弹窗、前后台状态各管各的（审计第四节第 2 条）。

import MarkdownCore
import SwiftUI
import UIKit

@main
struct MDMdEApp: App {
    @State private var shared = SharedAppStore()

    var body: some Scene {
        WindowGroup(id: MDMdEApp.mainWindowID) {
            WindowRootView(shared: shared)
        }
        .commands {
            MDMdECommands()
        }
    }

    static let mainWindowID = "main"
}

extension FocusedValues {
    /// 当前获得焦点的窗口的模型，供菜单栏与外接键盘快捷键按窗口取用。
    @Entry var windowModel: WindowModel?
}

/// 每个窗口的根视图：持有本窗口的 WindowModel，观察本窗口自己的 scenePhase。
private struct WindowRootView: View {
    let shared: SharedAppStore
    @State private var window: WindowModel
    @Environment(\.scenePhase) private var scenePhase

    init(shared: SharedAppStore) {
        self.shared = shared
        _window = State(initialValue: WindowModel(shared: shared))
    }

    var body: some View {
        WorkspaceShell()
            .environment(window)
            .preferredColorScheme(shared.editorPreferences.theme.colorScheme)
            .focusedSceneValue(\.windowModel, window)
            .background {
                WindowSceneReader { scene in
                    window.windowScene = scene
                }
            }
            .onAppear {
                window.applyWindowInterfaceStyle()
            }
            // 只在窗口的场景真正断开时注销。不用 onDisappear：全屏弹出标签页总览时根视图也会收到它，
            // 那时注销会把本窗口的编辑器全部拆掉
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { note in
                if let scene = note.object as? UIWindowScene, scene === window.windowScene {
                    shared.unregisterWindow(window.windowID)
                }
            }
            .onChange(of: shared.editorPreferences.theme) { _, _ in
                window.applyWindowInterfaceStyle()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    window.applyWindowInterfaceStyle()
                    window.handleSceneDidBecomeActive()
                case .inactive:
                    window.handleSceneWillResignInactive()
                case .background:
                    window.handleSceneDidEnterBackground()
                @unknown default:
                    break
                }
            }
            .onOpenURL { url in
                handleIncomingFileURL(url)
            }
    }

    /// 从系统「文件」App 用「斟酌」打开文件夹或文稿时的入口。
    private func handleIncomingFileURL(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        if accessed {
            url.stopAccessingSecurityScopedResource()
        }
        if isDir {
            window.mountFolder(url: url, replacingWorkspaceID: nil, revealAfterMount: true)
            return
        }
        // 已在某个工作区里：直接打开。否则只登记这一个文件（系统只授权了这个文件），不去挂载它的父文件夹（审计第一节）
        let standardized = url.standardizedFileURL.resolvingSymlinksInPath()
        if let existingPath = shared.store.urlByLogicalPath.first(where: {
            $0.value.standardizedFileURL.resolvingSymlinksInPath() == standardized
        })?.key {
            window.openFile(existingPath, inNewTab: window.currentPage != .startPage)
            return
        }
        let logicalPath = shared.store.registerExternalSingleFile(url: url)
        window.openFile(logicalPath, inNewTab: window.currentPage != .startPage)
    }
}

/// 读出 SwiftUI 视图所在的 UIWindowScene（共享表单、关闭窗口要用）。只用公开接口。
private struct WindowSceneReader: UIViewRepresentable {
    let onChange: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onWindowChange = onChange
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onWindowChange = onChange
    }

    final class ProbeView: UIView {
        var onWindowChange: ((UIWindowScene?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window?.windowScene)
        }
    }
}

// MARK: - 菜单栏与外接键盘快捷键（审计第十节第 7 部分）

private struct MDMdECommands: Commands {
    @FocusedValue(\.windowModel) private var window
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建窗口") {
                openWindow(id: MDMdEApp.mainWindowID)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("新建标签页") {
                window?.newTab()
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(window == nil)

            Button("重新打开关闭的标签页") {
                window?.reopenMostRecentlyClosedTab()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(window?.recentlyClosed.isEmpty ?? true)

            Button("新建文稿") {
                window?.requestCreateDocument()
            }
            .keyboardShortcut("n", modifiers: [.command, .option])
            .disabled(window == nil)

            Button("打开文件夹…") {
                window?.requestOpenExternalFolder()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(window == nil)
        }

        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                window?.presentSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(window == nil)
        }

        CommandMenu("前往") {
            Button("打开位置…") {
                window?.beginAddressEditing(mode: .files)
            }
            .keyboardShortcut("l", modifiers: .command)

            Button("快速打开…") {
                window?.beginAddressEditing(mode: .files)
            }
            .keyboardShortcut("k", modifiers: .command)

            Button("在全部文稿中查找…") {
                window?.beginAddressEditing(mode: .text)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Divider()

            Button("返回") {
                window?.goBackAlongTrail()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!(window?.canGoBackAlongTrail ?? false))

            Button("前进") {
                window?.goForwardAlongTrail()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!(window?.currentTab.canGoForwardInHistory ?? false))

            Divider()

            Button("显示下一个标签页") {
                window?.selectAdjacentTab(offset: 1)
            }
            .keyboardShortcut(.tab, modifiers: .control)

            Button("显示上一个标签页") {
                window?.selectAdjacentTab(offset: -1)
            }
            .keyboardShortcut(.tab, modifiers: [.control, .shift])

            Button("显示标签页概览") {
                window?.openTabOverview()
            }
            .keyboardShortcut("\\", modifiers: [.command, .shift])

            Button("关闭标签页") {
                window?.closeCurrentTab()
            }

            Divider()

            ForEach(1...9, id: \.self) { number in
                Button("第\(number)个标签页") {
                    window?.selectTab(atPosition: number)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
        }

        // 宽屏用的是系统分栏，系统自己往菜单里放「显示边栏」「隐藏边栏」（⌃⌘S）。这里再放一个同快捷键的命令，
        // iPad 构建菜单栏时会抛「快捷键重复」的异常直接闪退（0.1.4 模拟器复现）。所以只在窄屏放打开文件面板的命令，且不占 ⌃⌘S。
        CommandGroup(before: .sidebar) {
            if let window, !window.usesSidebarLayout {
                Button(window.isFileSheetExpanded ? "收起文件" : "显示文件") {
                    window.toggleSidebarFromCommand()
                }
            }
        }
    }
}
