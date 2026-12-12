// 实验开关：给可拖拽排序的标签/卡片挂不挂长按菜单。
// 2026-12-12 已验过，iOS 27 `.reorderable()` 松手缩小与菜单无关；开关留着供以后系统版本对比。

import SwiftUI

struct ReorderContextMenu<MenuContent: View>: ViewModifier {
    let isEnabled: Bool
    private let menuContent: () -> MenuContent

    init(isEnabled: Bool, @ViewBuilder menuContent: @escaping () -> MenuContent) {
        self.isEnabled = isEnabled
        self.menuContent = menuContent
    }

    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu(menuItems: menuContent)
        } else {
            content
        }
    }
}
