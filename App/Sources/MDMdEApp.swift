// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 斟酌（MDMdE）正式应用入口（iOS / iPadOS 27.2，Swift 6，默认 MainActor 隔离）。

import SwiftUI

@main
struct MDMdEApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WorkspaceShell()
                .environment(model)
                .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                .onAppear {
                    model.applyWindowInterfaceStyle()
                }
                .onChange(of: model.editorPreferences.theme) { _, _ in
                    model.applyWindowInterfaceStyle()
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        model.applyWindowInterfaceStyle()
                        model.handleSceneDidBecomeActive()
                    case .inactive:
                        model.handleSceneWillResignInactive()
                    case .background:
                        model.handleSceneDidEnterBackground()
                    @unknown default:
                        break
                    }
                }
                .onOpenURL { url in
                    handleIncomingFileURL(url)
                }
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
            model.mountFolder(url: url, replacingWorkspaceID: nil)
        } else {
            // 若该文件已在某个已挂载工作区内，直接定位打开；否则挂载其所在父文件夹并打开
            let standardized = url.standardizedFileURL
            if let existingPath = model.store.urlByLogicalPath.first(where: { $0.value.standardizedFileURL == standardized })?.key {
                model.openFile(existingPath)
            } else {
                let parent = url.deletingLastPathComponent()
                model.mountFolder(url: parent, replacingWorkspaceID: nil)
                if let matched = model.store.urlByLogicalPath.first(where: { $0.value.standardizedFileURL == standardized })?.key {
                    model.openFile(matched)
                }
            }
        }
    }
}
