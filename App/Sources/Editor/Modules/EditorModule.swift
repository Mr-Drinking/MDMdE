// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 编辑器模块协议（ADR-012）：
// 每个功能是一个独立模块，有明确的建立（install）与拆除（teardown）时机，
// 依赖通过初始化参数显式注入，模块之间直接调用方法，不经通知中心中转。

import UIKit

@MainActor
protocol EditorModule: AnyObject {
    func install()
    func teardown()
    func preferencesDidChange(_ preferences: EditorPreferences)
    func documentDidReload()
}

extension EditorModule {
    func preferencesDidChange(_ preferences: EditorPreferences) {}
    func documentDidReload() {}
}
