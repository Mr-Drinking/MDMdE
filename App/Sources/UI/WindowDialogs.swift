// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 提示框上写什么、有哪些按钮、按了做什么。什么时候弹、怎么弹在 DialogPresenter.swift。
// 按钮把画的时候那一个交回去，由 `WindowModel` 按编号认，不读队列里现在是谁。

import MarkdownCore
import UIKit

struct DialogButton {
    let title: String
    let style: UIAlertAction.Style
    /// 第二个参数是输入框里此刻的字，没有输入框的为空。
    let action: (WindowModel, String) -> Void

    init(_ title: String, _ style: UIAlertAction.Style = .default, action: @escaping (WindowModel, String) -> Void) {
        self.title = title
        self.style = style
        self.action = action
    }
}

extension WindowDialog {
    /// 新建和改名有一个输入框。
    var inputPlaceholder: String? {
        switch self {
        case .create(let request): request.defaultName
        case .rename: "名称"
        default: nil
        }
    }

    func initialInput(in model: WindowModel) -> String {
        if case .rename(let request) = self { model.store.shown(request.path).name } else { "" }
    }

    func title(in model: WindowModel) -> String {
        switch self {
        case .unsavedClose(let request): return request.wording(in: model).title
        case .conflictReload: return "重新载入磁盘版本？"
        case .create(let request): return request.kind == .folder ? "新建文件夹" : "新建文稿"
        case .rename: return "重新命名"
        case .delete(let request):
            if request.isRootFolder { return "删除文件夹“\(request.paths[0].name)”？" }
            let subject = request.paths.count == 1 ? "“\(request.paths[0].name)”" : "\(request.paths.count)个项目"
            return request.isPermanentFallback ? "永久删除\(subject)？" : "删除\(subject)？"
        case .deleteSection(let request):
            let subject = request.heading.isEmpty ? "此章节" : "“\(request.heading)”"
            return request.includesSubsections ? "删除\(subject)及其子章节？" : "删除\(subject)？"
        case .moveConflict(let request): return "“\(request.conflict.existingPath.name)”已存在"
        case .removeWorkspace(let request): return "从列表中移除“\(request.name)”？"
        case .externalURL: return "打开外部链接？"
        case .missingLink(let request):
            if request.correction != nil { return "链接写法有误" }
            return request.caseMismatchPath != nil ? "链接大小写不一致" : WorkspacePath.isFolderLink(request.rawLink) ? "找不到文件夹" : "找不到文稿"
        case .error(let alert): return alert.title
        case .turnOffICloudDrive: return "关闭iCloud云盘？"
        case .unifyFormats: return "统一所有文稿的格式？"
        case .restoreFormats: return "恢复统一格式前的文稿？"
        case .question(let question):
            return switch question.subject {
            case .preferencesSync(.chooseSide): "以哪一边的设置与个人收藏为准？"
            case .preferencesSync(.largeDifference): "iCloud上的个人收藏与此设备差别很大"
            case .preferencesSync(.timedOut): "无法确认iCloud中的设置与个人收藏"
            case .preferencesSync(.accountChanged): "已关闭设置与个人收藏同步"
            case .iCloudDefaultFolder: "iCloud云盘中尚无“斟酌笔记”"
            }
        case .utf8Convert: return "转为UTF-8并编辑？"
        case .fileImporter, .quickLook: return ""
        }
    }

    func message(in model: WindowModel) -> String? {
        switch self {
        case .unsavedClose(let request): return request.wording(in: model).message
        case .conflictReload: return "这会切换为磁盘上的版本，当前未保存的更改会自动另存为“冲突副本”。"
        case .create(let request):
            return FileTreeCreateRules.promptMessage(
                destination: request.destination, names: model.store.externalNames, defaultName: request.defaultName,
                showsLongPressHint: request.showsLongPressHint
            )
        case .rename(let request): return "为“\(request.path.name)”输入新名称。"
        case .delete(let request):
            let isInICloud = request.paths.contains(where: \.isInICloud)
            if request.isRootFolder {
                return isInICloud
                    ? "文件夹及其中的项目会移到“最近删除”，并从iCloud云盘及所有设备移除。"
                    : "文件夹及其中的项目会移到“最近删除”。"
            }
            if request.isPermanentFallback {
                return isInICloud
                    ? "无法移到“最近删除”。永久删除后会同时从iCloud云盘及所有设备移除，无法恢复。"
                    : "无法移到“最近删除”。永久删除后无法恢复。"
            }
            return isInICloud
                ? "项目会移到“最近删除”，并从iCloud云盘及所有设备移除，可以在“文件”App中恢复。"
                : "项目会移到“最近删除”，可以在“文件”App中恢复。"
        case .deleteSection(let request): return "共\(request.lineCount)行。删除后可以在编辑区撤销。"
        case .moveConflict: return "目标文件夹里已有同名项目。替换会把原有项目移到“最近删除”。"
        case .removeWorkspace: return "只从斟酌的列表中移除，不会删除这个文件夹里的文件。"
        case .externalURL(let url, _): return url.absoluteString
        case .missingLink(let request):
            if let correction = request.correction { return "链接“\(LinkAddress.readable(request.rawLink))”应为“\(LinkAddress.readable(correction))”。" }
            guard let existing = request.caseMismatchPath else {
                let kind = WorkspacePath.isFolderLink(request.rawLink) ? "文件夹" : "文稿"
                // 云端来齐没有，App 无从知道，口径同 `WindowModel.missingMessage(for:)`。写着本地、外部文件夹的，也许是在别的设备上写的
                let reason = request.target.scope == .iCloud ? "可能尚未从iCloud同步，或已被删除"
                    : AddressInput(link: request.rawLink) != nil ? "不在此设备上，或已被移动" : "不存在或已被移动"
                return "链接“\(request.shownLink)”指向的\(kind)\(reason)。"
            }
            let kind = model.store.isFolder(existing) ? "文件夹" : "文稿", shown = ShownPath.correctedPart(of: request.target, as: model.store.shown(existing))
            // 写全的、出了根文件夹的，在 GitHub 上本来就打不开
            let isPortable = AddressInput(link: request.rawLink) == nil && request.source.root == existing.root
            return "链接“\(request.shownLink)”的大小写与\(kind)“\(shown)”不一致" + (isPortable ? "，在GitHub等区分大小写的环境中会失效。" : "。")
        case .error(let alert): return alert.message
        case .turnOffICloudDrive:
            return "关闭后，已下载到此设备上的iCloud文稿将被移除。云端和其他设备上的文件不会受到影响，你仍可在“文件”App中查看，随时可以重新打开。"
        case .unifyFormats(let request):
            let outside = request.paths.count { $0.scope == .external }
            return [
                request.paths.isEmpty ? "" : "\(request.paths.count)篇文稿里的列表会改成现在的写法，显示效果不变。",
                outside == 0 ? "" : "其中\(outside)篇在外部文件夹中。",
                request.unchecked.isEmpty ? "" : "\(request.unchecked.count)篇尚未下载或无法读取，轮到时再检查。",
                "每篇更改前会留下原件，可以在设置中恢复。",
            ].joined()
        case .restoreFormats:
            return "留有\(model.shared.formats.originalCount)篇文稿的原件。恢复后，文稿会换回统一格式前的内容，之后又更改过的保持不变。删除原件不影响现在的文稿。"
        case .question(let question):
            return switch question.subject {
            case .preferencesSync(.chooseSide):
                "iCloud中已有的设置或个人收藏与此设备上的不一致。选择“以云端为准”，此设备改用云端的；选择“以本机为准”，云端改用此设备的，其他设备也会跟着更新。"
            case .preferencesSync(.largeDifference):
                "这次同步会删除较多的个人收藏，已暂停同步。选择“以云端为准”，此设备改用云端的；选择“以本机为准”，云端改用此设备的，其他设备也会跟着更新。"
            case .preferencesSync(.timedOut):
                "无法确认云端已有的内容，同步尚未打开。可能是网络不通，也可能云端还没有数据。可以检查网络后重试；确定云端没有要保留的设置与个人收藏时，也可以直接以本机开始同步。"
            case .preferencesSync(.accountChanged):
                "检测到Apple账户已切换，已自动关闭设置与个人收藏同步。"
            case .iCloudDefaultFolder:
                "如果在其他设备上使用过斟酌，可等待文稿同步；首次使用可新建此文件夹。"
            }
        case .utf8Convert(let request):
            let name = request.target(in: model.sessions)?.encoding.shownAs.flatMap { LegacyEncoding.named($0)?.name } ?? "当前编码"
            return "请先确认文字按“\(name)”显示正确。转换前的原文件会另存在同一文件夹。只用旧编码打开此文件的其他App可能显示乱码。"
        case .fileImporter, .quickLook: return nil
        }
    }

    func buttons(in model: WindowModel) -> [DialogButton] {
        let cancel = DialogButton("取消", .cancel) { [id] model, _ in model.cancelDialog(id) }
        let done = DialogButton("好", .cancel) { [id] model, _ in model.cancelDialog(id) }
        switch self {
        case .unsavedClose(let request):
            // 按钮的字只看原因，和 iCloud 此刻正不正常、存到哪里无关
            let wording = UnsavedCloseWording(request: request, iCloudIsAbnormal: false, copyLocation: "")
            // 此设备上没有要保住的更改（没有更改的冲突）时没有另存的按钮
            let keep = wording.keepCopyButton.map { DialogButton($0) { model, _ in model.resolveUnsavedClose(request, keepCopy: true) } }
            // 不另存、直接离开：放弃更改；没有更改的冲突离开不丢东西，留到下次打开再解决
            let leave = DialogButton(wording.leaveButton, wording.leaveDiscardsChanges ? .destructive : .default) { model, _ in
                model.resolveUnsavedClose(request, keepCopy: false)
            }
            return [keep, leave, cancel].compactMap(\.self)
        case .conflictReload(let request):
            return [cancel, DialogButton("重新载入", .destructive) { model, _ in model.confirmConflictReload(request) }]
        case .utf8Convert(let request):
            return [cancel, DialogButton("转为UTF-8并编辑") { model, _ in model.confirmUTF8Conversion(request) }]
        case .create(let request):
            return [cancel, DialogButton("创建") { model, name in model.confirmCreateItem(request, inputName: name) }]
        case .rename(let request):
            return [cancel, DialogButton("重新命名") { model, name in model.confirmRename(request, to: name) }]
        case .delete(let request):
            return [cancel, DialogButton(request.isPermanentFallback ? "永久删除" : "删除", .destructive) { model, _ in model.confirmDelete(request) }]
        case .deleteSection(let request):
            return [cancel, DialogButton("删除", .destructive) { model, _ in model.confirmDeleteFromOutline(request) }]
        case .moveConflict(let request):
            return [
                DialogButton("替换", .destructive) { model, _ in model.resolveMoveConflict(request, policy: .replace) },
                DialogButton("保留两者") { model, _ in model.resolveMoveConflict(request, policy: .keepBoth) },
                DialogButton("跳过", .cancel) { model, _ in model.resolveMoveConflict(request, policy: .skip) },
            ]
        case .removeWorkspace(let request):
            return [cancel, DialogButton("移除", .destructive) { model, _ in model.confirmRemoveWorkspace(request) }]
        case .externalURL(let url, let id):
            return [cancel, DialogButton("打开") { model, _ in model.confirmOpenExternalURL(url, id: id) }]
        case .missingLink(let request):
            if request.correction != nil { return [DialogButton("打开") { model, _ in model.confirmMissingLink(request) }, cancel] }
            if let existing = request.caseMismatchPath {
                return [DialogButton("打开“\(model.store.shown(existing).name)”") { model, _ in model.confirmMissingLink(request) }, cancel]
            }
            return request.suggestedPath == nil ? [done] : [DialogButton("新建并打开") { model, _ in model.confirmMissingLink(request) }, cancel]
        case .error(let alert):
            // 文件操作被打开着的文稿挡下：直接打开挡住它的那一篇（修复重构计划 3E-6 第 2 件）
            return alert.blockingSessionID == nil ? [done] : [DialogButton("打开文稿") { model, _ in model.openBlockingDocument(of: alert) }, cancel]
        case .turnOffICloudDrive(let id):
            return [cancel, DialogButton("关闭并移除本地副本", .destructive) { model, _ in model.confirmTurnOffICloudDrive(id) }]
        case .unifyFormats(let request):
            let cancel = DialogButton("取消", .cancel) { model, _ in model.cancelUnify(request) }
            let unify = DialogButton("统一格式") { model, _ in model.confirmUnify(request) }
            // 没有换写法、自己来点的，「以后再说」和「取消」是一回事
            guard request.previous != nil else { return [cancel, unify] }
            return [unify, DialogButton("以后再说") { [id] model, _ in model.cancelDialog(id) }, cancel]
        case .restoreFormats(let id): return [
                DialogButton("恢复") { model, _ in model.confirmRestoreFormats(id) },
                DialogButton("删除原件", .destructive) { model, _ in model.confirmDeleteOriginals(id) },
                cancel,
            ]
        case .question(let question): return question.buttons
        case .fileImporter, .quickLook: return []
        }
    }
}

extension SharedQuestion {
    fileprivate var buttons: [DialogButton] {
        func button(_ title: String, _ style: UIAlertAction.Style = .default, _ act: @escaping (SharedAppStore) -> Void) -> DialogButton {
            DialogButton(title, style) { model, _ in model.answer(self, act) }
        }
        func folder(_ title: String, _ style: UIAlertAction.Style = .default, _ choice: SharedAppStore.ICloudDefaultFolderChoice, failing: String = "") -> DialogButton {
            DialogButton(title, style) { model, _ in model.answerDefaultFolderQuestion(self, choice, failing: failing) }
        }
        return switch subject {
        case .preferencesSync(.chooseSide), .preferencesSync(.largeDifference): [
            button("以云端为准") { $0.resolvePreferencesSync(.useCloud) },
            button("以本机为准") { $0.resolvePreferencesSync(.useLocal) },
            button("取消", .cancel) { $0.resolvePreferencesSync(.cancel) },
        ]
        case .preferencesSync(.timedOut): [
            button("重试") { $0.retryPreferencesSync() },
            button("以本机开始同步") { $0.startPreferencesSyncFromLocal() },
            button("取消", .cancel) { $0.acknowledgePreferencesSyncPrompt(.timedOut) },
        ]
        case .preferencesSync(.accountChanged): [
            button("好", .cancel) { $0.acknowledgePreferencesSyncPrompt(.accountChanged) },
        ]
        case .iCloudDefaultFolder: [
            folder("等待同步", .default, .waitForCloud),
            folder("新建“斟酌笔记”", .default, .createFolder, failing: "无法新建文件夹"),
            folder("取消", .cancel, .cancel, failing: "无法关闭iCloud云盘"),
        ]
        }
    }
}

extension PendingUnsavedClose {
    fileprivate func wording(in model: WindowModel) -> UnsavedCloseWording {
        UnsavedCloseWording(
            request: self, iCloudIsAbnormal: model.shared.isICloudAbnormalIncludingConnecting,
            copyLocation: model.store.localCopyDestination.name
        )
    }
}
