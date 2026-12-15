// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话的冲突处理（ADR-007）：
//   · 三个入口：重新载入磁盘版本、保留本机版本、选用某个冲突版本；
//   · 动任何一版之前，先把会被盖掉的版本（磁盘正本、本机没保存的改动、其他冲突版本）另存成冲突副本；
//   · 这里只有流程和读写文件。会话的状态都存在 DocumentSession.swift 里，由那边「冲突处理用到的会话状态」一节的方法改；
//     这个文件直接写的存储属性只有冲突标记 `hasExternalConflict`（保留本机版本时先放开写盘，存不进去再锁回去）。

import Foundation
import MarkdownCore

extension DocumentSession {
    /// 冲突处理：放弃当前未保存改动，先将内容不同的全部冲突版本另存为冲突副本，再重新载入磁盘版本并清理本次已备份的旧版本。
    func resolveConflictByReloadingDisk() async {
        guard beginConflictResolution() else { return }
        defer { endConflictResolution() }

        guard let diskResult = await coordinatedReadDataWithModDate() else {
            notifyShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        }
        let decoded = MarkdownDocument.decodeText(from: diskResult.data)
        let snapshotVersions = document.unresolvedConflictVersions()
        let localUnsavedData: Data? = hasPendingChanges
            ? Data(DocumentSaveSnapshot(editorText: latestTextSnapshot(), isMarkdown: isMarkdown).diskText.utf8)
            : nil
        guard await saveConflictBackups(
            for: snapshotVersions,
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
        // 备份之后磁盘又变了的话就是更新的那一版；没读成才用备份前读到的
        let reread = await revertCapturingContents()
        guard !isClosed, !wasDeletedRemotely else { return }
        applyReloadedContents(reread ?? decoded)
        // 修改时间仍记备份前读到的那次：revert 读到更新的版本时，下次比对会再读一次内容，按内容判定为没变
        noteKnownDiskModificationDate(diskResult.modDate)
        refreshRemainingConflictStateAfterResolution()
        onFilesChanged()
    }

    /// 冲突处理：先将磁盘正本（若与本地不同）以及所有内容不同的 `NSFileVersion` 冲突版本逐一另存为冲突副本，
    /// 再保留本地编辑并落盘、清理本次已备份的旧冲突版本（作者定，2026-12-14）。
    ///
    /// 备份之后、落盘之前磁盘又变了的窗口（修复重构计划 2B 核查）：落盘走 `flushSaveIfNeeded` → `performSave`，保存前的
    /// `checkDiskForChanges()` 拿这里记下的修改时间比，变了就读内容判定，判成冲突就不写、回到冲突里。
    /// 只按修改时间发现变化，同一个时间戳里的两次保存分不出来（APFS 精确到纳秒，FAT 一类的外接盘只到秒）。
    func resolveConflictByKeepingLocal() async {
        guard canStartConflictResolution else { return }
        if requiresUTF8Conversion {
            notifyShowToast("非UTF-8文稿在冲突期间不能直接覆盖，请先“重新载入”或选择其他版本。")
            return
        }
        guard beginConflictResolution() else { return }
        defer { endConflictResolution() }

        let localText = latestTextSnapshot()
        let diskResult = await coordinatedReadDataWithModDate()
        // 若磁盘正本仍在但读取失败，绝不跳过备份直接覆盖
        if diskResult == nil, FileManager.default.fileExists(atPath: document.fileURL.path) {
            notifyShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        }
        let snapshotVersions = document.unresolvedConflictVersions()
        guard await saveConflictBackups(
            for: snapshotVersions,
            excludingContents: [localText],
            extraDiskData: diskResult?.data
        ) else {
            notifyShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }
        guard isStillResolvable else { return }
        noteKnownDiskModificationDate(diskResult?.modDate)
        hasExternalConflict = false
        document.noteUserEdit()
        if await flushSaveIfNeeded() {
            await removeConflictVersionsOnBackground(snapshotVersions)
            refreshRemainingConflictStateAfterResolution()
            onFilesChanged()
        } else {
            hasExternalConflict = true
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
        guard beginConflictResolution() else { return }
        defer { endConflictResolution() }

        guard let data = await coordinatedReadData(at: versionURL) else {
            notifyShowToast("无法读取所选冲突版本，请稍后重试。")
            return
        }
        let chosenDecoded = MarkdownDocument.decodeText(from: data)
        let snapshotVersions = document.unresolvedConflictVersions()
        let otherVersions = snapshotVersions.filter { $0.url.standardizedFileURL != versionURL.standardizedFileURL }
        let diskResult = await coordinatedReadDataWithModDate()
        if diskResult == nil, FileManager.default.fileExists(atPath: document.fileURL.path) {
            notifyShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        }
        let localUnsavedData: Data? = hasPendingChanges
            ? Data(DocumentSaveSnapshot(editorText: latestTextSnapshot(), isMarkdown: isMarkdown).diskText.utf8)
            : nil

        guard await saveConflictBackups(
            for: otherVersions,
            excludingContents: [chosenDecoded.text],
            extraDiskData: diskResult?.data,
            extraLocalData: localUnsavedData
        ) else {
            notifyShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }

        guard isStillResolvable else { return }
        let targetURL = document.fileURL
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
                if (try? replaceItem(coordinated)) != nil || (try? data.write(to: coordinated, options: .atomic)) != nil {
                    MarkdownDocument.markAndRemoveVersions(versionsBox.value, at: coordinated)
                    outcome = .written(modDate: MarkdownDocument.contentModificationDate(of: coordinated))
                }
            }
            return coordError == nil ? outcome : .failed
        }.value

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
        let reread = await revertCapturingContents()
        guard !isClosed, !wasDeletedRemotely else { return }
        applyReloadedContents(reread ?? chosenDecoded)
        noteKnownDiskModificationDate(writtenModDate)
        refreshRemainingConflictStateAfterResolution()
        onFilesChanged()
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
        let targetURL = document.fileURL
        let presenterBox = SendableBox(document)
        let versionsBox = SendableBox(versions)
        await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(
                writingItemAt: targetURL,
                options: .forReplacing,
                error: &coordError
            ) { coordinated in
                MarkdownDocument.markAndRemoveVersions(versionsBox.value, at: coordinated)
            }
        }.value
    }

    /// 删除任何冲突版本前，将与最终内容不同的磁盘正本、本地未保存版本及全部 `NSFileVersion` 逐个另存为冲突副本（同内容自动去重）。
    private func saveConflictBackups(
        for versions: [NSFileVersion],
        excludingContents winningTexts: Set<String>,
        extraDiskData: Data?,
        extraLocalData: Data? = nil
    ) async -> Bool {
        struct BackupPayload: Sendable {
            let label: String
            let data: Data
        }
        var seenTexts = winningTexts
        var payloads: [BackupPayload] = []

        func appendIfDistinct(data: Data, label: String) {
            let decodedText = MarkdownDocument.decodeText(from: data).text
            guard seenTexts.insert(decodedText).inserted else { return }
            payloads.append(BackupPayload(label: label, data: data))
        }

        if let extraDiskData {
            appendIfDistinct(data: extraDiskData, label: "磁盘版本")
        }
        if let extraLocalData {
            appendIfDistinct(data: extraLocalData, label: "本机未保存")
        }
        for version in versions {
            guard let data = await coordinatedReadData(at: version.url) else {
                return false
            }
            let device = version.localizedNameOfSavingComputer?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (device?.isEmpty == false) ? device! : "冲突版本"
            appendIfDistinct(data: data, label: label)
        }

        guard !payloads.isEmpty else { return true }

        let items = payloads.map { (label: $0.label, data: $0.data) }
        let url = document.fileURL
        let isStandalone = isStandaloneFile
        return await Task.detached(priority: .userInitiated) { [items, url, isStandalone] in
            let dir: URL
            if isStandalone {
                // 原地打开的原件没有所在文件夹的权限：副本放进「外部文稿」的真文件夹，和原件的引用列在一起（作者定，2026-12-12）
                dir = URL.documentsDirectory.appending(path: WorkspaceStore.standaloneFolderName, directoryHint: .isDirectory)
                guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return false }
            } else {
                dir = url.deletingLastPathComponent()
            }
            let rawStem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
            let stamp = FileNameTimestamp.compact(Date())
            for item in items {
                let baseName = BackupFileName.conflictCopy(stem: rawStem, label: item.label, stamp: stamp, ext: ext)
                let backupURL = dir.appending(path: WorkspaceStore.uniqueFileName(in: dir, base: baseName, ext: ext))
                var coordError: NSError?
                var saved = false
                NSFileCoordinator().coordinate(writingItemAt: backupURL, options: .forReplacing, error: &coordError) { coordinated in
                    saved = (try? item.data.write(to: coordinated, options: .withoutOverwriting)) != nil
                }
                guard saved && coordError == nil else { return false }
            }
            return true
        }.value
    }
}
