// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 用「打开文件夹…」挂上的文件夹在文件面板里那一行叫什么（从 App 的 `ExternalFolderMounts.friendlyFolderName` 挪来，
// 修复重构计划 3E-6 补；纯逻辑，配单元测试，AGENTS.md 第 1 条）。

import Foundation

/// 外部文件夹那一行的名字。
///
/// 只在挂上、重新选这个文件夹的那一下取一次，存进挂载表（App 的 `ExternalFolderMounts`）；退出 App 再打开、重新扫描都用存下来的名字。
/// 这个名字是路径 `External://<名字>/…` 的第一级，标签页、收藏、最近打开都按它记，所以这里的取法改了，已经挂着的不跟着改名，
/// 移除以后重新打开、或者再选一次这个文件夹才换成新名字。
public enum ExternalFolderNaming {
    /// 「文件」App 里「我的iPhone」「我的iPad」本身在磁盘上的目录名（本机文件提供器的存储目录）。
    static let localDeviceRootDirectoryName = "File Provider Storage"
    /// 用户的「iCloud云盘」在磁盘上的目录名。
    static let iCloudDriveDirectoryName = "com~apple~CloudDocs"

    /// - `localizedName`：系统给的显示名（`URLResourceValues.localizedName`），取不到为 nil。有、又不全是空白，就按它取。
    ///   磁盘上的冒号在里面写成了斜杠（同「文件」App），换回来：别处都照磁盘上的名字显示，路径里的名字也不能带斜杠；
    /// - `lastPathComponent`：目录名。没有显示名时按它取，它也是空的叫「外部文件夹」；
    /// - `localDeviceName`：本机是 `iPhone` 还是 `iPad`（App 的 `WorkspaceStore.localDeviceName`）。
    ///
    /// 认得出的两个目录换成「文件」App 里的叫法，别的照原名：
    /// - 「File Provider Storage」：「文件」App 里的「我的iPhone」本身，叫「我的iPhone」，iPad 上叫「我的iPad」（作者 2026-12-17 定，
    ///   原来叫「本地文件」）。和文件面板「我的iPhone」分区的标题同一处拼（`WorkspaceScope.sectionTitle`），这一行和分区同名。
    ///   老式文件提供器（`NSFileProviderExtension`）的存储根也叫这个目录名（SDK 头文件），按名字分不出来，一样叫「我的iPhone」；
    /// - 「com~apple~CloudDocs」：用户的 iCloud云盘，叫「iCloud云盘」。
    public static func displayName(localizedName: String?, lastPathComponent: String, localDeviceName: String) -> String {
        if let localizedName, !localizedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return knownName(of: localizedName, localDeviceName: localDeviceName) ?? nameOnDisk(localizedName)
        }
        if let known = knownName(of: lastPathComponent, localDeviceName: localDeviceName) {
            return known
        }
        return lastPathComponent.isEmpty ? "外部文件夹" : lastPathComponent
    }

    /// 列表里的一行，按挂上的先后排。
    public struct Row: Sendable {
        public let id: UUID
        /// 去重以前的名字，存在挂载表里的那个。
        public let displayName: String
        /// 刚打开 App、还没扫到这一行：照旧叫上次在列表里的名字。标签页、收藏正按这个名字等着它，别的行不能先拿走。
        public let keptName: String?

        public init(id: UUID, displayName: String, keptName: String? = nil) {
            self.id = id
            self.displayName = displayName
            self.keptName = keptName
        }
    }

    /// 各行在列表里的名字：同名的从第二个起加序号，前面的移除了后面的顶上来。
    public static func listedNames(for rows: [Row]) -> [UUID: String] {
        var used = Set(rows.compactMap(\.keptName))
        return Dictionary(rows.map { ($0.id, $0.keptName ?? unique($0.displayName, among: &used)) }) { first, _ in first }
    }

    /// 只有这一行时在列表里叫什么：头一次扫描它，还没和别的行排名字的时候用。
    public static func listedName(for displayName: String) -> String {
        var used: Set<String> = []
        return unique(displayName, among: &used)
    }

    /// 系统的显示名换回磁盘上的写法。
    private static func nameOnDisk(_ shown: String) -> String { shown.replacingOccurrences(of: "/", with: ":", options: .literal) }

    /// 和 `used` 里的都不重（不区分大小写）的名字：照原名，重了就加序号。取了就记进 `used`。
    public static func unique(_ preferred: String, among used: inout Set<String>) -> String {
        // 早先挂上的，存下来的名字里也许还写着斜杠
        let base = preferred.isEmpty ? "外部文件夹" : nameOnDisk(preferred)
        var name = base
        var number = 1
        while FileNameCollisionRules.containsCaseInsensitively(name, in: used) {
            number += 1
            name = "\(base) \(number)"
        }
        used.insert(name)
        return name
    }

    /// 认得出的目录名换成的名字；认不出为 nil。
    private static func knownName(of directoryName: String, localDeviceName: String) -> String? {
        switch directoryName {
        case localDeviceRootDirectoryName: WorkspaceScope.external.sectionTitle(localDeviceName: localDeviceName)
        case iCloudDriveDirectoryName: "iCloud云盘"
        default: nil
        }
    }
}
