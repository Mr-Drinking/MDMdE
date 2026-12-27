// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置与个人收藏同步共用的三方合并（R1，决定第六节第 1、4 条；只借 VS Code 设置同步的做法，不搬代码）。
//
// 同步时手里有三份「键→值」：本机、云端，和基线（上次合并后两边应有的状态，存在本机）。有基线才分得清
// 「云端没有这一项」是别的设备删了，还是本机刚加、还没推上去。KVS 没有版本号，写前不能核对，所以每项一个键，
// 两台设备各改各的键，互不覆盖。

import Foundation

/// 按五条规则合并本机、云端和基线三份「键→值」。纯函数，不读写任何存储。
///
/// 1. 本机比基线，得出本机的新增、修改、删除；
/// 2. 云端比基线，得出云端的新增、修改、删除；
/// 3. 本机的改动写到云端，云端的改动套到本机；
/// 4. 同一个键两边都动过，以本机为准；
/// 5. 两边已经相同的键不动。
public enum ThreeWayMerge {
    /// 对一个键要做的改动。
    public enum Change<Value: Equatable>: Equatable {
        case set(Value)
        case remove
    }

    public struct Result<Key: Hashable, Value: Equatable>: Equatable {
        /// 本机要改的键。
        public var local: [Key: Change<Value>]
        /// 云端要改的键。
        public var remote: [Key: Change<Value>]
        /// 合并后两边应有的状态，存作新基线。
        public var merged: [Key: Value]

        public init(local: [Key: Change<Value>] = [:], remote: [Key: Change<Value>] = [:], merged: [Key: Value] = [:]) {
            self.local = local
            self.remote = remote
            self.merged = merged
        }
    }

    /// - Parameter baseline: 上次合并后的状态。没有就不能合并，要先比对（`InitialSyncComparison`）。
    public static func merge<Key: Hashable, Value: Equatable>(
        local: [Key: Value],
        remote: [Key: Value],
        baseline: [Key: Value]
    ) -> Result<Key, Value> {
        var result = Result<Key, Value>()
        for key in Set(local.keys).union(remote.keys).union(baseline.keys) {
            let mine = local[key]
            let theirs = remote[key]
            // 本机动过就以本机为准（规则 1、3、4），否则取云端的（规则 2、3）；两边相同时取哪个都一样（规则 5）
            let winner = mine != baseline[key] ? mine : theirs
            if let winner { result.merged[key] = winner }
            if winner != mine { result.local[key] = winner.map(Change.set) ?? .remove }
            if winner != theirs { result.remote[key] = winner.map(Change.set) ?? .remove }
        }
        return result
    }
}

extension ThreeWayMerge.Change: Sendable where Value: Sendable {}
extension ThreeWayMerge.Result: Sendable where Key: Sendable, Value: Sendable {}
