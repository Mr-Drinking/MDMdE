// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

@available(macOS 14, iOS 17, *)
extension DocumentSessionCore {
    public enum Phase: Equatable, Sendable {
        case opening, saved, modified, saving, conflict, frozen, detached, failed, closed
    }

    /// 保存可以和移动、关闭重叠，恢复只读稿时也可以先断开再载入。
    /// 正文和系统文稿的改动标记随时能变，只在查询时判断，不缓存第二份脏状态。
    struct State {
        enum Load {
            case opening, loaded, failed(String, download: Bool)
        }

        enum Connection: Equatable {
            case attached, conflict, frozen(generation: UInt64), detached(Detachment)
        }

        enum Exit {
            case saved, copied, discarded
        }

        var load = Load.opening
        var saveError: String?
        private(set) var connection = Connection.attached
        /// 外部移动通知给出的新地址（仅用于横幅「打开新位置」，不跟随移动）。
        var movedToURL: URL?
        /// 正在等待 100ms 核对外部删除/移动（期间暂停写盘且禁止修剪）。
        var checkingRemoval = false
        /// 已收到真实外部移动回调（已永久锁写），等待 100ms 落定断开的序号。
        var pendingMoveSequence: UInt64?
        var saveRequests = 0
        var copyRequests = 0
        var writingOriginal = false
        var closing = false
        var resolving = false
        /// 正在转成 UTF-8：另存原件要等写盘。
        var converting = false
        var copy: DocumentSaveSnapshot?
        private(set) var exit: Exit?

        var detachment: Detachment? {
            if case .detached(let reason) = connection { return reason }
            return nil
        }

        func phase(dirty: @autoclosure () -> Bool) -> Phase {
            if exit != nil { return .closed }
            switch connection {
            case .detached: return .detached
            case .frozen: return .frozen
            case .conflict: return .conflict
            case .attached: break
            }
            switch load {
            case .opening: return .opening
            case .failed: return .failed
            case .loaded:
                let isDirty = dirty()
                if writingOriginal || (saveRequests > 0 && isDirty) { return .saving }
                if saveError != nil { return .failed }
                return isDirty ? .modified : .saved
            }
        }

        /// 连接中可以进入或解决冲突、进入冻结；冻结可推进到更新代次或永久断开，仅重载核对通过时允许显式退出冻结。
        /// 永久断开后只可关闭，晚到的通知不能接回原件。
        mutating func changeConnection(to next: Connection, allowingExitFromFrozen: Bool = false) -> Bool {
            guard exit == nil, detachment == nil, connection != next else { return false }
            if case .frozen(let oldGen) = connection {
                switch next {
                case .detached:
                    break
                case .frozen(let newGen):
                    guard newGen > oldGen else { return false }
                case .attached, .conflict:
                    guard allowingExitFromFrozen else { return false }
                }
            }
            connection = next
            return true
        }

        func hasCopy(revision: Int, text: @autoclosure () -> String) -> Bool {
            guard let copy, copy.revision == revision else { return false }
            return DocumentSaveSnapshot.sameText(copy.editorText, text())
        }

        /// 只有这三种依据可以结束会话。备份和窗口引用都不参与判断。
        mutating func finish(_ reason: Exit) {
            precondition(exit == nil)
            exit = reason
        }
    }
}
