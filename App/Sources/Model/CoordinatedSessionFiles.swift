// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import CryptoKit
import Foundation
import MarkdownCore

/// 文稿比对读盘时传当前呈现者，避免协调器反过来要求它自己保存。副本一律新建。
struct CoordinatedSessionFiles: SessionFileSystem {
    private let presenter: MarkdownDocument?

    init(presenter: MarkdownDocument? = nil) {
        self.presenter = presenter
    }

    func sameFile(_ lhs: URL, _ rhs: URL) -> Bool { WorkspaceStore.sameFile(lhs, rhs) }
    func isSameOrDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        WorkspaceStore.isSameOrDescendant(candidate, of: ancestor)
    }
    func fileExists(at url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    func modificationDate(at url: URL) -> Date? { MarkdownDocument.contentModificationDate(of: url) }

    func isPlaceholder(at url: URL) -> Bool {
        let fm = FileManager.default
        guard presenter?.cloudDocument == true || fm.isUbiquitousItem(at: url) else { return false }
        if fm.fileExists(atPath: url.path) {
            return ICloudSyncService.diskAvailability(forLogicalURL: url).isMissingLocalContent
        }
        let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: url)
        guard fm.fileExists(atPath: placeholder.path) else { return false }
        let values = try? ICloudSyncService.freshURL(placeholder).resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink != true
    }

    func isParentAccessible(for url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: parent.path)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // 工作区内子目录被删（ENOENT）仍算父目录不可见后的真实删除；外接盘整卷断开由 isWorkspaceInaccessible 拦下。
            return true
        } catch let error as POSIXError where error.code == .ENOENT {
            return true
        } catch {
            return false
        }
    }

    func isCloudUnavailable(at url: URL) -> Bool {
        // 容器级不可用由 SharedAppStore 注入的 isCloudUnavailableForSession 统一判定，避免两处口径分叉。
        false
    }

    func supportsCaseSensitiveNames(at url: URL) -> Bool? {
        WorkspaceStore.volumeSupportsCaseSensitiveNames(at: url)
    }

    func info(at url: URL) async throws -> SessionFileInfo {
        if isPlaceholder(at: url) {
            return SessionFileInfo(modificationDate: modificationDate(at: url), fingerprint: nil, isPlaceholder: true)
        }
        let contents = try await read(at: url, version: false)
        return await Task.detached(priority: .userInitiated) {
            SessionFileInfo(modificationDate: contents.modDate, fingerprint: Data(SHA256.hash(data: contents.data)),
                            isPlaceholder: false)
        }.value
    }

    func read(at url: URL, version: Bool) async throws -> SessionFileContents {
        let presenterBox = SendableBox(presenter)
        let options: NSFileCoordinator.ReadingOptions = version ? [] : .withoutChanges
        return try await Task.detached(priority: .userInitiated) {
            var error: NSError?
            var result: Result<SessionFileContents, Error>?
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(
                readingItemAt: url, options: options, error: &error
            ) { coordinated in
                result = Result {
                    let data = try Data(contentsOf: coordinated)
                    return SessionFileContents(data: data, modDate: MarkdownDocument.contentModificationDate(of: coordinated))
                }
            }
            guard let result else { throw error ?? CocoaError(.fileReadUnknown) as NSError }
            return try result.get()
        }.value
    }

    func writeCopy(_ data: Data, in folder: URL, base: String, ext: String, createDirectory: Bool, guarding targetGuard: ConflictTarget?) async throws -> String {
        let check = targetGuard.flatMap { presenter?.conflictWriteCheck($0) }
        let original = targetGuard?.url
        if let targetGuard, !targetGuard.isCurrent || check == nil { throw CocoaError(.userCancelled) }
        return try await Task.detached(priority: .userInitiated) {
            if createDirectory {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let name = WorkspaceStore.uniqueFileName(in: folder, base: base, ext: ext)
            var error: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(
                writingItemAt: folder.appending(path: name), options: .forReplacing, error: &error
            ) { target in
                result = Result {
                    if let original {
                        guard check?(original) == true,
                              PathIdentity.equalsDiskURL(target.deletingLastPathComponent(), folder, caseSensitive: true)
                        else { throw CocoaError(.userCancelled) }
                    }
                    try data.write(to: target, options: .withoutOverwriting)
                }
            }
            if let error { throw error }
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            try result.get()
            return name
        }.value
    }

    func move(from source: URL, to target: URL) async throws {
        try await WorkspaceStore.coordinatedMoveItem(from: source, to: target)
    }

    func move(from source: URL, to target: URL, isCurrent: @escaping @Sendable () -> Bool) async throws {
        try await WorkspaceStore.coordinatedMoveItem(from: source, to: target, isCurrent: isCurrent)
    }
}
