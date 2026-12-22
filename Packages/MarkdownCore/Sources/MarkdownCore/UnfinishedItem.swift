// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 往用户的文件夹里放一个新项目：先放成同一个文件夹里的隐藏临时名，放齐了再改成正式名字。
/// 中途失败、App 被结束，都不会留下名字和做成了一样的半份；改名不覆盖已有的同名项目。
///
/// 临时名带着这台设备和这次运行的记号。上次运行没放完就被结束的，下次往同一个文件夹里放东西时清掉；
/// 别的设备同步过来的认不出，不动。
public struct UnfinishedItem {
    /// 往这里放。
    public let url: URL

    private static let prefix = ".mdmde-part-"
    private static let deviceKey = "mdmde_unfinishedItemDevice_v1"
    private static let run = String(UUID().uuidString.prefix(8))

    public init(in folder: URL, defaults: UserDefaults = .standard) {
        self.init(in: folder, device: Self.deviceMark(in: defaults), run: Self.run)
    }

    init(in folder: URL, device: String, run: String) {
        let mine = Self.prefix + device + "-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(mine) && !name.hasPrefix(mine + run + "-") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        url = folder.appendingPathComponent(mine + run + "-" + UUID().uuidString.prefix(8))
    }

    /// 放齐了，改成正式名字。已经有同名的就报错，临时的还留着，可以换个名字再试。
    @discardableResult
    public func finish(as name: String) throws -> URL {
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

    /// 没放完就清掉；已经改好名字的不受影响。
    public func discard() {
        try? FileManager.default.removeItem(at: url)
    }

    private static func deviceMark(in defaults: UserDefaults) -> String {
        if let saved = defaults.string(forKey: deviceKey) { return saved }
        let made = String(UUID().uuidString.prefix(8))
        defaults.set(made, forKey: deviceKey)
        return made
    }
}
