// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 只放内存里的一批东西，总字节数封顶，超了丢最久没用的。
/// 侧滑时垫在底下的画面用它存（docs/safari-tabs.md「侧滑返回来时路」）：一张十几兆，同时留着的没有几张，所以就用数组排先后。
public struct ByteCappedCache<Key: Hashable, Value> {
    public let capacity: Int
    public private(set) var bytes = 0
    /// 最久没用的在最前面。
    private var items: [(key: Key, value: Value, bytes: Int)] = []

    public init(capacity: Int) { self.capacity = capacity }

    public var count: Int { items.count }

    /// 放进去算用了一次。同一个键只留新的；自己就超过上限的不收，旧的也不留。
    public mutating func insert(_ value: Value, bytes size: Int, for key: Key) {
        removeAll { $0 == key }
        guard size <= capacity else { return }
        items.append((key, value, size))
        bytes += size
        while bytes > capacity { bytes -= items.removeFirst().bytes }
    }

    /// 取出来算用了一次。
    public mutating func value(for key: Key) -> Value? {
        guard let index = items.firstIndex(where: { $0.key == key }) else { return nil }
        let item = items.remove(at: index)
        items.append(item)
        return item.value
    }

    public mutating func removeAll(where matches: (Key) -> Bool) {
        items.removeAll { matches($0.key) }
        bytes = items.reduce(0) { $0 + $1.bytes }
    }

    public mutating func removeAll() {
        items = []
        bytes = 0
    }
}
