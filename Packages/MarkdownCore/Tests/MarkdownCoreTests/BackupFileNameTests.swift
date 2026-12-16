// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 冲突副本、关页时另存的副本的名字（修复重构计划 3A 从 `DocumentSession` 下沉到这里）。
final class BackupFileNameTests: XCTestCase {

    private let stamp = "20261216-093005"
    /// 「 (冲突副本 iPad 20261216-093005)」：36 个 UTF-8 字节。
    private var conflictSuffix: String { " (冲突副本 iPad \(stamp))" }
    /// 配上面那个后缀和 `.md`，原名能占的字节数：247 − 36 − 3。
    private let stemBudget = 208

    // MARK: 整个名字

    func testConflictCopyName() {
        XCTAssertEqual(
            BackupFileName.conflictCopy(stem: "审计", label: "张三的 iPad", stamp: stamp, ext: ".md"),
            "审计 (冲突副本 张三的 iPad 20261216-093005)"
        )
        // 没有扩展名的文件
        XCTAssertEqual(
            BackupFileName.conflictCopy(stem: "LICENSE", label: "磁盘版本", stamp: stamp, ext: ""),
            "LICENSE (冲突副本 磁盘版本 20261216-093005)"
        )
    }

    /// 设备名是空的，或者清理完什么都不剩，写「冲突版本」。
    func testConflictCopyFallsBackWhenLabelIsEmptyAfterCleaning() {
        let expected = "审计 (冲突副本 冲突版本 20261216-093005)"
        XCTAssertEqual(BackupFileName.conflictCopy(stem: "审计", label: "", stamp: stamp, ext: ".md"), expected)
        XCTAssertEqual(BackupFileName.conflictCopy(stem: "审计", label: "  ", stamp: stamp, ext: ".md"), expected)
        XCTAssertEqual(BackupFileName.conflictCopy(stem: "审计", label: "\u{0007}\n", stamp: stamp, ext: ".md"), expected)
    }

    /// 设备名里的路径分隔符不能进文件名，过长的设备名截到 48 字节。
    func testConflictCopyCleansAndClipsLabel() {
        XCTAssertEqual(
            BackupFileName.conflictCopy(stem: "审计", label: "a/b:c", stamp: stamp, ext: ".md"),
            "审计 (冲突副本 a-b-c 20261216-093005)"
        )
        let longDevice = String(repeating: "机", count: 20)
        XCTAssertEqual(
            BackupFileName.conflictCopy(stem: "审计", label: longDevice, stamp: stamp, ext: ".md"),
            "审计 (冲突副本 \(String(repeating: "机", count: 16)) 20261216-093005)"
        )
    }

    func testUnsavedCopyName() {
        XCTAssertEqual(
            BackupFileName.unsavedCopy(stem: "审计", stamp: stamp, ext: ".md"),
            "审计 (未保存的更改 20261216-093005)"
        )
    }

    /// 75 个汉字的原名（225 字节）再拼后缀会超过 APFS 的 255 字节，存不下去冲突横幅就一直关不掉：原名要截短，后缀整段留着。
    func testLongNamesLeaveRoomForExtensionAndCollisionNumber() {
        let longStem = String(repeating: "斟", count: 75)
        for name in [
            BackupFileName.conflictCopy(stem: longStem, label: "张三的 iPad Pro", stamp: stamp, ext: ".md"),
            BackupFileName.unsavedCopy(stem: longStem, stamp: stamp, ext: ".md"),
        ] {
            XCTAssertLessThanOrEqual((name + ".md").utf8.count, BackupFileName.maxNameUTF8Bytes, name)
            // 重名时调用方还要加序号，「 999」这样的再加上去也不超过 255
            XCTAssertLessThanOrEqual((name + " 999.md").utf8.count, 255, name)
            XCTAssertTrue(name.hasPrefix("斟斟斟"), name)
            XCTAssertTrue(name.hasSuffix(" \(stamp))"), name)
        }
    }

    // MARK: 截断

    func testShortStemIsKeptWhole() {
        XCTAssertEqual(
            BackupFileName.boundedBaseName(stem: "审计", suffix: conflictSuffix, ext: ".md"),
            "审计" + conflictSuffix
        )
        XCTAssertEqual(conflictSuffix.utf8.count, 36)
    }

    /// 刚好放得下的不截，多一个字节就截掉最后一个字。
    func testStemIsClippedExactlyAtTheByteBudget() {
        let fits = String(repeating: "a", count: stemBudget)
        XCTAssertEqual(BackupFileName.boundedBaseName(stem: fits, suffix: conflictSuffix, ext: ".md"), fits + conflictSuffix)
        XCTAssertEqual((fits + conflictSuffix + ".md").utf8.count, BackupFileName.maxNameUTF8Bytes)

        XCTAssertEqual(
            BackupFileName.boundedBaseName(stem: fits + "b", suffix: conflictSuffix, ext: ".md"),
            fits + conflictSuffix
        )
    }

    /// 汉字 3 个字节：208 字节的预算放 69 个（207 字节），不会把第 70 个截成半个。
    func testClipsAtCharacterBoundaryForChinese() {
        let name = BackupFileName.boundedBaseName(stem: String(repeating: "斟", count: 100), suffix: conflictSuffix, ext: ".md")
        XCTAssertEqual(name, String(repeating: "斟", count: 69) + conflictSuffix)
    }

    /// 组合表情（零宽连接符连起来的一家四口，25 字节）要么整个留下，要么整个去掉。
    func testDoesNotSplitAnEmojiSequence() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        XCTAssertEqual(family.utf8.count, 25)
        let head = String(repeating: "a", count: stemBudget - 3)
        let name = BackupFileName.boundedBaseName(stem: head + family + "尾", suffix: conflictSuffix, ext: ".md")
        XCTAssertEqual(Array(name.unicodeScalars), Array((head + conflictSuffix).unicodeScalars))

        // 放得下就一个标量都不少
        let kept = BackupFileName.boundedBaseName(stem: "日记" + family, suffix: conflictSuffix, ext: ".md")
        XCTAssertEqual(Array(kept.unicodeScalars), Array(("日记" + family + conflictSuffix).unicodeScalars))
    }

    /// 截断处正好落在空格后面：空格不留，免得名字里出现两个连着的空格。
    func testClippedStemDropsTrailingSpace() {
        let head = String(repeating: "a", count: stemBudget - 1)
        XCTAssertEqual(
            BackupFileName.boundedBaseName(stem: head + " " + "后面的字", suffix: conflictSuffix, ext: ".md"),
            head + conflictSuffix
        )
    }

    /// 原名是空的（比如只有扩展名的文件）：只用后缀，去掉开头的空格。
    func testEmptyStemUsesSuffixAlone() {
        XCTAssertEqual(
            BackupFileName.boundedBaseName(stem: "", suffix: " (未保存的更改 \(stamp))", ext: ".md"),
            "(未保存的更改 \(stamp))"
        )
    }

    /// 后缀自己就放不下（正常用不到，设备名已经截到 48 字节）：只留后缀，截到上限。
    func testOversizedSuffixIsClippedInsteadOfOverflowing() {
        let suffix = " (" + String(repeating: "长", count: 90) + ")"
        let name = BackupFileName.boundedBaseName(stem: "审计", suffix: suffix, ext: ".md")
        XCTAssertEqual(name, "(" + String(repeating: "长", count: 81))
        XCTAssertLessThanOrEqual((name + ".md").utf8.count, BackupFileName.maxNameUTF8Bytes)
    }

    // MARK: 清理设备名

    /// 修复重构计划 1D：冲突副本文件名里的设备名留着零宽连接符，Cc 类控制符和换行去掉，「/」「:」换成「-」。
    func testLabelKeepsZeroWidthJoinerAndDropsControlCharacters() {
        let device = "\u{1F468}\u{200D}\u{1F4BB}的 iPad"
        XCTAssertEqual(
            Array(BackupFileName.sanitizedComponent(device, maxUTF8Bytes: 48).unicodeScalars),
            Array(device.unicodeScalars)
        )
        XCTAssertEqual(BackupFileName.sanitizedComponent("a/b:c\u{0007}d\ne\u{0085}f", maxUTF8Bytes: 48), "a-b-cdef")
    }

    func testLabelIsTrimmedAndClippedAtCharacterBoundary() {
        XCTAssertEqual(BackupFileName.sanitizedComponent("  iPad  ", maxUTF8Bytes: 48), "iPad")
        // 48 字节放 16 个汉字
        XCTAssertEqual(
            BackupFileName.sanitizedComponent(String(repeating: "机", count: 20), maxUTF8Bytes: 48),
            String(repeating: "机", count: 16)
        )
        // 表情放不下就整个去掉，前面留下的空格也去掉
        let technologist = "\u{1F468}\u{200D}\u{1F4BB}"
        XCTAssertEqual(
            Array(BackupFileName.sanitizedComponent("iPad " + technologist, maxUTF8Bytes: 8).unicodeScalars),
            Array("iPad".unicodeScalars)
        )
        XCTAssertEqual(BackupFileName.sanitizedComponent("iPad", maxUTF8Bytes: 0), "")
    }

    // MARK: 时间戳

    func testCompactTimestampUsesTheGivenTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 1, minute: 30, second: 5)))

        let beijing = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        XCTAssertEqual(FileNameTimestamp.compact(date, timeZone: beijing), "20261216-093005")
        XCTAssertEqual(FileNameTimestamp.compact(date, timeZone: calendar.timeZone), "20261216-013005")
        // 跨过零点时日期跟着时区走
        let honolulu = try XCTUnwrap(TimeZone(secondsFromGMT: -10 * 3600))
        XCTAssertEqual(FileNameTimestamp.compact(date, timeZone: honolulu), "20261215-153005")
    }

    /// 不传时区就按设备当前的时区，写法不变：8 位日期、连字符、6 位时间，全是 ASCII 数字。
    func testCompactTimestampDefaultFormat() {
        let bytes = Array(FileNameTimestamp.compact(Date()).utf8)
        XCTAssertEqual(bytes.count, 15)
        for (index, byte) in bytes.enumerated() {
            if index == 8 {
                XCTAssertEqual(byte, UInt8(ascii: "-"))
            } else {
                XCTAssertTrue((UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte), "第 \(index) 个字节不是数字")
            }
        }
    }
}
