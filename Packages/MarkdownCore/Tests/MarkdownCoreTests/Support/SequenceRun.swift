// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 固定种子的随机数（SplitMix64），失败时打印种子能单独重放。
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// 各组测试共用种子选择、重放和错误报告。随机选择集合中的元素前要先排序。
final class SequenceRun {
    static func seeds(
        _ suite: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ClosedRange<UInt64> {
        let prefix = "MDMDE_\(suite)_"
        if let seed = UInt64(environment[prefix + "SEED"] ?? "") { return seed...seed }
        if let count = UInt64(environment[prefix + "SEQUENCES"] ?? "") { return 1...max(1, count) }

        // 只缩短耗时的组。备份保留全部种子（673能撞到补写失败），格式栏至少试1000次才检查四种结果。
        let counts: (quick: UInt64, full: UInt64) = switch suite {
        case "BLOCKS": (2000, 20_000)
        case "EMPHASIS": (1000, 10_000)
        case "FORMAT": (1200, 3000)
        case "LIST_FORMAT": (1000, 10_000)
        case "RESTYLE": (100, 600)
        case "SCAN": (20, 100)
        case "SYNC", "FOLDER_INTERLEAVING", "FOLDER_RELOCATION", "EXTERNAL_MOVE",
             "INTERLEAVE", "QUEUE", "DAMAGE", "RETENTION", "FREEZE", "RECOVERY": (100, 1000)
        default: (1000, 1000)
        }
        return 1...(environment["MDMDE_TEST_PROFILE"] == "quick" ? counts.quick : counts.full)
    }

    private let seed: UInt64
    private let verbose: Bool
    private var steps: [String] = []

    init(seed: UInt64, verbose: Bool) {
        self.seed = seed
        self.verbose = verbose
    }

    func record(_ action: String) {
        if verbose { print("种子 \(seed) 第 \(steps.count) 步：\(action)") }
        steps.append("\(steps.count): \(action)")
    }

    func failure(_ message: String) -> String {
        "种子 \(seed) 违反不变量：\(message)\n步骤：\n" + steps.joined(separator: "\n")
    }
}

/// 测试自己记的账：最后打的字，写进原件以前要一直在屏幕上。不问会话有没有没存的：字真丢了，会话也说没有，就成了自己比自己。
@MainActor
struct TypedText {
    let text: String
    private let writes: Int

    /// 打之前先记，`files` 上已经写过的不算。
    init(_ text: String, before files: MemoryFileSystem) {
        self.text = text
        writes = files.writeLog.count
    }

    /// 打了以后有没有写进 `url`，不给就不管写在哪。写盘会理掉文末的空行，去掉再比。
    func isWritten(to url: URL? = nil, in files: MemoryFileSystem) -> Bool {
        files.writeLog.dropFirst(writes).contains { event in
            if let url, !files.sameFile(event.url, url) { return false }
            return event.text.trimmingCharacters(in: .newlines) == text.trimmingCharacters(in: .newlines)
        }
    }
}

extension UUID {
    /// 随机序列里新挂上的文件夹的编号，种子一样就一样。由名字算的不行：移除了又挂上还是同一个，测不出有没有重用。
    init(using random: inout some RandomNumberGenerator) {
        let (a, b) = (random.next() as UInt64, random.next() as UInt64)
        self = withUnsafeBytes(of: (a, b)) { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
