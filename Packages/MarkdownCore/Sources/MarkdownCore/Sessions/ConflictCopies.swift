// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 系统冲突版本只交给包地址和设备名。标记、替换和移除系统版本仍用App抓取的原对象。
public struct ConflictCopySource: Sendable {
    public let url: URL
    public let device: String?

    public init(url: URL, device: String?) {
        self.url = url
        self.device = device
    }
}

@available(macOS 14, iOS 17, *)
extension DocumentSessionCore {
    /// 先读齐会被覆盖的各版，按解码后的正文去重。任何一份读不出或写不进，都不能继续解决冲突。
    public func saveConflictBackups(
        for versions: [ConflictCopySource],
        excludingContents winningTexts: Set<String>,
        extraDiskData: Data?,
        extraLocalData: Data? = nil
    ) async -> Bool {
        var seen = winningTexts
        var copies: [(label: String, data: Data)] = []

        func append(_ data: Data, label: String) {
            guard seen.insert(backing.decode(data).text).inserted else { return }
            copies.append((label, data))
        }

        if let extraDiskData { append(extraDiskData, label: "磁盘版本") }
        if let extraLocalData { append(extraLocalData, label: "本机未保存") }
        for version in versions {
            guard let data = await coordinatedReadData(at: version.url) else { return false }
            let device = version.device?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            append(data, label: device.isEmpty ? "冲突版本" : device)
        }
        guard !copies.isEmpty else { return true }

        let folder = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"
        let stamp = FileNameTimestamp.compact(clock.now)
        do {
            for copy in copies {
                let base = BackupFileName.conflictCopy(stem: stem, label: copy.label, stamp: stamp, ext: ext)
                _ = try await files.writeCopy(copy.data, in: folder, base: base, ext: ext, createDirectory: false)
            }
            return true
        } catch {
            return false
        }
    }
}
