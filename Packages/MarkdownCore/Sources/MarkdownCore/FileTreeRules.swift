// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件面板的纯逻辑规则（配单元测试，AGENTS.md 第 1 条）：
//   · 窄屏列表行分隔线的缩进层级：相邻两行层级不同时，按较浅的那一行对齐；
//   · 工具栏「＋」新建文稿/文件夹的目标位置与命名弹窗提示文案。

import Foundation

/// 文件面板可见行及其下方分隔线的层级对齐规则。
///
/// 在 iPhone 竖屏分组列表里，默认每一行的底部分隔线都跟该行自己的文字左缘对齐：
/// 子文件夹最后一项下面接的是更浅层级的行时，分隔线会缩在右边、跟下一行错开。
/// 按相邻两行里较浅的层级对齐（`min(current.depth, next.depth)`）：
///   · 父行 → 子行：较浅的是父行自己，保持当前层级；
///   · 深层末项 → 更浅的后续行：较浅的是下一行，分隔线向左回退到下一行的层级；
///   · 分区末行：下方没有相邻行，偏移为 0（由系统隐藏末行分隔线）。
public enum FileTreeSeparatorRules {
    /// 一行。`path` 只拿来认是哪一行：文件树里是路径，大纲里是标题的键。
    public struct VisibleRow<Path: Hashable>: Equatable {
        public let path: Path
        public let depth: Int

        public init(path: Path, depth: Int) {
            self.path = path
            self.depth = depth
        }
    }

    /// 把一个分区内当前展开可见的行按显示顺序展平，根工作区深度为 0，每嵌套一层加 1。
    public static func visibleRows(
        roots: [WorkspacePath],
        expanded: Set<WorkspacePath>,
        isFolder: (WorkspacePath) -> Bool,
        children: (WorkspacePath) -> [WorkspacePath],
        canExpandRoot: (WorkspacePath) -> Bool = { _ in true }
    ) -> [VisibleRow<WorkspacePath>] {
        var result: [VisibleRow<WorkspacePath>] = []

        func appendChildren(of folder: WorkspacePath, depth: Int) {
            for child in children(folder) {
                result.append(VisibleRow(path: child, depth: depth))
                if isFolder(child), expanded.contains(child) {
                    appendChildren(of: child, depth: depth + 1)
                }
            }
        }

        for root in roots {
            result.append(VisibleRow(path: root, depth: 0))
            if canExpandRoot(root), expanded.contains(root) {
                appendChildren(of: root, depth: 1)
            }
        }
        return result
    }

    /// 每行下方分隔线应当对齐的目标层级（相邻两行里较浅的那个）。
    public static func separatorDepthByPath<Path>(for rows: [VisibleRow<Path>]) -> [Path: Int] {
        var result: [Path: Int] = [:]
        result.reserveCapacity(rows.count)
        for index in rows.indices {
            let current = rows[index]
            let nextDepth = (index + 1 < rows.count) ? rows[index + 1].depth : current.depth
            result[current.path] = min(current.depth, nextDepth)
        }
        return result
    }

    /// 每行下方分隔线相对该行自身缩进需要向左回退的层级数（0 表示留在当前行文字左缘）。
    public static func outdentLevelsByPath<Path>(for rows: [VisibleRow<Path>]) -> [Path: Int] {
        let depths = separatorDepthByPath(for: rows)
        var result: [Path: Int] = [:]
        result.reserveCapacity(rows.count)
        for row in rows {
            let target = depths[row.path] ?? row.depth
            result[row.path] = max(0, row.depth - target)
        }
        return result
    }

    /// 一步算出分区内每行下方分隔线的左移层级数。
    public static func outdentLevelsByPath(
        roots: [WorkspacePath],
        expanded: Set<WorkspacePath>,
        isFolder: (WorkspacePath) -> Bool,
        children: (WorkspacePath) -> [WorkspacePath],
        canExpandRoot: (WorkspacePath) -> Bool = { _ in true }
    ) -> [WorkspacePath: Int] {
        let rows = visibleRows(
            roots: roots,
            expanded: expanded,
            isFolder: isFolder,
            children: children,
            canExpandRoot: canExpandRoot
        )
        return outdentLevelsByPath(for: rows)
    }
}

/// 工具栏「＋」新建文稿/文件夹的默认存放位置（设置 › iCloud）。
public enum DefaultCreateLocation: String, CaseIterable, Identifiable, Sendable {
    case local
    case iCloud

    public var id: Self { self }
}

/// 文件面板「＋」新建文稿/文件夹的目标位置与弹窗提示规则。
///
/// 新建、导入放到哪里都是一个 `WorkspacePath`：一个文件夹，或者放着根文件夹、散文件的那一节自己（`WorkspacePath(.local)`），那就是根目录。
/// 新建出来的路径由它往下接落盘的名字。
public enum FileTreeCreateRules {
    /// 结合设置里的默认新建位置（本地 / iCloud）：两边规则完全对称，对应位置的「斟酌笔记」存在就建在其下，不在就建在对应根目录。
    /// iCloud 不可用或已关闭时自动回落到本地。
    public static func toolbarDestination(
        defaultLocation: DefaultCreateLocation,
        hasLocalDefaultWorkspace: Bool,
        hasICloudDefaultWorkspace: Bool,
        isICloudAvailable: Bool,
        defaultWorkspaceName: String = "斟酌笔记"
    ) -> WorkspacePath {
        let scope: WorkspaceScope = defaultLocation == .iCloud && isICloudAvailable ? .iCloud : .local
        let hasDefaultWorkspace = scope == .iCloud ? hasICloudDefaultWorkspace : hasLocalDefaultWorkspace
        return WorkspacePath(scope, hasDefaultWorkspace ? [defaultWorkspaceName] : [])
    }

    /// 各层目录的扫描都忽略隐藏项，不能创建无法从文件面板打开的项目。
    public static func isValidItemName(_ raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty
            && !WorkspacePath.isDotName(name)
            && !name.hasScalar("/")
            && !name.unicodeScalars.contains(where: FileNameCollisionRules.isDisallowedControlScalar)
    }

    public static let reservedRootNames: Set<String> = ["Inbox"]

    public static func isValidAppRootFolderName(
        _ raw: String,
        reservedNames: Set<String> = reservedRootNames
    ) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidItemName(name) && !reservedNames.contains { PathIdentity.equals($0, name, caseSensitive: false) }
    }

    /// 询问新建名称的弹窗说明。由文件面板「＋」打开时用分号连接长按文件夹「在此处…」的提示（单行不换行）。
    public static func promptMessage(
        destination: WorkspacePath,
        names: ExternalFolderNames,
        defaultName: String,
        showsLongPressHint: Bool
    ) -> String {
        let locationPrefix: String
        if destination.names.isEmpty {
            locationPrefix = "在\(destination.isInICloud ? "iCloud" : "")根目录中创建"
        } else {
            let name = names.shown(destination).name
            let isICloudRoot = destination.isInICloud && destination.parent == nil && !name.contains("iCloud")
            locationPrefix = "在\(isICloudRoot ? "iCloud的" : "")“\(name)”中创建"
        }
        guard showsLongPressHint else {
            return "\(locationPrefix)。不填名称则使用“\(defaultName)”。"
        }
        return "\(locationPrefix)，不填名称则使用“\(defaultName)”；长按文件夹选择“在此处…”可在指定位置创建。"
    }
}
