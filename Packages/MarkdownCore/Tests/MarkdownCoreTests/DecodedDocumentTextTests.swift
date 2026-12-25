// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 认编码（ADR-007「编码」）。两个方向都要守：坏稿绝不能给转换，完好的旧稿照旧认得出。
final class DecodedDocumentTextTests: XCTestCase {
    private static let text = """
    # 读书笔记

    今天把第三章的草稿改完了，明天开始写第四章。下午去了一趟图书馆，借到两本关于明清园林的书。

    ## 要点

    - 价格：每本 38 元，折后**“八折”**起
    - 作者在序言里说，写作最难的不是开头，而是知道什么时候停下来。
    - 用 Git 管理版本，每天提交一次（见 `docs/notes.md`）

    > 春江潮水连海平，海上明月共潮生。江流宛转绕芳甸，月照花林皆似霰。

    1. 先列提纲，再补细节；
    2. 读三遍，删掉可有可无的句子。

    晚上和朋友吃饭，聊到旅行计划：五月去云南，还是等秋天去新疆？没有定下来。
    """
    private static let traditional = text.applyingTransform(StringTransform("Hans-Hant"), reverse: false)!

    private func decode(_ bytes: some Sequence<UInt8>) -> DecodedDocumentText { DecodedDocumentText(decoding: Data(bytes)) }

    private func utf16(_ text: String, littleEndian: Bool, bom: Bool) -> Data {
        Data(((bom ? [0xFEFF] : [UInt16]()) + Array(text.utf16)).flatMap { unit in
            littleEndian ? [UInt8(unit & 0xFF), UInt8(unit >> 8)] : [UInt8(unit >> 8), UInt8(unit & 0xFF)]
        })
    }

    /// 只缺了标成 U+FFFD 的一处，前后的字都在。
    private static func isTextWithGaps(_ shown: String, of text: String) -> Bool {
        guard let first = shown.firstIndex(of: "\u{FFFD}"), let last = shown.lastIndex(of: "\u{FFFD}") else { return false }
        let head = shown[..<first], tail = shown[shown.index(after: last)...]
        return text.hasPrefix(head) && text.hasSuffix(tail) && head.count + tail.count == text.count - 1
    }

    // MARK: 坏稿

    /// 哪个字节没了都一样：按 UTF-8 显示，看得出坏在哪儿，前后的字都在，不给转换。
    func testLosingAnySingleByteIsShownAsDamagedUTF8() {
        for text in [Self.text, Self.traditional] {
            let bytes = Array(text.utf8)
            for i in bytes.indices {
                var broken = bytes
                broken.remove(at: i)
                let decoded = decode(broken)
                if String(bytes: broken, encoding: .utf8) != nil {
                    XCTAssertEqual(decoded.encoding, .utf8, "\(i)")
                    continue
                }
                XCTAssertEqual(decoded.encoding, .damaged, "\(i)")
                XCTAssertTrue(Self.isTextWithGaps(decoded.text, of: text), "\(i)")
            }
        }
    }

    /// 短稿、多处损坏、截断、夹着 0x00：可以说分不清，不能说是完好的旧编码。
    func testDamagedUTF8IsNeverMistakenForAnIntactLegacyEncoding() {
        var rng = SeededGenerator(seed: 1)
        var damaged = 0
        for text in [Self.text, Self.traditional] {
            let scalars = Array(text.unicodeScalars)
            for length in [1, 2, 3, 4, 6, 9, 15, 30, 80] {
                for _ in 0..<700 {
                    let start = Int.random(in: 0...(scalars.count - length), using: &rng)
                    var bytes = scalars[start..<(start + length)].flatMap { Array(String($0).utf8) }
                    switch Int.random(in: 0..<7, using: &rng) {
                    case 0: bytes.remove(at: Int.random(in: bytes.indices, using: &rng))
                    case 6: for _ in 0..<min(3, bytes.count - 1) { bytes.remove(at: Int.random(in: bytes.indices, using: &rng)) }
                    case 1: bytes[Int.random(in: bytes.indices, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                    case 2: bytes.insert(UInt8.random(in: 0...255, using: &rng), at: Int.random(in: 0...bytes.count, using: &rng))
                    case 3: bytes.removeLast(min(bytes.count - 1, Int.random(in: 1...2, using: &rng)))
                    case 4: bytes.removeFirst(min(bytes.count - 1, Int.random(in: 1...2, using: &rng)))
                    default:
                        let at = Int.random(in: bytes.indices, using: &rng)
                        for i in at..<min(bytes.count, at + 8) { bytes[i] = 0 }
                    }
                    guard String(bytes: bytes, encoding: .utf8) == nil else { continue }
                    damaged += 1
                    let decoded = decode(bytes)
                    XCTAssertNil(decoded.encoding.legacyName, "\(bytes) 认成了 \(decoded.encoding)：\(decoded.text)")
                }
            }
        }
        XCTAssertGreaterThan(damaged, 5000)
    }

    /// 不是中文的 UTF-8 稿坏了一个字节：没有常用字表可比，字少的可以说分不清，照样按 UTF-8 显示、不给转换。
    func testDamagedUTF8InOtherScripts() {
        let texts = [
            "“Smart quotes” — and an em dash… café, naïve, façade.",
            "Сегодня я закончил черновик третьей главы, завтра начну четвёртую.",
            "今日は第三章の下書きを直した。明日から第四章を書き始める。",
            "오늘은 세 번째 장의 초고를 고쳤다. 내일부터 네 번째 장을 쓴다.",
        ]
        for text in texts {
            let bytes = Array(text.utf8)
            for i in bytes.indices where bytes[i] >= 0x80 {
                var broken = bytes
                broken.remove(at: i)
                let decoded = decode(broken)
                XCTAssertTrue([.damaged, .undetermined].contains(decoded.encoding.kind), "\(text) \(i)")
                XCTAssertTrue(Self.isTextWithGaps(decoded.text, of: text), decoded.text)
                XCTAssertEqual(decode(Array(repeating: text, count: 3).joined().utf8 + broken).encoding, .damaged, "\(text) \(i)")
            }
        }
    }

    /// 几个字的标题，不同的地方各少一个字节：任取两处、三处都不能认成别的编码。
    func testShortTitleMissingSeveralBytes() {
        for title in ["# 命名（已定級）", "- 命名（已定稿）"] {
            let bytes = Array(title.utf8), high = bytes.indices.filter { bytes[$0] >= 0x80 }
            for (a, i) in high.enumerated() {
                for (b, j) in high.enumerated() where b > a {
                    for k in [nil] + high[(b + 1)...].map(Optional.some) {
                        let left = bytes.indices.filter { $0 != i && $0 != j && $0 != k }.map { bytes[$0] }
                        XCTAssertNil(decode(left).encoding.legacyName, "\(title) \(i) \(j) \(k ?? -1)：\(decode(left).text)")
                    }
                }
            }
        }
    }

    func testDamagedFileKeepsTheUsualNormalization() {
        let decoded = decode([0xEF, 0xBB, 0xBF] + Array("甲\r\n".utf8) + [0xE4, 0xB8] + Array("\r\n".utf8))
        XCTAssertEqual(decoded.encoding, .damaged)
        XCTAssertEqual(decoded.text, "甲\n\u{FFFD}\n")
        XCTAssertTrue(decoded.report.hadBOM)
        XCTAssertEqual(decoded.report.lineEnding, .crlf)
    }

    /// 写着 U+FFFD 的好稿不是坏稿。
    func testReplacementCharacterInAnIntactFileIsOrdinaryText() {
        XCTAssertEqual(decode("甲\u{FFFD}乙\n".utf8).encoding, .utf8)
    }

    // MARK: 完好的旧编码

    func testIntactLegacyEncodingsAreRecognized() {
        // 四字节的表情、「裏」这类系统 Big5 表里没有的字也要读得出
        let samples: [(Data?, String, String)] = [
            (Self.text.data(using: .gb18030), "GB18030", Self.text),
            ((Self.text + "😀㊗").data(using: .gb18030), "GB18030", Self.text + "😀㊗"),
            (Self.traditional.data(using: .gb18030), "GB18030", Self.traditional),
            ((Self.traditional + "裏面恒久").data(using: .big5), "Big5", Self.traditional + "裏面恒久"),
            (utf16(Self.text, littleEndian: true, bom: true), "UTF-16", Self.text),
            (utf16(Self.traditional, littleEndian: false, bom: true), "UTF-16", Self.traditional),
            (utf16(Self.text, littleEndian: true, bom: false), "UTF-16 LE", Self.text),
            (utf16(Self.text, littleEndian: false, bom: false), "UTF-16 BE", Self.text),
            (Self.text.replacingOccurrences(of: "\n", with: "\r\n").data(using: .gb18030), "GB18030", Self.text),
        ]
        for (index, (data, name, text)) in samples.enumerated() {
            let decoded = data.map { DecodedDocumentText(decoding: $0) }
            XCTAssertEqual(decoded?.encoding, .legacy(name), "\(index)")
            XCTAssertTrue(decoded?.text == text, "\(index)")
        }
    }

    /// 几个字的短稿：四个常用汉字起认得出，再少就说分不清，不猜。
    func testShortLegacyFiles() {
        for (text, isRecognized) in [
            ("# 学习笔记\n", true), ("旧编码的字\n", true), ("同名的新文件。\n", true), ("中文内容，转码前只读。\n", true), ("# 日记\n", false),
        ] {
            let decoded = text.data(using: .gb18030).map { DecodedDocumentText(decoding: $0) }
            XCTAssertEqual(decoded?.encoding.kind, isRecognized ? .legacy : .undetermined, text)
            XCTAssertEqual(decoded?.text, text, "分不清也照读得通的那种显示")
        }
        for text in ["短。\n", "日記"] {
            XCTAssertEqual(DecodedDocumentText(decoding: utf16(text, littleEndian: true, bom: true)).encoding, .legacy("UTF-16"), "有 BOM 就不用猜")
        }
    }

    /// 从文章里随便截一段，八个字以上的都认得出，读出来一字不差。
    func testLegacyExcerptsAreRecognized() throws {
        var rng = SeededGenerator(seed: 2)
        for (text, encoding, name) in [(Self.text, String.Encoding.gb18030, "GB18030"), (Self.traditional, .big5, "Big5")] {
            let scalars = Array(text.unicodeScalars)
            for length in [12, 20, 40, 100] {
                for _ in 0..<400 {
                    let start = Int.random(in: 0...(scalars.count - length), using: &rng)
                    let excerpt = String(String.UnicodeScalarView(scalars[start..<(start + length)]))
                    guard excerpt.unicodeScalars.lazy.filter({ (0x4E00...0x9FFF).contains($0.value) }).count >= 8 else { continue }
                    let decoded = DecodedDocumentText(decoding: try XCTUnwrap(excerpt.data(using: encoding)))
                    XCTAssertEqual(decoded.encoding, .legacy(name), excerpt)
                    XCTAssertEqual(decoded.text, excerpt)
                }
            }
        }
    }

    /// 没有 BOM 的 UTF-16，两种字节序的短稿也认得出。
    func testShortUTF16WithoutBOM() {
        var rng = SeededGenerator(seed: 3)
        let lines = Self.text.split(separator: "\n").filter { $0.unicodeScalars.filter { $0.value >= 0x4E00 }.count >= 8 }
        for littleEndian in [true, false] {
            for line in lines {
                let decoded = DecodedDocumentText(decoding: utf16(line + "\n", littleEndian: littleEndian, bom: false))
                XCTAssertEqual(decoded.encoding, .legacy(littleEndian ? "UTF-16 LE" : "UTF-16 BE"), String(line))
                XCTAssertEqual(decoded.text, line + "\n")
            }
            for _ in 0..<300 {
                let excerpt = lines.shuffled(using: &rng).prefix(Int.random(in: 1...3, using: &rng)).joined(separator: "\n") + "\n"
                XCTAssertTrue(DecodedDocumentText(decoding: utf16(excerpt, littleEndian: littleEndian, bom: false)).text == excerpt)
            }
        }
    }

    /// 按 GB 18030 和 Big5 都读成常用汉字的几个字：拿不准就说分不清，不能认成另一种。
    func testAmbiguousShortTextIsNotGuessed() {
        for text in ["双键玻璃胶囊\n", "不会崩溃", "顶栏胶囊"] {
            let decoded = text.data(using: .gb18030).map { DecodedDocumentText(decoding: $0) }
            XCTAssertEqual(decoded?.encoding.kind, .undetermined, text)
        }
    }

    // MARK: 坏了的旧编码

    /// UTF-16 少一个字节，后面全错位。系统的解码悄悄丢掉最后半个字，读得「通」，转换就把整篇写成乱码。
    func testTruncatedUTF16IsNotConverted() {
        for littleEndian in [true, false] {
            let bytes = utf16(Self.text, littleEndian: littleEndian, bom: true)
            for i in stride(from: 2, to: bytes.count, by: 7) {
                var broken = bytes
                broken.remove(at: i)
                XCTAssertEqual(DecodedDocumentText(decoding: broken).encoding.kind, .undetermined, "\(i)")
            }
        }
        XCTAssertEqual(decode([0xFF, 0xFE, 0x2D, 0x4E, 0x00, 0xD8, 0x0A, 0x00]).encoding.kind, .undetermined, "落单的代理项")
        XCTAssertEqual(decode([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00]).encoding.kind, .undetermined, "UTF-32")
    }

    /// 坏了一个字节的 GBK 稿不能落到 UTF-16 里去。
    func testDamagedGBKIsNotReadAsAnotherEncoding() throws {
        let bytes = Array(try XCTUnwrap(Self.text.data(using: .gb18030)))
        for i in bytes.indices where bytes[i] >= 0x80 {
            var broken = bytes
            broken.remove(at: i)
            let decoded = decode(broken)
            XCTAssertTrue(decoded.encoding == .legacy("GB18030") || decoded.encoding.kind == .undetermined, "\(i) \(decoded.encoding)")
        }
    }

    /// 长篇 GBK 稿里粘进一段 UTF-8：照哪种读都有一段是乱码，转换会把那一段写坏。
    func testMixedEncodingsAreNotConverted() throws {
        let gbk = try XCTUnwrap(Self.text.data(using: .gb18030))
        let mixed = Data((0..<20).flatMap { _ in gbk }) + Data("这一段是后来补的\n".utf8) + gbk
        XCTAssertNotNil(String(data: mixed, encoding: .gb18030), "按 GB 18030 读得通，才算测到")
        XCTAssertEqual(DecodedDocumentText(decoding: mixed).encoding.kind, .undetermined)
    }

    /// 日文的旧编码按 GB 18030 也读得通，读出来是另一些字：不算认得准，猜出来的那种由用户核对。
    func testJapaneseLegacyTextIsNotConverted() throws {
        let text = "今日は第三章の下書きを直した。明日から第四章を書き始める。図書館で庭園の本を二冊借りた。\n"
        let data = try XCTUnwrap(text.data(using: .japaneseEUC))
        XCTAssertNotNil(String(data: data, encoding: .gb18030), "按 GB 18030 读得通，才算测到")
        XCTAssertEqual(DecodedDocumentText(decoding: data).encoding.kind, .undetermined)
    }

    func testWesternSingleByteTextIsNotConverted() {
        XCTAssertEqual(decode(Array("caf".utf8) + [0xE9] + Array(" au lait\n".utf8)).encoding.kind, .undetermined)
    }
}
