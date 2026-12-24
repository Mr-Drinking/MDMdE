// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 比较全文、写盘归一化都是整块取，结果要和逐字节走一遍一样。
/// 重放一组：MDMDE_LONG_TEXT_SEED=种子；改组数：MDMDE_LONG_TEXT_SEQUENCES=n。
final class LongTextComparisonTests: XCTestCase {

    // MARK: 样本

    private static let loneHigh: UInt16 = 0xD83D, loneLow: UInt16 = 0xDE00, replacement: UInt16 = 0xFFFD
    private static let composed: UInt16 = 0x00E9, decomposed: [UInt16] = [0x0065, 0x0301]
    private static let pieces = ["a", "#", "汉", "字", "😀", "🎉", "\r", "\n", "\r\n", " ", "\t"].map { Array($0.utf16) }
        + [[composed], decomposed, [replacement], [loneHigh], [loneLow]]

    private func randomUnits(_ random: inout SeededGenerator) -> [UInt16] {
        (0..<Int.random(in: 0...60, using: &random)).flatMap { _ in Self.pieces.randomElement(using: &random)! }
    }

    /// 第二份由第一份改零到两处得来，专挑写成字节以后仍然相同、或者差一点就相同的地方改。
    private func altered(_ units: [UInt16], _ random: inout SeededGenerator) -> [UInt16] {
        var units = units
        for _ in 0..<Int.random(in: 0...2, using: &random) {
            let surrogate = units.indices.filter { UTF16.isSurrogate(units[$0]) }.randomElement(using: &random)
            switch Int.random(in: 0..<6, using: &random) {
            case 0...2:
                // 本来就落单的，写成字节不变；成对的就拆开了
                if let surrogate { units[surrogate] = Self.replacement }
            case 3:
                // 一对颠倒过来，成了两个半个
                if let surrogate, surrogate + 1 < units.count { units.swapAt(surrogate, surrogate + 1) }
            case 4:
                if let i = units.firstIndex(of: Self.composed) { units.replaceSubrange(i...i, with: Self.decomposed) }
            default:
                guard let i = units.indices.randomElement(using: &random) else { continue }
                units.replaceSubrange(i...i, with: Self.pieces.randomElement(using: &random)!)
            }
        }
        return units
    }

    /// 从磁盘读回来的是原生串，落单的半个代理项已经换成 U+FFFD。
    private func native(_ units: [UInt16]) -> String { String(decoding: units, as: UTF16.self) }

    /// 编辑器交出来的是系统字符串，码元原样留着。要用不可变的来造：可变的一转过来就成了原生串。
    private func system(_ units: [UInt16]) -> String {
        let text = NSString(characters: units, length: units.count) as String
        XCTAssertFalse(text.isContiguousUTF8 && units.contains { $0 > 0x7F }, "转过来就成了原生串，要测的那条路没走到")
        return text
    }

    private func hex(_ units: [UInt16]) -> String { units.map { String($0, radix: 16) }.joined(separator: " ") }

    // MARK: 比较

    func testSameTextAgreesWithComparingByteByByte() {
        let seeds = SequenceRun.seeds("LONG_TEXT")
        var same = 0, sameWithOtherUnits = 0, different = 0
        for seed in seeds {
            var random = SeededGenerator(seed: seed)
            for _ in 0..<5 {
                let first = randomUnits(&random), second = altered(first, &random)
                for lhs in [native(first), system(first)] {
                    for rhs in [native(second), system(second)] {
                        let expected = lhs.utf8.elementsEqual(rhs.utf8)
                        guard DocumentSaveSnapshot.sameText(lhs, rhs) == expected, DocumentSaveSnapshot.sameText(rhs, lhs) == expected else {
                            return XCTFail("种子 \(seed)：应该\(expected ? "相同" : "不同")\n\(hex(first))\n\(hex(second))")
                        }
                    }
                }
                if !native(first).utf8.elementsEqual(native(second).utf8) { different += 1 }
                else if first == second { same += 1 }
                else { sameWithOtherUnits += 1 }
            }
        }
        guard seeds.count > 100 else { return }
        let pairs = seeds.count * 5
        XCTAssertGreaterThan(same, pairs / 4, "相同的太少")
        XCTAssertGreaterThan(different, pairs / 4, "不同的太少")
        XCTAssertGreaterThan(sameWithOtherUnits, pairs / 25, "码元不同、字节相同的太少，半个代理项那一步没走到")
    }

    // MARK: 归一化

    func testNormalizingAgreesWithGoingByteByByte() {
        for seed in SequenceRun.seeds("LONG_TEXT") {
            var random = SeededGenerator(seed: seed)
            for _ in 0..<5 {
                let units = randomUnits(&random)
                for text in [native(units), system(units)] {
                    guard Array(TextNormalizer.encode(text)) == bytesWithLF(text),
                          Array(TextNormalizer.normalizeMarkdownTrailingNewline(text).utf8) == normalized(text) else {
                        return XCTFail("种子 \(seed)：\(hex(units))")
                    }
                }
            }
        }
    }

    /// 对照：逐字节走一遍，CR、CRLF 变成 LF。
    private func bytesWithLF(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var previousWasCR = false
        for b in text.utf8 {
            if b == 0x0D { bytes.append(0x0A); previousWasCR = true; continue }
            if b == 0x0A && previousWasCR { previousWasCR = false; continue }
            previousWasCR = false
            bytes.append(b)
        }
        return bytes
    }

    /// 对照：再从末尾逐行回退，去掉尾部空行，恒以单个换行结尾。
    private func normalized(_ text: String) -> [UInt8] {
        var bytes = bytesWithLF(text)
        var end = bytes.count
        while end > 0 {
            var lineStart = end
            while lineStart > 0 && bytes[lineStart - 1] != 0x0A {
                lineStart -= 1
            }
            var lineIsBlank = true
            var i = lineStart
            while i < end {
                let b = bytes[i]
                if b != 0x20 && b != 0x09 {
                    lineIsBlank = false
                    break
                }
                i += 1
            }
            if lineIsBlank {
                end = lineStart > 0 ? lineStart - 1 : 0
            } else {
                break
            }
        }
        guard end > 0 else { return [] }
        bytes.removeSubrange(end..<bytes.count)
        bytes.append(0x0A)
        return bytes
    }

    // MARK: 半个代理项

    /// 编辑器里落单的半个代理项，存盘再读回来是 U+FFFD：不算有改动，也不算磁盘变了。
    func testHalfSurrogateReadBackAsReplacementIsNotAChange() throws {
        let editor = system(Array("甲".utf16) + [Self.loneHigh] + Array("乙\n".utf16))
        let disk = try XCTUnwrap(TextNormalizer.decodeUTF8(TextNormalizer.encode(editor))).text
        XCTAssertEqual(disk, "甲\u{FFFD}乙\n")
        XCTAssertFalse(DocumentSaveSnapshot(loadedText: disk).hasUnsavedChanges(in: editor, documentIsDirty: false))
        let result = DiskReloadResult.classify(
            diskText: disk, diskEncodingName: nil, saved: DocumentSaveSnapshot(loadedText: editor), savedEncodingName: nil,
            editorText: editor, documentIsDirty: false
        )
        XCTAssertEqual(result, .unchanged)
    }
}
