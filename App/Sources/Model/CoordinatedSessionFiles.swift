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

    func info(at url: URL) async throws -> SessionFileInfo {
        if ICloudSyncService.diskAvailability(forLogicalURL: url).isMissingLocalContent {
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

    func writeCopy(_ data: Data, in folder: URL, base: String, ext: String, createDirectory: Bool) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            if createDirectory {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let name = WorkspaceStore.uniqueFileName(in: folder, base: base, ext: ext)
            var error: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(
                writingItemAt: folder.appending(path: name), options: .forReplacing, error: &error
            ) { target in
                result = Result { try data.write(to: target, options: .withoutOverwriting) }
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
}
