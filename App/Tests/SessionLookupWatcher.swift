// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import Observation
@testable import MDMdE

/// 照文稿页（`DocumentTabView`）重新读的做法盯着一个窗口：当前标签页的文稿路径，和按这个路径取到的会话
/// （`WindowModel.documentSession(for:)`）。读的时候用到的被观察属性（标签页、会话池、文件索引、会话自己的状态）
/// 一有变化，等改它的那段代码让出主线程就再读一遍，记下来。文稿页就是在这些时候重新读的：哪一次取不到会话，
/// 那一刻界面上就换成了「找不到文稿」，文稿页闪一下、预览重建（修复重构计划 3E-6 第 3 件）。
/// `PreviewTabTests`、`ExternalDocumentMoveTests` 共用。
@MainActor
final class SessionLookupWatcher {
    struct Sample {
        /// 当前标签页的文稿路径。
        let path: String?
        /// 按这个路径取到的会话；取不到为 nil。
        let found: DocumentSession?
        /// 读的时候被盯着的那个会话打开的文件在哪里。路径还是旧的、文件已经在新地址上，就是迁到新路径之前的那一小段。
        let fileURL: URL
    }

    private let model: WindowModel
    private let session: DocumentSession
    private(set) var samples: [Sample] = []
    private var isFinished = false

    init(_ model: WindowModel, session: DocumentSession) {
        self.model = model
        self.session = session
        record()
        watch()
    }

    private func watch() {
        withObservationTracking {
            if let path = model.currentDocument {
                _ = model.documentSession(for: path)
            }
        } onChange: { [weak self] in
            // 这里是在属性改之前调的，新的值要等这一段同步代码跑完才读得到
            Task { @MainActor in
                guard let self, !self.isFinished else { return }
                self.record()
                self.watch()
            }
        }
    }

    private func record() {
        let path = model.currentDocument
        samples.append(Sample(path: path, found: path.flatMap { model.documentSession(for: $0) }, fileURL: session.fileURL))
    }

    /// 读到的里面，路径还是 `path`、文件已经在 `movedURL` 上的那几次：迁到新路径之前的那一小段。
    func samplesBeforeMigration(from path: String, movedTo movedURL: URL) -> [Sample] {
        let moved = movedURL.standardizedFileURL.path(percentEncoded: false)
        return samples.filter { $0.path == path && $0.fileURL.standardizedFileURL.path(percentEncoded: false) == moved }
    }

    /// 等排着队的那一次读完，再读最后一遍，不再盯着。
    func finish() async {
        for _ in 0..<3 { await Task.yield() }
        record()
        isFinished = true
    }
}
