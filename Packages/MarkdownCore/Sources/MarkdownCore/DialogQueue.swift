// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 一个窗口的弹窗队列（ADR-007「弹窗和横幅」）。提示框、文件选择器、快速查看都排在里面。这里只管先后和结果，不知道弹窗问的是什么：
//   · 一次只显示一个，后来的等前一个从屏幕上收完；
//   · 每个弹窗只有一个结果：回答、取消、问的东西变了撤下，哪个先到算哪个。`finish` 只把它交出来一次，晚到的什么都拿不到；
//   · 没有结果的一直排着。没弹上、被系统收走了，再弹一次。
// 屏幕上此刻是什么样，由界面每次现读了告诉 `step`，不靠弹出、收起的通知去配对。

public struct DialogQueue<Dialog: Identifiable> {
    /// 先来的在前，正在显示的总在最前面。
    public private(set) var all: [Dialog] = []
    /// 交给界面弹出来的那一个。有结果了、撤下了也还记着，直到它从屏幕上收完。
    private var onScreen: (id: Dialog.ID, hasAppeared: Bool)?

    public init() {}

    /// 没有等着的，屏幕上也收干净了。
    public var isAtRest: Bool { all.isEmpty && onScreen == nil }

    /// 最前面那一个已经露出来了，里面可能写了一半。答应了弹、屏幕上还没有的不算。
    public var isShowing: Bool { onScreen.map { $0.hasAppeared && $0.id == all.first?.id } == true }

    public mutating func append(_ dialog: Dialog) {
        all.append(dialog)
    }

    /// 有结果了：从队列里拿掉，交给调用方去做。已经有过结果的返回 nil。
    public mutating func finish(_ id: Dialog.ID) -> Dialog? {
        all.firstIndex { $0.id == id }.map { all.remove(at: $0) }
    }

    /// 撤下问的东西已经变了的，正在显示的也收起来。
    public mutating func withdraw(where isStale: (Dialog) -> Bool) -> [Dialog] {
        all.filter(isStale).compactMap { finish($0.id) }
    }

    /// 问的还是那个东西，只是换了名字、挪了地方：原地改，不重新弹。
    public mutating func update(_ change: (inout Dialog) -> Void) {
        for index in all.indices { change(&all[index]) }
    }

    /// 交给界面的那一个此刻怎么样。
    public enum Presence {
        /// 答应了弹，屏幕上还没有。
        case arriving
        /// 正在弹出、收起。
        case moving
        case visible
        /// 不在屏幕上了。
        case gone
    }

    public enum Step {
        /// 没有要做的，等队列再变，或者能显示了再说。
        case idle
        /// 还在弹出、收起，过一会儿再来。
        case wait
        /// 轮到这一个，弹出来。
        case show(Dialog)
        /// 有结果了，把屏幕上的收起来。
        case hide
    }

    /// 走一步。`canShow`：现在能不能弹新的，总览、共享表单开着的时候不能。`presence`：上一次 `show` 交出去的那一个怎么样，没有就是 nil。
    public mutating func step(canShow: Bool, presence: Presence? = nil) -> Step {
        if let current = onScreen {
            let isWanted = current.id == all.first?.id
            switch presence {
            case .arriving: return isWanted ? .wait : .hide
            case .moving:
                onScreen?.hasAppeared = true
                return .wait
            case .visible:
                onScreen?.hasAppeared = true
                return isWanted ? .idle : .hide
            case .gone, nil: onScreen = nil
            }
        }
        guard canShow, let next = all.first else { return .idle }
        onScreen = (next.id, false)
        return .show(next)
    }
}
