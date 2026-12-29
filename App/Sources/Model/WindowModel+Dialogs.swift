// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 本窗口的弹窗：提示框、文件选择器、快速查看都排在一条队列里，一次只出一个（ADR-007「弹窗和横幅」）。
//   · 先后和「只有一个结果」由 `MarkdownCore.DialogQueue` 管，弹出来在 `UI/DialogPresenter.swift`，写什么在 `UI/WindowDialogs.swift`；
//   · 按钮把当时那一个的编号交回来，`finishDialog` 认了才往下做；做的那一步再核对一次目标还是不是原来那个；
//   · 它问的文稿、文件夹变了就自动撤下，排着还没出来的也一样。哪种问法怎么办，都写在 `WindowDialog` 的几张表里，
//     加一种弹窗就要在每张表里定一次。

import Foundation
import MarkdownCore
import Observation
import UIKit

/// 要用户回答、要用户看，或者盖住整个窗口的东西。
enum WindowDialog: Identifiable {
    /// 离不开这篇文稿：另存、放弃还是取消。
    case unsavedClose(PendingUnsavedClose)
    /// 有冲突的文稿重新载入磁盘版本。
    case conflictReload(PendingDocumentAction)
    /// 非UTF-8的文稿转为UTF-8并编辑。
    case utf8Convert(PendingDocumentAction)
    case create(CreateItemRequest)
    case rename(RenameRequest)
    case delete(PendingDeleteRequest)
    /// 从大纲里删掉一节。
    case deleteSection(PendingSectionDeletion)
    case moveConflict(PendingMoveConflict)
    case removeWorkspace(RemoveWorkspaceRequest)
    case externalURL(URL, id: UUID = UUID())
    case missingLink(PendingMissingLink)
    case error(PendingErrorAlert)
    case turnOffICloudDrive(id: UUID = UUID())
    case unifyFormats(PendingFormatUnification)
    case restoreFormats(id: UUID = UUID())
    case question(SharedQuestion)
    case fileImporter(FileImporterRequest, id: UUID = UUID())
    case quickLook(QuickLookRequest)

    var id: UUID {
        switch self {
        case .unsavedClose(let request): request.id
        case .conflictReload(let request), .utf8Convert(let request): request.id
        case .create(let request): request.id
        case .rename(let request): request.id
        case .delete(let request): request.id
        case .deleteSection(let request): request.id
        case .moveConflict(let request): request.id
        case .removeWorkspace(let request): request.id
        case .missingLink(let request): request.id
        case .error(let alert): alert.id
        case .question(let question): question.id
        case .quickLook(let request): request.id
        case .unifyFormats(let request): request.id
        case .externalURL(_, let id), .turnOffICloudDrive(let id), .restoreFormats(let id), .fileImporter(_, let id): id
        }
    }

    /// 用户亲手发起的，同一种只留一个：连按两次快捷键不弹两遍。出错、同名冲突、离不开文稿这些各是各的，一个都不能少。
    fileprivate enum UserRequest {
        case conflictReload, utf8Convert, create, rename, delete, deleteSection, removeWorkspace, externalURL, missingLink
        case turnOffICloudDrive, unifyFormats, restoreFormats, fileImporter, quickLook
    }

    fileprivate var userRequest: UserRequest? {
        switch self {
        case .conflictReload: .conflictReload
        case .utf8Convert: .utf8Convert
        case .create: .create
        case .rename: .rename
        // 移不进「最近删除」以后接着问的，是上一次操作的结果，不是新发起的
        case .delete(let request): request.isPermanentFallback ? nil : .delete
        case .deleteSection: .deleteSection
        case .removeWorkspace: .removeWorkspace
        case .externalURL: .externalURL
        case .missingLink: .missingLink
        case .turnOffICloudDrive: .turnOffICloudDrive
        case .unifyFormats: .unifyFormats
        case .restoreFormats: .restoreFormats
        case .fileImporter: .fileImporter
        case .quickLook: .quickLook
        case .unsavedClose, .moveConflict, .error, .question: nil
        }
    }

    /// 问的是一个现有的项目，标题或说明里写着它的名字：它被改名、移走、删掉以后，照旧路径做下去要么落空，要么落到后来占了
    /// 这个路径的另一个项目上，所以这次提问作废，用户在文件列表里看到变化以后再发起。
    ///
    /// 不在这里的：
    /// - 重新载入、转UTF-8、从大纲里删掉一节：认会话，标题里不带文稿的名字。外部文件夹换名字时跟着改（`follow`），应用内改名先关稿，会话没了就收起
    ///   （`isStale`），删掉时收起（`concernsDocument`）；
    /// - 新建、导入到某个文件夹，找不到的链接：回答的时候按当时的文件列表去找，文件夹没了就报错，不会动到别的项目；
    /// - 出错的提示：说的是已经发生的事。「打开文稿」认会话，点的时候已经关掉了就说明；
    /// - 移除外部文件夹认ID，不认路径，在`isStale`里看；
    /// - 统一所有文稿的格式：轮到哪一篇再看哪一篇，没了的跳过。
    fileprivate func asksAbout(_ isAffected: (WorkspacePath) -> Bool) -> Bool {
        switch self {
        case .unsavedClose(let request):
            isAffected(request.path) || request.destination.map { isAffected($0.path) } == true
        case .rename(let request): isAffected(request.path)
        case .delete(let request): request.paths.contains(where: isAffected)
        // 来源或目标目录变了就取消。只有同名项消失时不取消，撤销对它的替换许可（`revokeReplacements`），回答时若仍空缺就正常转移。
        case .moveConflict(let request):
            isAffected(request.conflict.sourcePath) || isAffected(request.conflict.destinationFolder)
                || request.remainingPaths.contains(where: isAffected)
        case .conflictReload, .utf8Convert, .deleteSection, .create, .removeWorkspace, .externalURL, .missingLink, .error,
             .turnOffICloudDrive, .unifyFormats, .restoreFormats, .question, .fileImporter, .quickLook: false
        }
    }

    /// 重新载入、转UTF-8、从大纲里删掉一节说的那一篇，删掉以后也没有对象了。
    fileprivate func concernsDocument(_ isGone: (WorkspacePath) -> Bool) -> Bool {
        switch self {
        case .conflictReload(let request), .utf8Convert(let request): isGone(request.path)
        case .deleteSection(let request): isGone(request.document.path)
        default: false
        }
    }

    /// 要往 iCloud 里写的。冻结时撤下；离不开文稿的补救框不撤，字还是提问时的，答了以后按冻结的说法再问一次。
    fileprivate var writesToICloud: Bool {
        switch self {
        case .conflictReload(let request), .utf8Convert(let request): request.path.isInICloud
        case .deleteSection(let request): request.document.path.isInICloud
        case .create(let request): request.targetsICloud
        case .missingLink(let request): request.targetsICloud
        case .fileImporter(let request, _): request.targetsICloud
        case .rename, .delete, .moveConflict: asksAbout(\.isInICloud)
        // 本机和外部文件夹里的照样能改，云端的凭许可一篇篇核对
        case .unifyFormats, .restoreFormats: false
        case .unsavedClose, .removeWorkspace, .externalURL, .error, .turnOffICloudDrive, .question, .quickLook: false
        }
    }

    /// 还问着，名字变了的跟着改。
    fileprivate mutating func follow(_ rewritten: (WorkspacePath) -> WorkspacePath?) {
        switch self {
        case .conflictReload(var request):
            if let next = rewritten(request.path) { request.path = next; self = .conflictReload(request) }
        case .utf8Convert(var request):
            if let next = rewritten(request.path) { request.path = next; self = .utf8Convert(request) }
        case .deleteSection(var request):
            if let next = rewritten(request.document.path) { request.document.path = next; self = .deleteSection(request) }
        case .unsavedClose, .create, .rename, .delete, .moveConflict, .removeWorkspace, .externalURL, .error, .missingLink,
             .turnOffICloudDrive, .unifyFormats, .restoreFormats, .question, .fileImporter, .quickLook: break
        }
    }

    /// 同名冲突里，原来占着位置的那几项没了或者换了：不再许可替换它们。
    fileprivate mutating func revokeReplacements(of isAffected: (WorkspacePath) -> Bool) {
        guard case .moveConflict(var request) = self,
              request.replacementIdentities.keys.contains(where: isAffected) else { return }
        request.replacementIdentities = request.replacementIdentities.filter { !isAffected($0.key) }
        self = .moveConflict(request)
    }
}

extension WindowModel {
    // MARK: 排队

    func ask(_ dialog: WindowDialog) {
        guard !isRetired else {
            // 窗口关了，它发起的操作才出错：别的窗口、下一个窗口看得到横幅。别的提问没有人回答，当作取消。
            if case .error(let alert) = dialog { shared.report(alert) }
            return
        }
        if case .error(let alert) = dialog, dialogs.all.contains(where: { $0.repeats(alert) }) { return }
        if let kind = dialog.userRequest {
            // 已经露出来的留着，里面可能写了一半。快速查看里没有这些，总是换成后来点的那个
            if dialogs.isShowing, dialogs.all.first?.userRequest == kind, kind != .quickLook { return }
            _ = dialogs.withdraw { $0.userRequest == kind }
        }
        dialogs.append(dialog)
    }

    /// 有答复了。已经有过结果的返回 false，什么都不要做：按钮、系统的收起回调、自动撤下，谁先到算谁的。
    func finishDialog(_ id: UUID) -> Bool {
        dialogs.finish(id) != nil
    }

    /// 取消，或者看过了。
    func cancelDialog(_ id: UUID) {
        if let dialog = dialogs.finish(id) { dialogWasDropped(dialog) }
    }

    func dialogWasDropped(_ dialog: WindowDialog) {
        if case .unsavedClose = dialog { finishDiscardedPages() }
    }

    private func withdrawDialogs(where isStale: (WindowDialog) -> Bool) {
        guard dialogs.all.contains(where: isStale) else { return }
        for dialog in dialogs.withdraw(where: isStale) { dialogWasDropped(dialog) }
    }

    /// 窗口关了：没回答的都当作取消，只拿掉，什么都不做。App级的提问还在，别的窗口、下一个窗口接着问；
    /// 没看过的出错提示改进横幅，不跟着窗口丢掉。
    func retire() {
        isRetired = true
        for case .error(let alert) in dialogs.withdraw(where: { _ in true }) { shared.report(alert) }
    }

    // MARK: 答复（没有别的地方可放的那几个；其余在发起它的那段代码旁边）

    /// 重新载入、转UTF-8：弹出以后文稿可能已经换了位置、又改过，或者断开了，按会话和版本再认一次。
    func confirmConflictReload(_ request: PendingDocumentAction) {
        guard finishDialog(request.id), let session = request.target(in: sessions) else { return }
        Task {
            await session.resolveConflictByReloadingDisk()
            store.requestRescan()
        }
    }

    func confirmUTF8Conversion(_ request: PendingDocumentAction) {
        guard finishDialog(request.id), let session = request.target(in: sessions), let encoding = session.encoding.shownAs else { return }
        Task {
            switch await session.convertToUTF8AndEdit(from: encoding, showing: request.shownText) {
            case .converted: break
            // 关了、断开了、进了冲突的，有别的提示
            case .outdated: if session.canChooseEncoding { showToast("文稿刚刚有更改，未转换，请核对文字后重试") }
            case .unreadable: showToast("无法读取原文件，请稍后重试")
            case .copyFailed: showToast("无法另存原文件，未转换，请检查磁盘空间或权限后重试")
            }
        }
    }

    /// 被打开着的文稿挡下了：直接打开那一篇。提示框可能弹在大纲这些表单上，先收起表单。
    func openBlockingDocument(of alert: PendingErrorAlert) {
        guard finishDialog(alert.id), let id = alert.blockingSessionID else { return }
        activeSheet = nil
        openBlockingDocument(id)
    }

    /// 选择器交回了文件。
    func confirmFileImporter(_ request: FileImporterRequest, id: UUID, _ urls: [URL]) {
        if finishDialog(id) { handlePicked(urls, for: request) }
    }

    /// App级的提问，在哪个窗口回答都算，只算一次：别的窗口先答了，或者已经换过账号、容器的，这一次作废。
    func answer(_ question: SharedQuestion, _ act: (SharedAppStore) -> Void) {
        guard finishDialog(question.id), shared.openQuestions.contains(question) else { return }
        act(shared)
    }

    /// 「斟酌笔记」怎么办。没做成的说一声。
    func answerDefaultFolderQuestion(_ question: SharedQuestion, _ choice: SharedAppStore.ICloudDefaultFolderChoice, failing title: String) {
        answer(question) { shared in
            guard let work = shared.answerICloudDefaultFolderQuestion(choice, id: question.id) else { return }
            Task { if let error = await work.value { showFileOperationError(title: title, error) } }
        }
    }

    /// 正在问要不要离开的那一篇。同时只问一篇。
    var pendingUnsavedClose: PendingUnsavedClose? {
        for case .unsavedClose(let request) in dialogs.all { return request }
        return nil
    }

    /// 横幅：这个窗口现在该显示哪一条。
    var notice: WindowNotice.Entry? { shared.notice(on: existingSession(for: currentTab)?.id) }
    func waitingNotice(behind shown: UUID?) -> WindowNotice.Entry? { shared.waitingNotice(on: existingSession(for: currentTab)?.id, behind: shown) }

    /// 横幅上的「重试」。还是存不进时横幅一个字不变，说一声，不然分不清是没点上还是又失败了。
    /// 横幅换成了冲突、原文件不可用的，就不是空间和权限的事，不说。
    func retrySaving(_ id: SessionID, for noticeID: UUID) async {
        guard let session = sessions.session(id: id), await !session.flushSaveIfNeeded(), notice?.id == noticeID else { return }
        showToast("仍然无法保存，请检查磁盘空间或权限后重试")
    }

    /// 弹窗弹在哪个场景。共享表单开着的时候先等着，界面还没搭起来时没有。
    var dialogScene: UIWindowScene? { isShareSheetOnScreen ? nil : windowScene }

    // MARK: 目标变了就撤下

    /// 它问的那件事已经不成立了。只看内存里的状态，读磁盘的在 `isStaleOnDisk`。
    private func isStale(_ dialog: WindowDialog) -> Bool {
        switch dialog {
        case .unsavedClose(let request):
            // 在别的窗口里存进去了、解决了冲突、放弃了，或者那几页已经不在这一篇上
            sessions.session(id: request.sessionID)?.needsAttentionBeforeLeaving != true
                || !tabs.contains { request.tabIDs.contains($0.id) && sessionIDByTab[$0.id] == request.sessionID }
        case .conflictReload(let request): request.target(in: sessions)?.hasExternalConflict != true
        case .utf8Convert(let request): request.target(in: sessions)?.encoding.shownAs == nil
        case .deleteSection(let request): request.target(in: sessions) == nil
        // 标题里写着名字，换了名字也作废
        case .removeWorkspace(let request):
            store.workspace(at: request.path)?.displayName != request.name
        case .question(let question): !shared.openQuestions.contains(question)
        case .turnOffICloudDrive: !isICloudDriveEnabled
        // 在别处又换了写法、已经在改了，或者原件删掉了
        case .unifyFormats(let request): editorPreferences.listFormat != request.style || shared.formats.isWorking
        case .restoreFormats: shared.formats.originalCount == 0 || shared.formats.isWorking
        case .create, .rename, .delete, .moveConflict, .externalURL, .missingLink, .error, .fileImporter, .quickLook: false
        }
    }

    /// 同名替换可能没有任何路径变化，要看磁盘上还是不是那一个。提问时就读不出标识的不在这里收，照常问，确认时再说做不了。
    private func isStaleOnDisk(_ dialog: WindowDialog) -> Bool {
        switch dialog {
        case .delete(let request):
            request.paths.contains { path in request.targets[path].map { store.diskURL(for: path).map($0.matches) != true } == true }
        case .rename(let request): request.target.map { store.diskURL(for: request.path).map($0.isSameItem) != true } == true
        default: false
        }
    }

    func withdrawStaleDialogs(checkingDisk: Bool = false) {
        withdrawDialogs { isStale($0) || (checkingDisk && isStaleOnDisk($0)) }
    }

    /// 会话的状态、App级的提问变了，弹窗跟着撤下、补上，了结了的横幅跟着去掉。什么都没有的时候几乎不花什么。
    func watchDialogs() -> Task<Void, Never> {
        Task { [weak self] in
            for await isOutdated in Observations({ [weak self] in self?.dialogsAreOutdated ?? false }) where isOutdated {
                self?.updateDialogs()
            }
        }
    }

    private var missingQuestions: [SharedQuestion] {
        guard !isRetired else { return [] }
        return shared.openQuestions.filter { question in !dialogs.all.contains { $0.id == question.id } }
    }

    private var dialogsAreOutdated: Bool {
        dialogs.all.contains(where: isStale) || !missingQuestions.isEmpty || shared.hasSettledNotices
    }

    private func updateDialogs() {
        shared.dropSettledNotices()
        withdrawStaleDialogs()
        for question in missingQuestions { dialogs.append(.question(question)) }
    }

    /// 收起问的是这些路径的。`keepsUnsavedClose`：外部删除、移走不关已经打开的页，旧稿的补救框照旧等着。
    func dismissDialogs(about isAffected: (WorkspacePath) -> Bool, keepsUnsavedClose: Bool = false) {
        guard !dialogs.all.isEmpty else { return }
        dialogs.update { $0.revokeReplacements(of: isAffected) }
        let destinationIsGone = pendingUnsavedClose?.destination.map { isAffected($0.path) } == true
        withdrawDialogs { dialog in
            if keepsUnsavedClose, !destinationIsGone, case .unsavedClose = dialog { return false }
            return dialog.asksAbout(isAffected)
        }
        if destinationIsGone { showToast("目标文稿已更改或移动，请重新打开") }
    }

    func rewriteDialogs(_ rewritten: (WorkspacePath) -> WorkspacePath?) {
        guard !dialogs.all.isEmpty else { return }
        dialogs.update { $0.follow(rewritten) }
    }

    func dismissDocumentDialogs(where isGone: (WorkspacePath) -> Bool) {
        withdrawDialogs { $0.concernsDocument(isGone) }
    }

    func dismissICloudDialogs() {
        withdrawDialogs(where: \.writesToICloud)
    }
}

extension WindowDialog {
    fileprivate func repeats(_ alert: PendingErrorAlert) -> Bool {
        if case .error(let shown) = self { shown.repeats(alert) } else { false }
    }
}
