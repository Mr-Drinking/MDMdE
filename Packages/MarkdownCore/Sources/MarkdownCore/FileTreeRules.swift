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
    public struct VisibleRow: Equatable, Sendable {
        public let path: String
        public let depth: Int

        public init(path: String, depth: Int) {
            self.path = path
            self.depth = depth
        }
    }

    /// 把一个分区内当前展开可见的行按显示顺序展平，根工作区深度为 0，每嵌套一层加 1。
    public static func visibleRows(
        roots: [String],
        expanded: Set<String>,
        isFolder: (String) -> Bool,
        children: (String) -> [String],
        canExpandRoot: (String) -> Bool = { _ in true }
    ) -> [VisibleRow] {
        var result: [VisibleRow] = []

        func appendChildren(of folder: String, depth: Int) {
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
    public static func separatorDepthByPath(for rows: [VisibleRow]) -> [String: Int] {
        var result: [String: Int] = [:]
        result.reserveCapacity(rows.count)
        for index in rows.indices {
            let current = rows[index]
            let nextDepth = (index + 1 < rows.count) ? rows[index + 1].depth : current.depth
            result[current.path] = min(current.depth, nextDepth)
        }
        return result
    }

    /// 每行下方分隔线相对该行自身缩进需要向左回退的层级数（0 表示留在当前行文字左缘）。
    public static func outdentLevelsByPath(for rows: [VisibleRow]) -> [String: Int] {
        let depths = separatorDepthByPath(for: rows)
        var result: [String: Int] = [:]
        result.reserveCapacity(rows.count)
        for row in rows {
            let target = depths[row.path] ?? row.depth
            result[row.path] = max(0, row.depth - target)
        }
        return result
    }

    /// 一步算出分区内每行下方分隔线的左移层级数。
    public static func outdentLevelsByPath(
        roots: [String],
        expanded: Set<String>,
        isFolder: (String) -> Bool,
        children: (String) -> [String],
        canExpandRoot: (String) -> Bool = { _ in true }
    ) -> [String: Int] {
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
public enum DefaultCreateLocation: String, CaseIterable, Identifiable, Codable, Sendable {
    case local
    case iCloud

    public var id: Self { self }

    public init(fromStored raw: String) {
        switch raw {
        case "iCloud", "icloud": self = .iCloud
        default: self = .local
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(fromStored: (try? container.decode(String.self)) ?? "local")
    }
}

/// 新建文稿/文件夹的目标位置。
public enum CreateItemDestination: Equatable, Sendable {
    /// 已存在的逻辑文件夹（例如「斟酌笔记」、子文件夹或外部文件夹）。
    case folder(String)
    /// 工具栏指定的本机内置目录，不能按显示名查找同名的外部工作区。
    case builtIn(String)
    /// 工具栏指定的 iCloud 内置目录（`iCloud Container/Documents/斟酌笔记`）。
    case iCloudBuiltIn(String)
    /// App 文稿根目录（`Documents/`）：本机「斟酌笔记」不存在时，文件面板「＋」新建落到这里。
    case appDocumentsRoot
    /// 专属 iCloud 容器文稿根目录（`iCloud Container/Documents/`）：iCloud「斟酌笔记」不存在时落到这里。
    case iCloudDocumentsRoot

    /// 用实际落盘的名称构造索引路径。指定目录已包含作用域，内置目录只带名称。
    public func logicalPath(for name: String) -> String {
        switch self {
        case .appDocumentsRoot: name
        case .iCloudDocumentsRoot: WorkspacePath.iCloudLogicalRoot(forFolderName: name)
        case .builtIn(let folder), .folder(let folder): "\(folder)/\(name)"
        case .iCloudBuiltIn(let folder): "\(WorkspacePath.iCloudLogicalRoot(forFolderName: folder))/\(name)"
        }
    }
}

/// 文件面板「＋」新建文稿/文件夹的目标位置与弹窗提示规则。
public enum FileTreeCreateRules {
    /// 本机模式：「斟酌笔记」存在就建在其下，不在就建在根目录。
    public static func toolbarDestination(
        hasDefaultWorkspace: Bool,
        defaultWorkspaceName: String = "斟酌笔记"
    ) -> CreateItemDestination {
        hasDefaultWorkspace ? .builtIn(defaultWorkspaceName) : .appDocumentsRoot
    }

    /// 结合设置里的默认新建位置（本地 / iCloud）：两边规则完全对称，对应位置的「斟酌笔记」存在就建在其下，不在就建在对应根目录。
    /// iCloud 不可用或已关闭时自动回落到本地。
    public static func toolbarDestination(
        defaultLocation: DefaultCreateLocation,
        hasLocalDefaultWorkspace: Bool,
        hasICloudDefaultWorkspace: Bool,
        isICloudAvailable: Bool,
        defaultWorkspaceName: String = "斟酌笔记"
    ) -> CreateItemDestination {
        if defaultLocation == .iCloud && isICloudAvailable {
            return hasICloudDefaultWorkspace ? .iCloudBuiltIn(defaultWorkspaceName) : .iCloudDocumentsRoot
        }
        return hasLocalDefaultWorkspace ? .builtIn(defaultWorkspaceName) : .appDocumentsRoot
    }

    /// 各层目录的扫描都忽略隐藏项，不能创建无法从文件面板打开的项目。
    public static func isValidItemName(_ raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty
            && !name.hasPrefix(".")
            && !name.contains("/")
            && !name.contains(":")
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

    /// 当前文稿与上次访问的目录都可能已失去授权。
    public static func preferredDestination(
        currentDocument: String?, lastFolder: String, roots: [String], canCreate: (String) -> Bool
    ) -> CreateItemDestination {
        let candidates = [currentDocument.map(WorkspacePath.parent) ?? "", lastFolder] + roots
        guard let folder = candidates.first(where: { !$0.isEmpty && canCreate($0) }) else {
            return .appDocumentsRoot
        }
        return .folder(folder)
    }

    /// 询问新建名称的弹窗说明。由文件面板「＋」打开时用分号连接长按文件夹「在此处…」的提示（单行不换行）。
    public static func promptMessage(
        destination: CreateItemDestination,
        defaultName: String,
        showsLongPressHint: Bool
    ) -> String {
        let locationPrefix: String
        switch destination {
        case .builtIn(let folder):
            locationPrefix = "在“\(WorkspacePath.name(of: folder))”中创建"
        case .iCloudBuiltIn(let folder):
            locationPrefix = "在iCloud的“\(WorkspacePath.name(of: folder))”中创建"
        case .folder(let folder):
            let displayName = WorkspacePath.name(of: folder)
            if WorkspacePath.isICloudContainerPath(folder),
               WorkspacePath.relative(folder).isEmpty,
               !displayName.contains("iCloud")
            {
                locationPrefix = "在iCloud的“\(displayName)”中创建"
            } else {
                locationPrefix = "在“\(displayName)”中创建"
            }
        case .appDocumentsRoot:
            locationPrefix = "在根目录中创建"
        case .iCloudDocumentsRoot:
            locationPrefix = "在iCloud根目录中创建"
        }
        guard showsLongPressHint else {
            return "\(locationPrefix)。不填名称则使用“\(defaultName)”。"
        }
        return "\(locationPrefix)，不填名称则使用“\(defaultName)”；长按文件夹选择“在此处…”可在指定位置创建。"
    }
}
