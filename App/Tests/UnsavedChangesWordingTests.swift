// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 更改写不回原文件时的界面文字，逐字钉住（修复重构计划 3E-6，作者 2026-12-17 早上定的用词）：关标签页、切走文稿时的补救框
/// （`UnsavedCloseWording`，四种原因），文稿页上和原件断开、有冲突的横幅（`DocumentBannerWording`），换 Apple 账号时的提示
/// （`SharedAppStore.accountChangeNotice`）。
///
/// iCloud 不可用时锁住的那一种，标题只在 App 此刻的 iCloud 状态是不可用（`.unavailable`）时才带「iCloud不可用，」：
/// App 的 iCloud 状态（`ICloudAvailabilityState`）五种逐一看过。别的文字不随 iCloud 状态变。
/// 横幅开着时 iCloud 恢复、标题跟着变，见 `ICloudUnsavedChangesTests.testLockedDocumentTitlesFollowTheCurrentICloudState`。
@MainActor
final class UnsavedChangesWordingTests: XCTestCase {

    /// 不可用的两种：没登录 Apple 账号或没给斟酌开 iCloud 云盘、容器接不上。
    private let unavailableStates: [ICloudAvailabilityState] = [.unavailable(.notSignedIn), .unavailable(.containerUnavailable)]
    /// 别的三种：连接中、已接好、在斟酌设置里关了 iCloud 云盘。
    private let otherStates: [ICloudAvailabilityState] = [
        .loading,
        .available(documentsURL: URL(filePath: "/容器/Documents", directoryHint: .isDirectory)),
        .disabledByUser,
    ]
    private var allStates: [ICloudAvailabilityState] { unavailableStates + otherStates }

    /// 「笔记/年度计划.md」因为 `reason` 离不开时的补救框，App 此刻的 iCloud 状态是 `state`。
    private func alert(_ reason: PendingUnsavedClose.Reason, _ state: ICloudAvailabilityState) -> UnsavedCloseWording {
        UnsavedCloseWording(
            request: PendingUnsavedClose(path: "笔记/年度计划.md", sessionID: UUID(), mutationRevision: 0, tabIDs: [], reason: reason, retry: {}),
            iCloudState: state, copyLocation: "斟酌笔记"
        )
    }

    /// 这一种补救框的文字不随 iCloud 状态变：五种状态下取出来都一样，返回其中一份。
    private func alertIgnoringICloudState(
        _ reason: PendingUnsavedClose.Reason,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> UnsavedCloseWording {
        let wordings = allStates.map { alert(reason, $0) }
        XCTAssertTrue(wordings.allSatisfy { $0 == wordings[0] }, "不随 iCloud 状态变", file: file, line: line)
        return wordings[0]
    }

    /// 这一种横幅的文字不随 iCloud 状态变：五种状态下取出来都一样，返回其中一份。
    private func bannerIgnoringICloudState(
        _ detachment: DocumentSession.Detachment,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> DocumentBannerWording {
        let wordings = allStates.map { DocumentBannerWording.detached(detachment, iCloudState: $0) }
        XCTAssertTrue(wordings.allSatisfy { $0 == wordings[0] }, "不随 iCloud 状态变", file: file, line: line)
        return wordings[0]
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
        XCTAssertEqual(wording.title, "“年度计划.md”已在别处被修改")
        XCTAssertEqual(wording.message, "冲突尚未解决，无法保存更改。可以将副本另存到“斟酌笔记”，或取消后解决冲突。")
        XCTAssertEqual(wording.keepCopyButton, "另存副本")
        XCTAssertEqual(wording.leaveButton, "放弃更改")
        XCTAssertTrue(wording.leaveDiscardsChanges)
    }

    /// 有冲突没解决，此设备上没有未保存的更改：没有另存的按钮；离开不丢东西，按钮叫「稍后解决」，不是破坏性的。
    func testAlertForConflictWithoutChanges() {
        let wording = alertIgnoringICloudState(.conflict(hasLocalChanges: false))
        XCTAssertEqual(wording.title, "“年度计划.md”已在别处被修改")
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

    /// iCloud 不可用时锁住的：标题只在 App 此刻的 iCloud 状态是不可用时带「iCloud不可用，」；说明和按钮不随状态变。
    func testAlertForDocumentLockedWhileICloudWasUnavailable() {
        for state in unavailableStates {
            XCTAssertEqual(alert(.iCloudUnavailable, state).title, "iCloud不可用，无法保存“年度计划.md”", "\(state)")
        }
        for state in otherStates {
            XCTAssertEqual(alert(.iCloudUnavailable, state).title, "无法保存“年度计划.md”", "\(state)")
        }
        let messages = Set(allStates.map { alert(.iCloudUnavailable, $0).message })
        XCTAssertEqual(messages, ["即使iCloud恢复，更改也不会写回原文件。可以将副本另存到“斟酌笔记”。"])
        let wordings = allStates.map { alert(.iCloudUnavailable, $0) }
        XCTAssertTrue(wordings.allSatisfy { $0.keepCopyButton == "另存副本" })
        XCTAssertTrue(wordings.allSatisfy { $0.leaveButton == "放弃更改" && $0.leaveDiscardsChanges })
    }

    /// 补救框收起的那一下，请求已经清掉：标题空着，说明和按钮照存不进的那一种。
    func testAlertWhileClosing() {
        for state in [ICloudAvailabilityState.unavailable(.containerUnavailable), .loading] {
            let wording = UnsavedCloseWording(request: nil, iCloudState: state, copyLocation: "斟酌笔记")
            XCTAssertEqual(wording.title, "", "\(state)")
            XCTAssertEqual(wording.message, "原文件可能暂时不可用，或没有写入权限。可以将副本另存到“斟酌笔记”。", "\(state)")
            XCTAssertEqual(wording.keepCopyButton, "另存副本", "\(state)")
            XCTAssertEqual(wording.leaveButton, "放弃更改", "\(state)")
        }
    }

    // MARK: - 横幅

    /// 原文件不可用时保留另存入口。
    func testBannerForDeletedOriginal() {
        let wording = bannerIgnoringICloudState(.deletedRemotely)
        XCTAssertEqual(wording.title, "原文件不可用")
        XCTAssertEqual(wording.message, "更改不会写回原文件。请另存副本，或关闭标签页放弃更改。")
    }

    /// 外部移走时按是否有可打开的新位置给出文案（R6，待作者审截图定最终用词）。
    func testBannerForMovedOriginal() {
        let withNew = DocumentBannerWording.detached(
            .deletedRemotely, iCloudState: .disabledByUser, movedToNewLocation: true, canOpenNewLocation: true
        )
        XCTAssertEqual(withNew.title, "原文件已移走")
        XCTAssertEqual(withNew.message, "更改不会写回新位置。可以打开新位置、另存副本，或关闭标签页。")

        let withoutNew = DocumentBannerWording.detached(
            .deletedRemotely, iCloudState: .disabledByUser, movedToNewLocation: true, canOpenNewLocation: false
        )
        XCTAssertEqual(withoutNew.title, "原文件已移走")
        XCTAssertEqual(withoutNew.message, "更改不会写回原文件。可以另存副本，或关闭标签页。")
    }

    /// iCloud 不可用时锁住的：标题和补救框同一条规则，说明不变。
    func testBannerForDocumentLockedWhileICloudWasUnavailable() {
        for state in unavailableStates {
            XCTAssertEqual(
                DocumentBannerWording.detached(.iCloudUnavailable, iCloudState: state).title,
                "iCloud不可用，无法保存更改",
                "\(state)"
            )
        }
        for state in otherStates {
            XCTAssertEqual(DocumentBannerWording.detached(.iCloudUnavailable, iCloudState: state).title, "无法保存更改", "\(state)")
        }
        let messages = Set(allStates.map { DocumentBannerWording.detached(.iCloudUnavailable, iCloudState: $0).message })
        XCTAssertEqual(messages, ["自动保存已暂停。即使iCloud恢复，更改也不会写回原文件。可以另存副本，或关闭标签页。"])
    }

    /// 有冲突没解决：说明不变。
    func testBannerForConflict() {
        XCTAssertEqual(DocumentBannerWording.externalConflict.title, "这篇文稿已在别处被修改")
        XCTAssertEqual(
            DocumentBannerWording.externalConflict.message,
            "解决冲突后可继续编辑。未选中的不同版本会自动另存为“冲突副本”。"
        )
    }

    // MARK: - 换 Apple 账号

    func testAccountChangeNotice() {
        let first = DocumentSessionPool.AccountBackup(id: UUID(), path: "iCloud:笔记/甲.md", saved: true)
        let second = DocumentSessionPool.AccountBackup(id: UUID(), path: "iCloud:笔记/乙.md", saved: true)
        let failed = DocumentSessionPool.AccountBackup(id: UUID(), path: "iCloud:丙.md", saved: false)
        let saved = SharedAppStore.accountChangeNotice([first, second])
        XCTAssertEqual(saved.title, "Apple账号已切换")
        XCTAssertEqual(saved.message, "“甲.md”“乙.md”的更改已备份到本机，标签页仍然打开，可以另存副本。")
        let partial = SharedAppStore.accountChangeNotice([first, second, failed])
        XCTAssertEqual(partial.title, "部分更改无法备份")
        XCTAssertEqual(partial.message, saved.message + "“丙.md”仍然打开，请在退出前另存副本。")
        let failure = SharedAppStore.accountChangeNotice([failed])
        XCTAssertEqual(failure.title, "部分更改无法备份")
        XCTAssertEqual(failure.message, "Apple账号已切换。“丙.md”仍然打开，请在退出前另存副本。")
    }
}
