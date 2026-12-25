// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 按路径给每篇文稿记一样东西：看到哪儿、显不显示行号。文稿改名、移动、删掉时怎么跟都写在这里，几张表是一套规则。
/// 键不分 NFC、NFD，另外留着路径原来的写法，存盘按它存。
struct PathRecords<Value> {
    private var entries: [PathIdentity: (path: String, value: Value)] = [:]

    init(_ saved: [String: Value] = [:]) {
        for (path, value) in saved { self[path] = value }
    }

    /// 存盘用的样子。
    var byPath: [String: Value] {
        var flat: [String: Value] = [:]
        flat.reserveCapacity(entries.count)
        for entry in entries.values { flat[entry.path] = entry.value }
        return flat
    }

    subscript(path: String) -> Value? {
        get { entries[Self.key(path)]?.value }
        set { entries[Self.key(path)] = newValue.map { (path, $0) } }
    }

    /// 去掉这些路径的。返回有没有去掉什么。
    mutating func remove(where isGone: (String) -> Bool) -> Bool {
        let count = entries.count
        entries = entries.filter { !isGone($0.value.path) }
        return entries.count != count
    }

    /// 只是大小写或 NFC 写法变了。
    mutating func respell(_ old: String, as new: String) {
        guard let entry = entries.removeValue(forKey: Self.key(old)) else { return }
        entries[Self.key(new)] = (new, entry.value)
    }

    /// 改名、移动以后跟过去，文件夹里面的也跟着。返回有没有动过。
    mutating func follow(_ mappings: [String: String]) -> Bool {
        let count = entries.count
        let moved = entries.values
            .compactMap { entry in WorkspacePathMigration.rewritten(entry.path, using: mappings).map { (entry, $0) } }
            .sorted { $0.0.path < $1.0.path }
        // 先全部腾出来再放：一批里可能互相顶替
        for (entry, _) in moved { entries.removeValue(forKey: Self.key(entry.path)) }
        // 真的替换掉一篇时，那一篇的先清过了。还留在新路径上的，是以前在别处删掉、移走的同名文稿的，不能算到搬来的这一篇头上
        let targets = Set(mappings.values.map(Self.key))
        entries = entries.filter { _, entry in
            !([entry.path] + WorkspacePath.ancestors(of: entry.path)).contains { targets.contains(Self.key($0)) }
        }
        for (entry, target) in moved { entries[Self.key(target)] = (target, entry.value) }
        return !moved.isEmpty || entries.count != count
    }

    private static func key(_ path: String) -> PathIdentity { PathIdentity(path, caseSensitive: true) }
}
