// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话的冲突处理（ADR-007）：
//   · 三个入口：重新载入磁盘版本、保留本机版本、选用某个冲突版本；
//   · 动任何一版之前，先把会被盖掉的版本（磁盘正本、本机没保存的改动、其他冲突版本）另存成冲突副本；
//   · 会话状态和冲突副本的选择、去重、保存由MarkdownCore.DocumentSessionCore负责。这里接入系统版本和协调替换。

import Foundation
import MarkdownCore

extension DocumentSession {
    /// 冲突处理：放弃当前未保存改动，先将内容不同的全部冲突版本另存为冲突副本，再重新载入磁盘版本并清理本次已备份的旧版本。
    func resolveConflictByReloadingDisk() async {
        await resolveConflictInQueue { await reloadDisk() }
    }

    private func reloadDisk() async {
        guard let diskResult = await coordinatedReadDataWithModDate() else {
            notifyShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        }
        let decoded = MarkdownDocument.decodeText(from: diskResult.data)
        guard isStillResolvable else { return }
        let snapshotVersions = document.unresolvedConflictVersions()
        let localUnsavedData = unsavedLocalDataForBackup
        guard await saveConflictBackups(
            for: copySources(snapshotVersions),
            excludingContents: [decoded.text],
            extraDiskData: nil,
            extraLocalData: localUnsavedData
        ) else {
            notifyShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }
        guard isStillResolvable else { return }
        await removeConflictVersionsOnBackground(snapshotVersions)
        // 通过 UIDocument.revert 同步刷新内部 fileModificationDate 与 .inConflict 状态。编辑器换成 revert 读到的那一版：
        // 备份之后磁盘又变了的话就是更新的那一版；没读成才用备份前读到的。
        // 修改时间仍记备份前读到的那次：revert 读到更新的版本时，下次比对会再读一次内容，按内容判定为没变
        await finishConflictResolutionAdoptingDisk(fallback: decoded, modDate: diskResult.modDate)
    }

    /// 冲突处理：先将磁盘正本（若与本地不同）以及所有内容不同的 `NSFileVersion` 冲突版本逐一另存为冲突副本，
    /// 再保留本地编辑并落盘、清理本次已备份的旧冲突版本（作者定，2026-12-14）。
    ///
    /// 只允许覆盖留过冲突副本的那一版。写入时还要在协调区内按原始字节指纹比一次。
    func resolveConflictByKeepingLocal() async {
        guard canStartConflictResolution else { return }
        if requiresUTF8Conversion {
            notifyShowToast("非UTF-8文稿在冲突期间不能直接覆盖，请先“重新载入”或选择其他版本。")
            return
        }
        await resolveConflictInQueue { await keepLocal() }
    }

    private func keepLocal() async {
        let localText = latestTextSnapshot()
        guard let diskResult = await coordinatedReadDataWithModDate() else {
            notifyShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        }
        guard isStillResolvable else { return }
        let snapshotVersions = document.unresolvedConflictVersions()
        guard await saveConflictBackups(
            for: copySources(snapshotVersions),
            excludingContents: [localText],
            extraDiskData: diskResult.data
        ) else {
            notifyShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }
        guard isStillResolvable else { return }
        noteKnownDiskModificationDate(diskResult.modDate)
        switch await saveLocalConflictVersion(overwriting: SessionBackup.digest(diskResult.data)) {
        case .saved:
            await removeConflictVersionsOnBackground(snapshotVersions)
            guard isStillResolvable else { return }
            refreshRemainingConflictStateAfterResolution()
            onFilesChanged()
        case .diskChanged:
            refreshConflictState()
            notifyShowToast("磁盘上的文稿刚刚又被改过，没有覆盖，请重新选择要保留的版本。")
        case .failed:
            refreshConflictState()
        }
    }

    /// 冲突处理：选用某个 `NSFileVersion` 冲突版本前，先把与所选版本不同的磁盘正本、本地未保存编辑及其他冲突版本另存为冲突副本，
    /// 写回磁盘原件后同步刷新 `UIDocument` 状态并清理本次已处理的冲突版本。
    func resolveConflict(using version: NSFileVersion) async {
        let versionBox = SendableBox(version)
        await resolveConflict(choosingVersionAt: version.url) { coordinated in
            try versionBox.value.replaceItem(at: coordinated, options: [])
        }
    }

    /// 选用冲突版本的实际流程。`replaceItem` 在协调写块里把所选版本换进原件（`NSFileVersion.replaceItem(at:options:)`），
    /// 换不成就直接写所选版本的内容。单元测试里本地文件没有真的冲突版本，传一个直接写文件的闭包。
    func resolveConflict(
        choosingVersionAt versionURL: URL,
        replaceItem: @escaping @Sendable (URL) throws -> Void
    ) async {
        await resolveConflictInQueue { await chooseVersion(at: versionURL, replaceItem: replaceItem) }
    }

    private func chooseVersion(at versionURL: URL, replaceItem: @escaping @Sendable (URL) throws -> Void) async {
        guard let data = await coordinatedReadData(at: versionURL) else {
            notifyShowToast("无法读取所选冲突版本，请稍后重试。")
            return
        }
        let chosenDecoded = MarkdownDocument.decodeText(from: data)
        guard isStillResolvable else { return }
        let snapshotVersions = document.unresolvedConflictVersions()
        let otherVersions = snapshotVersions.filter { $0.url.standardizedFileURL != versionURL.standardizedFileURL }
        let diskResult = await coordinatedReadDataWithModDate()
        guard isStillResolvable else { return }
        if diskResult == nil, files.fileExists(at: document.fileURL) {
            notifyShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        }
        let localUnsavedData = unsavedLocalDataForBackup

        guard await saveConflictBackups(
            for: copySources(otherVersions),
            excludingContents: [chosenDecoded.text],
            extraDiskData: diskResult?.data,
            extraLocalData: localUnsavedData
        ) else {
            notifyShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }

        guard isStillResolvable else { return }
        guard let target = conflictTarget, target.isCurrent else { return }
        let targetURL = target.url
        let allowed = document.conflictWriteCheck(target)
        let presenterBox = SendableBox(document)
        let versionsBox = SendableBox(snapshotVersions)
        let backedUpDisk = diskResult?.data
        let outcome: ConflictWriteOutcome = await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            var outcome = ConflictWriteOutcome.failed
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(
                writingItemAt: targetURL,
                options: .forReplacing,
                error: &coordError
            ) { coordinated in
                guard allowed(coordinated) else { return }
                // 备份到这里隔着好几次等待，另一台设备可能又存了一版，没备份过，覆盖就丢了（修复重构计划 2B）。
                // 写块里别的写入者进不来，在这里按字节复核（规则与单元测试在 `ConflictOverwriteCheck`）
                let exists = FileManager.default.fileExists(atPath: coordinated.path)
                let current = exists ? try? Data(contentsOf: coordinated) : nil
                switch ConflictOverwriteCheck.evaluate(backedUp: backedUpDisk, fileExists: exists, current: current) {
                case .diskChanged:
                    outcome = .diskChanged
                    return
                case .unreadable:
                    outcome = .unreadable
                    return
                case .proceed:
                    break
                }
                guard allowed(coordinated) else { return }
                do {
                    try replaceItem(coordinated)
                } catch {
                    guard allowed(coordinated), (try? data.write(to: coordinated, options: .atomic)) != nil else { return }
                }
                MarkdownDocument.markAndRemoveVersions(versionsBox.value, at: coordinated, whileAllowed: allowed)
                outcome = .written(modDate: MarkdownDocument.contentModificationDate(of: coordinated))
            }
            return coordError == nil ? outcome : .failed
        }.value

        guard isStillResolvable else { return }
        let writtenModDate: Date?
        switch outcome {
        case .written(let modDate):
            writtenModDate = modDate
        case .diskChanged:
            // 不是权限问题，不复用写入失败的提示。冲突副本已经留了，磁盘上的新版本没动，留在冲突里让用户重新选
            notifyShowToast("磁盘上的文稿刚刚又被改过，没有覆盖，请重新选择要保留的版本。")
            return
        case .unreadable:
            notifyShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        case .failed:
            notifyShowToast("无法写入所选版本，请检查文件权限后重试。")
            return
        }

        // 通过 UIDocument.revert 同步刷新内部 fileModificationDate，避免下次编辑触发陈旧时间戳冲突。
        // 编辑器换成 revert 读到的那一版（这期间磁盘又变了就是更新的那一版），没读成才用写进去的所选版本
        await finishConflictResolutionAdoptingDisk(fallback: chosenDecoded, modDate: writtenModDate)
    }

    /// 选用冲突版本时协调写块的结果。
    private nonisolated enum ConflictWriteOutcome: Sendable {
        case written(modDate: Date?)
        /// 备份之后磁盘正本又变了，没写。
        case diskChanged
        /// 磁盘正本在但读不出来，没写。
        case unreadable
        /// 协调失败或写不进去。
        case failed
    }

    private func removeConflictVersionsOnBackground(_ versions: [NSFileVersion]) async {
        guard !versions.isEmpty else { return }
        guard let target = conflictTarget, target.isCurrent else { return }
        let targetURL = target.url
        let allowed = document.conflictWriteCheck(target)
        let presenterBox = SendableBox(document)
        let versionsBox = SendableBox(versions)
        await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(
                writingItemAt: targetURL,
                options: .forReplacing,
                error: &coordError
            ) { coordinated in
                guard allowed(coordinated) else { return }
                MarkdownDocument.markAndRemoveVersions(versionsBox.value, at: coordinated, whileAllowed: allowed)
            }
        }.value
    }

    private func copySources(_ versions: [NSFileVersion]) -> [ConflictCopySource] {
        versions.map { ConflictCopySource(url: $0.url, device: $0.localizedNameOfSavingComputer) }
    }
}
