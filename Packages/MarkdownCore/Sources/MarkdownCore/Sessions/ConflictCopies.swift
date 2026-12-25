// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 排队前捕获。主线程核对会话与正文，协调块用同一地址和呈现者序号复核。
@available(macOS 14, iOS 17, *)
@MainActor
public struct ConflictTarget {
    private let session: DocumentSessionCore
    private let revision: Int
    public let url: URL
    public let event: UInt64

    init(_ session: DocumentSessionCore) {
        self.session = session
        revision = session.mutationRevision
        url = session.fileURL
        event = session.backing.latestPresentedEvent
    }

    public var isCurrent: Bool {
        !session.isClosed && !session.isDetached && !session.isCheckingExternalRemoval
            && session.backing.permitsAccountWrite
            && !session.backing.isWriteLockedPermanently && session.backing.latestPresentedEvent == event
            && session.fileURL == url && session.mutationRevision == revision
    }
}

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
    /// 先读齐会被覆盖的各版，按内容去重（`ConflictContent`）。任何一份读不出或写不进，都不能继续解决冲突。
    public func saveConflictBackups(
        for versions: [ConflictCopySource],
        excludingContents winner: ConflictContent? = nil,
        extraDiskData: Data?,
        extraLocalData: Data? = nil
    ) async -> Bool {
        guard isStillResolvable else { return false }
        let target = conflictTarget ?? ConflictTarget(self)
        var seen = Set([winner].compactMap(\.self))
        var copies: [(label: String, data: Data)] = []

        func append(_ data: Data, label: String) {
            guard seen.insert(ConflictContent(DecodedDocumentText(decoding: data))).inserted else { return }
            copies.append((label, data))
        }

        if let extraDiskData { append(extraDiskData, label: "磁盘版本") }
        if let extraLocalData { append(extraLocalData, label: "本机未保存") }
        for version in versions {
            guard let data = await coordinatedReadData(at: version.url), target.isCurrent else { return false }
            let device = version.device?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            append(data, label: device.isEmpty ? "冲突版本" : device)
        }
        guard !copies.isEmpty else { return true }

        let fileURL = target.url
        let folder = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"
        let stamp = FileNameTimestamp.compact(clock.now)
        do {
            for copy in copies {
                let base = BackupFileName.conflictCopy(stem: stem, label: copy.label, stamp: stamp, ext: ext)
                guard target.isCurrent else { return false }
                _ = try await files.writeCopy(copy.data, in: folder, base: base, ext: ext, createDirectory: false, guarding: target)
                guard target.isCurrent else { return false }
            }
            return true
        } catch {
            return false
        }
    }
}
