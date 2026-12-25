// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 更改写不回原文件时的几处界面文字（修复重构计划 3E-6、R11）：
//   · 关标签页、切走文稿时这一篇离不开，弹的补救框（`WindowDialogs`）：四种原因各自的标题、说明和按钮；
//   · 文稿页顶部的横幅（`DocumentTabView`）：iCloud 冻结（不正常、恢复待重载）、和原件断开（已在别处被删除/移走）、有冲突没解决、因编码只读。
// 界面只取用，模型测试逐字钉住（`UnsavedChangesWordingTests`）；文件操作被挡下时的说明在 `FileOperationBlocked`。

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

    /// 按离不开的原因取字。`iCloudIsAbnormal` 为 true 表示 iCloud 当前处于不正常态（含连接中）；为 false 表示 iCloud 已恢复、等待重新载入（决定二12）。
    init(request: PendingUnsavedClose, iCloudIsAbnormal: Bool, copyLocation: String) {
        let reason = request.reason
        title = Self.title(for: reason, documentName: WorkspacePath.name(of: request.path), iCloudIsAbnormal: iCloudIsAbnormal)
        message = Self.message(for: reason, iCloudIsAbnormal: iCloudIsAbnormal, copyLocation: copyLocation)
        if reason == .conflict(hasLocalChanges: false) {
            // 此设备上没有要保住的更改：离开不丢东西，冲突留到下次打开再解决
            keepCopyButton = nil
            leaveButton = "稍后解决"
            leaveDiscardsChanges = false
        } else {
            // 其余几种都叫「另存副本」，和横幅上的按钮同名
            keepCopyButton = "另存副本"
            leaveButton = "放弃更改"
            leaveDiscardsChanges = true
        }
    }

    private static func title(
        for reason: PendingUnsavedClose.Reason,
        documentName name: String,
        iCloudIsAbnormal: Bool
    ) -> String {
        switch reason {
        case .saveFailed: "无法保存“\(name)”"
        case .conflict: "“\(name)”已在别处被修改"
        case .deletedRemotely: "“\(name)”的原文件不可用"
        case .iCloudFrozen:
            iCloudIsAbnormal ? "iCloud不可用，无法保存“\(name)”" : "无法保存“\(name)”"
        }
    }

    private static func message(
        for reason: PendingUnsavedClose.Reason,
        iCloudIsAbnormal: Bool,
        copyLocation: String
    ) -> String {
        switch reason {
        case .saveFailed:
            "原文件可能暂时不可用，或没有写入权限。可以将副本另存到“\(copyLocation)”。"
        case .conflict(hasLocalChanges: true):
            "冲突尚未解决，无法保存更改。可以将副本另存到“\(copyLocation)”，或取消后解决冲突。"
        case .conflict(hasLocalChanges: false):
            "冲突尚未解决。此设备上没有未保存的更改，各个版本都会保留，可以下次打开时再解决。"
        case .deletedRemotely:
            "更改无法写回原文件。可以将副本另存到“\(copyLocation)”。"
        case .iCloudFrozen:
            if iCloudIsAbnormal {
                "iCloud当前不可用，无法保存更改。可以将副本另存到“\(copyLocation)”。"
            } else {
                "文稿尚未重新载入，无法保存更改。可以将副本另存到“\(copyLocation)”，或取消后重新载入。"
            }
        }
    }
}

/// 文稿页顶部横幅的标题和说明。按钮在界面上（`DocumentTabView`）。
struct DocumentBannerWording: Equatable {
    let title: String
    let message: String

    /// 和原件断开了（修复重构计划 1B、R6）：按是否有可打开的新位置写。
    static func detached(
        _ detachment: DocumentSession.Detachment,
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
        }
    }

    /// iCloud 冻结横幅（R11 拟稿，待作者按九1确认）：
    /// 不正常（含连接中）时提示 iCloud 不可用；恢复后提示「iCloud已恢复」并提供「重新载入」。
    static func frozen(
        hasUnsavedChanges: Bool,
        isRecovered: Bool,
        recoveryKind: ICloudRecoveryKind?,
        showsRecoveryNotice: Bool = false
    ) -> DocumentBannerWording {
        if isRecovered {
            switch (recoveryKind, hasUnsavedChanges) {
            case (.accountChanged, true):
                return DocumentBannerWording(
                    title: "iCloud已恢复",
                    message: "Apple账号已切换。重新载入后未保存的更改将保留为只读副本，也可先另存副本。"
                )
            case (.accountChanged, false):
                return DocumentBannerWording(
                    title: "iCloud已恢复",
                    message: "Apple账号已切换。轻点“重新载入”以打开当前账号的文稿。"
                )
            case (_, true):
                return DocumentBannerWording(
                    title: "iCloud已恢复",
                    message: "无法保存更改，请重新载入以核对原文件，或先另存副本。"
                )
            case (_, false):
                return DocumentBannerWording(
                    title: "iCloud已恢复",
                    message: "轻点“重新载入”以恢复编辑。"
                )
            }
        }
        if hasUnsavedChanges {
            return DocumentBannerWording(
                title: showsRecoveryNotice ? "恢复了未保存的更改" : "iCloud不可用，无法保存更改",
                message: showsRecoveryNotice
                    ? "iCloud当前不可用，已暂停编辑和自动保存。可以另存副本，或等待iCloud恢复后重新载入。"
                    : "已暂停编辑和自动保存。可以另存副本，或等待iCloud恢复后重新载入。"
            )
        }
        return DocumentBannerWording(
            title: "iCloud不可用",
            message: "文稿暂时只读。等待iCloud恢复后可重新载入。"
        )
    }

    /// 有冲突没解决（外部修改冲突，含 iCloud 冲突版本）。
    static let externalConflict = DocumentBannerWording(
        title: "这篇文稿已在别处被修改",
        message: "解决冲突后可继续编辑。未选中的不同版本会自动另存为“冲突副本”。"
    )

    /// 因为编码只读。有损坏的UTF-8不能换编码，也不能转换（`DocumentEncoding.isSelectable`）。
    static func readOnly(_ encoding: DocumentEncoding) -> DocumentBannerWording {
        let message = switch encoding {
        case .utf8, .legacy:
            "这篇文稿不是UTF-8编码。文字显示正确时，可以转为UTF-8并编辑。"
        case .damaged:
            "文件有损坏，无法读出的文字显示为“\u{FFFD}”。为保留原来的内容，无法编辑。"
        case .undetermined(.some):
            "无法确定文字编码，正在按推测的编码显示。请核对文字，不正确时选择其他编码。"
        case .undetermined(nil):
            "无法确定文字编码，文件也可能有损坏。请选择能正常显示文字的编码。"
        }
        return DocumentBannerWording(title: "以只读方式打开", message: message)
    }
}
