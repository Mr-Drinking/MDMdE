// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 更改写不回原文件时的几处界面文字（修复重构计划 3E-6，用词是作者 2026-12-17 早上定的）：
//   · 关标签页、切走文稿时这一篇离不开，弹的补救框（`WorkspaceShell`）：四种原因各自的标题、说明和按钮；
//   · 文稿页顶部的横幅（`DocumentTabView`）：和原件断开（已在别处被删除、iCloud 不可用时锁住）、有冲突没解决。
// 界面只取用，模型测试逐字钉住（`UnsavedChangesWordingTests`）。换 Apple 账号时的提示在 `SharedAppStore.accountChangeNotice`，
// 文件操作被挡下时的说明在 `FileOperationBlocked`。

import Foundation
import MarkdownCore

/// 关标签页、切走文稿时这一篇离不开（`PendingUnsavedClose`），补救框上的文字。
struct UnsavedCloseWording: Equatable {
    let title: String
    let message: String
    /// 另存一份再离开（`WindowModel.resolveUnsavedClose(_:keepCopy: true)`）的按钮。此设备上没有要保住的更改时
    /// （没有更改的冲突）没有这个按钮。
    let keepCopyButton: String?
    /// 不另存、直接离开（`keepCopy: false`）的按钮。
    let leaveButton: String
    /// 直接离开会丢掉更改，按钮画成破坏性的。没有更改的冲突离开不丢东西，各个版本都留在磁盘上。
    let leaveDiscardsChanges: Bool

    /// 按离不开的原因取字。`request` 为 nil 是补救框正在收起（请求已经清掉）：标题空着，说明和按钮照存不进的那一种。
    init(request: PendingUnsavedClose?, iCloudState: ICloudAvailabilityState, copyLocation: String) {
        let reason = request?.reason ?? .saveFailed
        title = request.map {
            Self.title(for: $0.reason, documentName: WorkspacePath.name(of: $0.path), iCloudState: iCloudState)
        } ?? ""
        message = Self.message(for: reason, copyLocation: copyLocation)
        if reason == .conflict(hasLocalChanges: false) {
            // 此设备上没有要保住的更改：离开不丢东西，冲突留到下次打开再解决
            keepCopyButton = nil
            leaveButton = "稍后解决"
            leaveDiscardsChanges = false
        } else {
            // 四种原因都叫「另存副本」，和横幅上的按钮同名
            keepCopyButton = "另存副本"
            leaveButton = "放弃更改"
            leaveDiscardsChanges = true
        }
    }

    private static func title(
        for reason: PendingUnsavedClose.Reason,
        documentName name: String,
        iCloudState: ICloudAvailabilityState
    ) -> String {
        switch reason {
        case .saveFailed: "无法保存“\(name)”"
        case .conflict: "“\(name)”已在别处被修改"
        case .deletedRemotely: "“\(name)”的原文件不可用"
        case .iCloudUnavailable: iCloudState.lockedDocumentTitlePrefix + "无法保存“\(name)”"
        }
    }

    private static func message(for reason: PendingUnsavedClose.Reason, copyLocation: String) -> String {
        switch reason {
        case .saveFailed:
            "原文件可能暂时不可用，或没有写入权限。可以将副本另存到“\(copyLocation)”。"
        case .conflict(hasLocalChanges: true):
            "冲突尚未解决，无法保存更改。可以将副本另存到“\(copyLocation)”，或取消后解决冲突。"
        case .conflict(hasLocalChanges: false):
            "冲突尚未解决。此设备上没有未保存的更改，各个版本都会保留，可以下次打开时再解决。"
        case .deletedRemotely:
            "更改无法写回原文件。可以将副本另存到“\(copyLocation)”。"
        case .iCloudUnavailable:
            "即使iCloud恢复，更改也不会写回原文件。可以将副本另存到“\(copyLocation)”。"
        }
    }
}

/// 文稿页顶部横幅的标题和说明。按钮在界面上（`DocumentTabView`）。
struct DocumentBannerWording: Equatable {
    let title: String
    let message: String

    /// 和原件断开了（修复重构计划 1B、3E-6 第 1 件、R6）：按断开的原因与是否有可打开的新位置写。
    static func detached(
        _ detachment: DocumentSession.Detachment,
        iCloudState: ICloudAvailabilityState,
        movedToNewLocation: Bool = false,
        canOpenNewLocation: Bool = false
    ) -> DocumentBannerWording {
        switch detachment {
        case .deletedRemotely where movedToNewLocation:
            DocumentBannerWording(
                title: "原文件已移走",
                message: canOpenNewLocation
                    ? "更改不会写回新位置。可以打开新位置、另存副本，或关闭标签页。"
                    : "更改不会写回原文件。可以另存副本，或关闭标签页。"
            )
        case .deletedRemotely:
            DocumentBannerWording(
                title: "原文件不可用",
                message: "更改不会写回原文件。请另存副本，或关闭标签页放弃更改。"
            )
        case .iCloudUnavailable:
            DocumentBannerWording(
                title: iCloudState.lockedDocumentTitlePrefix + "无法保存更改",
                message: "自动保存已暂停。即使iCloud恢复，更改也不会写回原文件。可以另存副本，或关闭标签页。"
            )
        }
    }

    /// 有冲突没解决（外部修改冲突，含 iCloud 冲突版本）。
    static let externalConflict = DocumentBannerWording(
        title: "这篇文稿已在别处被修改",
        message: "解决冲突后可继续编辑。未选中的不同版本会自动另存为“冲突副本”。"
    )
}

extension ICloudAvailabilityState {
    /// iCloud 不可用时锁住的文稿（`DocumentSession.Detachment.iCloudUnavailable`），横幅和补救框标题的前半句（作者 2026-12-17 定）。
    /// 断开是永久的，iCloud 恢复以后也不写回，所以看 App 此刻的状态，不看断开那时的：此刻不可用（`.unavailable`：没登录
    /// Apple 账号或没给斟酌开 iCloud 云盘、容器接不上）才带「iCloud不可用，」；首次连接和换号（`.loading`）、已接好（`.available`）、
    /// 在斟酌设置里关了 iCloud 云盘（`.disabledByUser`）都不带。同一账号重连时传入上次已确定的状态。
    var lockedDocumentTitlePrefix: String {
        if case .unavailable = self { return "iCloud不可用，" }
        return ""
    }
}
