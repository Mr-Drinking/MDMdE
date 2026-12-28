// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 用户取消一笔文件操作，它先前要关的文稿怎么样了（`SessionPool.withClosedDocuments`）。
@available(macOS 15, iOS 18, *)
extension SessionTimingTests {
    /// 发起一笔要先关稿的操作，记下做没做、怎么收场的。
    @MainActor
    private final class Attempt {
        let operation = FileOperation()
        private(set) var didRun = false, isOver = false
        private(set) var failure: (any Error)?
        private(set) var task: Task<Void, Never>?

        init(_ pool: SessionPool<DocumentSessionCore>, _ paths: [WorkspacePath], _ body: @escaping @MainActor () async -> Void = {}) {
            task = operation.start { [self] in
                do {
                    try await pool.withClosedDocuments(at: paths) {
                        didRun = true
                        await body()
                    }
                } catch { failure = error }
                isOver = true
            }
        }
    }

    private func wait(until condition: () -> Bool) async { for _ in 0..<400 where !condition() { await Task.yield() } }

    /// 关稿时存盘停在协调上，这时取消：当场就能接着写，也不再占着。马上又有别的操作，照常排得上，字都存得进去。
    func testStoppingReturnsThePageWhileItsSaveIsStuck() async throws {
        let w = World()
        let doc = try await w.open("改名")
        doc.applyExternalBatchReplacement("没存的字\n")
        w.files.holdCoordination()
        let attempt = Attempt(w.pool, [doc.logicalPath])
        await wait { w.files.heldCount == 1 }
        XCTAssertFalse(doc.canEdit)
        XCTAssertTrue(w.pool.isBusy(doc.logicalPath))

        XCTAssertTrue(attempt.operation.cancel())
        XCTAssertTrue(doc.canEdit, "还锁着")
        XCTAssertFalse(w.pool.isBusy(doc.logicalPath), "还占着")
        XCTAssertTrue(w.pool.existingSession(for: doc.logicalPath) === doc)
        XCTAssertTrue(doc.isSaving, "存盘还在等，照实显示")
        doc.applyExternalBatchReplacement("接着写\n")
        // 不等它回来，别的操作照常排得上
        let next = Attempt(w.pool, [doc.logicalPath])
        w.files.releaseCoordination()
        await attempt.task?.value
        await next.task?.value
        XCTAssertFalse(attempt.didRun)
        XCTAssertTrue(attempt.failure is CancellationError, "\(String(describing: attempt.failure))")
        XCTAssertTrue(next.didRun)
        XCTAssertNil(next.failure)
        XCTAssertEqual(w.files.text(at: doc.fileURL), "接着写\n")
    }

    /// 同上，取消以后没有别的操作：文稿一直开着，那次存盘回来也不往下关，字由自动保存存进去。
    func testStoppedClosingLeavesTheDocumentOpen() async throws {
        let w = World()
        let doc = try await w.open("开着")
        doc.applyExternalBatchReplacement("没存的字\n")
        w.files.holdCoordination()
        let attempt = Attempt(w.pool, [doc.logicalPath])
        await wait { w.files.heldCount == 1 }
        XCTAssertTrue(attempt.operation.cancel())
        doc.applyExternalBatchReplacement("接着写\n")
        w.files.releaseCoordination()
        await attempt.task?.value
        XCTAssertFalse(doc.isClosed)
        XCTAssertTrue(doc.canEdit)
        await w.files.clock.advance(by: 2100)
        XCTAssertEqual(w.files.text(at: doc.fileURL), "接着写\n")
        XCTAssertFalse(doc.hasExternalConflict)
        let closed = await doc.closeDocument()
        XCTAssertTrue(closed)
    }

    /// 前面已经有一次存盘停着，操作还排在后面：取消马上返回，页面一直没锁过。
    func testStoppingBehindAStuckSaveReturnsAtOnce() async throws {
        let w = World()
        let doc = try await w.open("排队")
        doc.applyExternalBatchReplacement("没存的字\n")
        w.files.holdCoordination()
        let saving = Task { await doc.flushSaveIfNeeded() }
        await wait { w.files.heldCount == 1 }
        let attempt = Attempt(w.pool, [doc.logicalPath])
        await wait { w.pool.isBusy(doc.logicalPath) }
        XCTAssertTrue(doc.canEdit)
        XCTAssertTrue(attempt.operation.cancel())
        await wait { attempt.isOver }
        XCTAssertTrue(attempt.isOver, "还在等前面那次存盘")
        XCTAssertTrue(attempt.failure is CancellationError)
        XCTAssertTrue(doc.canEdit)
        w.files.releaseCoordination()
        let saved = await saving.value
        XCTAssertTrue(saved)
    }

    /// 文稿都关好了，操作自己停着（列目录之类停不下来的）：取消当场不再占着，页面能重新打开；它晚些回来，不算做成。
    func testStoppingLetsPagesReopenBeforeTheOperationReturns() async throws {
        let w = World()
        let first = try await w.open("夹/甲"), second = try await w.open("夹/乙")
        var resume: CheckedContinuation<Void, Never>?
        let attempt = Attempt(w.pool, ["夹"]) { await withCheckedContinuation { resume = $0 } }
        await wait { resume != nil }
        XCTAssertTrue(first.isClosed && second.isClosed)
        XCTAssertTrue(w.pool.isBusy(first.logicalPath))
        XCTAssertTrue(attempt.operation.cancel())
        XCTAssertFalse(w.pool.isBusy(first.logicalPath))
        let again = try await w.open("夹/甲")
        XCTAssertFalse(again === first)
        XCTAssertTrue(again.canEdit)
        resume?.resume()
        await attempt.task?.value
        XCTAssertFalse(again.isClosed)
        XCTAssertTrue(again.canEdit)
    }

    /// 还没轮到关稿就停住了的，文稿一篇都不关；没有要关的，也不接着做（移除文件夹不经文件协调，只能在这里拦下）。
    func testOperationStoppedBeforeClosingDoesNothing() async throws {
        for path: WorkspacePath in ["没轮到.md", "没有开着的.md"] {
            let w = World()
            let doc = try await w.open("没轮到")
            let operation = FileOperation()
            var resume: CheckedContinuation<Void, Never>?, failure: (any Error)?
            let task = operation.start {
                await withCheckedContinuation { resume = $0 }
                do { try await w.pool.withClosedDocuments(at: [path]) { XCTFail("还是做了") } } catch { failure = error }
            }
            await wait { resume != nil }
            XCTAssertTrue(operation.cancel())
            resume?.resume()
            await task.value
            XCTAssertTrue(failure is CancellationError, path.address)
            XCTAssertFalse(doc.isClosed)
            XCTAssertTrue(doc.canEdit)
        }
    }
}
