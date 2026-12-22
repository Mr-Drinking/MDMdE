// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore
import XCTest

final class UnfinishedItemTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("UnfinishedItem-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    func testItemAppearsOnlyWhenFinished() throws {
        let item = UnfinishedItem(in: folder, device: "甲机", run: "一")
        try Data("字".utf8).write(to: item.url)
        XCTAssertEqual(names.count, 1)
        XCTAssertTrue(try XCTUnwrap(names.first).hasPrefix("."), "没放齐之前是隐藏的")
        let target = try item.finish(as: "稿.md")
        XCTAssertEqual(names, ["稿.md"])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "字")
        item.discard()
        XCTAssertEqual(names, ["稿.md"], "改好名字的不受影响")
    }

    /// 名字被占着：不覆盖，换个名字再试，不用重放。放弃的不留东西。
    func testTakenNameIsNotOverwritten() throws {
        try Data("别人的".utf8).write(to: folder.appendingPathComponent("稿.md"))
        let item = UnfinishedItem(in: folder, device: "甲机", run: "一")
        try Data("我的".utf8).write(to: item.url)
        XCTAssertThrowsError(try item.finish(as: "稿.md")) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists) }
        try item.finish(as: "稿 2.md")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("稿.md"), encoding: .utf8), "别人的")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("稿 2.md"), encoding: .utf8), "我的")

        let abandoned = UnfinishedItem(in: folder, device: "甲机", run: "一")
        try FileManager.default.createDirectory(at: abandoned.url, withIntermediateDirectories: true)
        try Data().write(to: abandoned.url.appendingPathComponent("一半"))
        abandoned.discard()
        XCTAssertEqual(names, ["稿 2.md", "稿.md"].sorted())
    }

    /// 上次运行留下的清掉；这次运行里别处正在放的、别的设备同步过来的、用户自己的隐藏文件都不动。
    func testOnlyThisDevicesEarlierRunsAreCleanedUp() throws {
        let earlier = UnfinishedItem(in: folder, device: "甲机", run: "上次")
        try Data().write(to: earlier.url)
        let elsewhere = UnfinishedItem(in: folder, device: "乙机", run: "上次")
        try Data().write(to: elsewhere.url)
        try Data().write(to: folder.appendingPathComponent(".用户的"))
        let running = UnfinishedItem(in: folder, device: "甲机", run: "这次")
        XCTAssertFalse(FileManager.default.fileExists(atPath: earlier.url.path))
        try Data().write(to: running.url)
        _ = UnfinishedItem(in: folder, device: "甲机", run: "这次")
        XCTAssertEqual(Set(names), [elsewhere.url.lastPathComponent, running.url.lastPathComponent, ".用户的"])
    }

    /// 设备的记号存一次就不变。
    func testDeviceMarkIsStable() throws {
        let suite = "UnfinishedItem.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func device() -> Substring { UnfinishedItem(in: folder, defaults: defaults).url.lastPathComponent.split(separator: "-")[2] }
        let first = device()
        XCTAssertEqual(first, device())
        XCTAssertFalse(first.isEmpty)
    }
}
