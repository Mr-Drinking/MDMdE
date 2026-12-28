// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

// 更改写不回原文件时的界面文字，逐字钉住（修复重构计划 3E-6、R11）：关标签页、切走文稿时的补救框
// （`UnsavedCloseWording`，四种原因），文稿页上和原件断开、iCloud 冻结、有冲突、因编码只读的横幅（`DocumentBannerWording`）。
//
// iCloud 冻结的那一种，补救框标题按 iCloud 此刻是否仍不正常（含连接中）决定是否带「iCloud不可用，」（决定二12）。
// 其余几种原因不随 iCloud 状态变。
@MainActor
final class UnsavedChangesWordingTests: XCTestCase {

    /// 「笔记/年度计划.md」因为 `reason` 离不开时的补救框。
    private func alert(_ reason: PendingUnsavedClose.Reason, iCloudIsAbnormal: Bool) -> UnsavedCloseWording {
        UnsavedCloseWording(
            request: PendingUnsavedClose(path: "笔记/年度计划.md", sessionID: UUID(), mutationRevision: 0, tabIDs: [], reason: reason, retry: {}),
            iCloudIsAbnormal: iCloudIsAbnormal, copyLocation: "斟酌笔记"
        )
    }

    /// 这一种补救框的文字不随 iCloud 状态变：正常与不正常下取出来都一样，返回其中一份。
    private func alertIgnoringICloudState(
        _ reason: PendingUnsavedClose.Reason,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> UnsavedCloseWording {
        let abnormal = alert(reason, iCloudIsAbnormal: true)
        let recovered = alert(reason, iCloudIsAbnormal: false)
        XCTAssertEqual(abnormal, recovered, "不随 iCloud 状态变", file: file, line: line)
        return abnormal
    }

    // MARK: - 补救框

    /// 存不进（原文件暂时不可用、没有写入权限、磁盘满）。
    func testAlertWhenChangesCannotBeSaved() {
        let wording = alertIgnoringICloudState(.saveFailed)
        XCTAssertEqual(wording.title, "无法保存“年度计划.md”")
        XCTAssertEqual(wording.message, "原文件可能暂时不可用，或没有写入权限。可以将副本另存到“斟酌笔记”。")
        XCTAssertEqual(wording.keepCopyButton, "另存副本")
        XCTAssertEqual(wording.leaveButton, "放弃更改")
        XCTAssertTrue(wording.leaveDiscardsChanges)
    }

    /// 有冲突没解决，此设备上有未保存的更改。
    func testAlertForConflictWithChanges() {
        let wording = alertIgnoringICloudState(.conflict(hasLocalChanges: true))
        XCTAssertEqual(wording.title, "“年度计划.md”已在别处更改")
        XCTAssertEqual(wording.message, "冲突尚未解决，无法保存更改。可以将副本另存到“斟酌笔记”，或取消后解决冲突。")
        XCTAssertEqual(wording.keepCopyButton, "另存副本")
        XCTAssertEqual(wording.leaveButton, "放弃更改")
        XCTAssertTrue(wording.leaveDiscardsChanges)
    }

    /// 有冲突没解决，此设备上没有未保存的更改：没有另存的按钮；离开不丢东西，按钮叫「稍后解决」，不是破坏性的。
    func testAlertForConflictWithoutChanges() {
        let wording = alertIgnoringICloudState(.conflict(hasLocalChanges: false))
        XCTAssertEqual(wording.title, "“年度计划.md”已在别处更改")
        XCTAssertEqual(wording.message, "冲突尚未解决。此设备上没有未保存的更改，各个版本都会保留，可以下次打开时再解决。")
        XCTAssertNil(wording.keepCopyButton)
        XCTAssertEqual(wording.leaveButton, "稍后解决")
        XCTAssertFalse(wording.leaveDiscardsChanges)
    }

    /// 原件被删除、移走或恢复时无法确认。
    func testAlertForDeletedOriginal() {
        let wording = alertIgnoringICloudState(.deletedRemotely)
        XCTAssertEqual(wording.title, "“年度计划.md”的原文件不可用")
        XCTAssertEqual(wording.message, "更改无法写回原文件。可以将副本另存到“斟酌笔记”。")
        XCTAssertEqual(wording.keepCopyButton, "另存副本")
        XCTAssertEqual(wording.leaveButton, "放弃更改")
        XCTAssertTrue(wording.leaveDiscardsChanges)
    }

    /// iCloud 冻结（决定二12）：iCloud 仍不正常（含连接中）带「iCloud不可用，」；已恢复但尚未重新载入不带。
    func testAlertForFrozenICloudDocument() {
        let abnormal = alert(.iCloudFrozen, iCloudIsAbnormal: true)
        XCTAssertEqual(abnormal.title, "iCloud不可用，无法保存“年度计划.md”")
        XCTAssertEqual(abnormal.message, "iCloud当前不可用，无法保存更改。可以将副本另存到“斟酌笔记”。")
        XCTAssertEqual(abnormal.keepCopyButton, "另存副本")
        XCTAssertEqual(abnormal.leaveButton, "放弃更改")
        XCTAssertTrue(abnormal.leaveDiscardsChanges)

        let recovered = alert(.iCloudFrozen, iCloudIsAbnormal: false)
        XCTAssertEqual(recovered.title, "无法保存“年度计划.md”")
        XCTAssertEqual(recovered.message, "文稿尚未重新载入，无法保存更改。可以将副本另存到“斟酌笔记”，或取消后重新载入。")
        XCTAssertEqual(recovered.keepCopyButton, "另存副本")
        XCTAssertEqual(recovered.leaveButton, "放弃更改")
        XCTAssertTrue(recovered.leaveDiscardsChanges)
    }

    // MARK: - 横幅

    /// 原文件不可用时保留另存入口。
    func testBannerForDeletedOriginal() {
        let wording = DocumentBannerWording.detached(.deletedRemotely)
        XCTAssertEqual(wording.title, "原文件不可用")
        XCTAssertEqual(wording.message, "更改不会写回原文件。请另存副本，或关闭标签页放弃更改。")
    }

    /// 外部移走时按是否有可打开的新位置给出文案（R6）。
    func testBannerForMovedOriginal() {
        let withNew = DocumentBannerWording.detached(
            .deletedRemotely, movedToNewLocation: true, canOpenNewLocation: true
        )
        XCTAssertEqual(withNew.title, "原文件已移走")
        XCTAssertEqual(withNew.message, "更改不会写回新位置。可以打开新位置、另存副本，或关闭标签页。")

        let withoutNew = DocumentBannerWording.detached(
            .deletedRemotely, movedToNewLocation: true, canOpenNewLocation: false
        )
        XCTAssertEqual(withoutNew.title, "原文件已移走")
        XCTAssertEqual(withoutNew.message, "更改不会写回原文件。可以另存副本，或关闭标签页。")
    }

    /// iCloud 冻结横幅：不正常（有改动/无改动）、同账号恢复、换号恢复。
    func testBannerForFrozenICloudDocument() {
        let abnormalDirty = DocumentBannerWording.frozen(hasUnsavedChanges: true, isRecovered: false, recoveryKind: nil)
        XCTAssertEqual(abnormalDirty.title, "iCloud不可用，无法保存更改")
        XCTAssertTrue(abnormalDirty.message.contains("另存副本"))

        let abnormalClean = DocumentBannerWording.frozen(hasUnsavedChanges: false, isRecovered: false, recoveryKind: nil)
        XCTAssertEqual(abnormalClean.title, "iCloud不可用")
        XCTAssertTrue(abnormalClean.message.contains("只读"))

        let recoveredSameDirty = DocumentBannerWording.frozen(hasUnsavedChanges: true, isRecovered: true, recoveryKind: .sameAccount)
        XCTAssertEqual(recoveredSameDirty.title, "iCloud已恢复")
        XCTAssertTrue(recoveredSameDirty.message.contains("轻点“重新载入”"))

        let recoveredSwitchDirty = DocumentBannerWording.frozen(hasUnsavedChanges: true, isRecovered: true, recoveryKind: .accountChanged)
        XCTAssertEqual(recoveredSwitchDirty.title, "iCloud已恢复")
        XCTAssertTrue(recoveredSwitchDirty.message.contains("Apple账户已切换"))

        let recoveredSwitchClean = DocumentBannerWording.frozen(hasUnsavedChanges: false, isRecovered: true, recoveryKind: .accountChanged)
        XCTAssertEqual(recoveredSwitchClean.title, "iCloud已恢复")
        XCTAssertTrue(recoveredSwitchClean.message.contains("当前账户"))
    }

    /// 因为编码只读：有损坏的说清是文件坏了，不说成别的编码。
    func testBannerForReadOnlyEncoding() {
        XCTAssertEqual(
            DocumentBannerWording.readOnly(.legacy("GB18030")).message,
            "这篇文稿不是UTF-8编码。文字显示正确时，可以转为UTF-8并编辑。"
        )
        XCTAssertEqual(
            DocumentBannerWording.readOnly(.damaged).message,
            "文件有损坏，无法读出的文字显示为“\u{FFFD}”。为保留原来的内容，无法编辑。"
        )
        XCTAssertEqual(
            DocumentBannerWording.readOnly(.undetermined(guess: "EUC-KR")).message,
            "无法确定文字编码，正在按推测的编码显示。请核对文字，不正确时选择其他编码。"
        )
        XCTAssertEqual(
            DocumentBannerWording.readOnly(.undetermined(guess: nil)).message,
            "无法确定文字编码，文件也可能有损坏。请选择能正常显示文字的编码。"
        )
        for encoding in [DocumentEncoding.legacy("Big5"), .damaged, .undetermined(guess: nil)] {
            XCTAssertEqual(DocumentBannerWording.readOnly(encoding).title, "以只读方式打开")
        }
    }

    /// 有冲突没解决：说明不变。
    func testBannerForConflict() {
        XCTAssertEqual(DocumentBannerWording.externalConflict.title, "这篇文稿已在别处更改")
        XCTAssertEqual(
            DocumentBannerWording.externalConflict.message,
            "解决冲突后可继续编辑。未选中的不同版本会自动另存为“冲突副本”。"
        )
    }
}
