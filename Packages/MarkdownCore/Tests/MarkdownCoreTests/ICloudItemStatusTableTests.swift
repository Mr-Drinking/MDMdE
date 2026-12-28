// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// iCloud 文件的同步状态表（修复重构计划 3E-3）：磁盘扫到的、实时元数据报的、App 正在下的三样怎么合，
/// 文件夹的汇总是不是每次都跟着重算。App 侧的用例（`ICloudDownloadStateTests`）走不到的几种磁盘状态
/// （本机有旧的一份、上传中、有冲突）只有这里测得到：模拟器里的临时目录不是真的 iCloud 文件。
final class ICloudItemStatusTableTests: XCTestCase {
    private let folder: WorkspacePath = "iCloud://随笔"
    private let archive: WorkspacePath = "iCloud://随笔/归档"

    private let missing = ICloudItemAvailability(syncStatus: .notDownloaded, isMissingLocalContent: true, canRequestDownload: true)
    private let outdated = ICloudItemAvailability(syncStatus: .outdated, isMissingLocalContent: false, canRequestDownload: true)
    private let uploading = ICloudItemAvailability(syncStatus: .uploading, isMissingLocalContent: false, canRequestDownload: false)
    private let conflicted = ICloudItemAvailability(syncStatus: .hasConflict, isMissingLocalContent: false, canRequestDownload: false)
    private let failedButReadable = ICloudItemAvailability(syncStatus: .error, isMissingLocalContent: false, canRequestDownload: true)
    private let failedAndMissing = ICloudItemAvailability(syncStatus: .error, isMissingLocalContent: true, canRequestDownload: true)

    private func downloading(_ progress: Double? = nil) -> ICloudItemAvailability {
        ICloudItemAvailability(
            syncStatus: .downloading, isMissingLocalContent: true, canRequestDownload: false, downloadProgress: progress
        )
    }

    private func folderSummary(_ status: ICloudItemSyncStatus, canDownload: Bool) -> ICloudItemAvailability {
        ICloudItemAvailability(syncStatus: status, isMissingLocalContent: false, canRequestDownload: canDownload)
    }

    /// 元数据的键：规范化的磁盘路径。这里随便给一个和逻辑路径一一对应的。
    private func key(_ path: WorkspacePath) -> String {
        "/容器/Documents/" + path.inner
    }

    private func placeholderURL(_ path: WorkspacePath) -> URL {
        ICloudPlaceholder.placeholderURL(forRealURL: URL(fileURLWithPath: key(path)))
    }

    /// 一张表：`files` 都在索引里，`placeholders` 是其中还是占位文件的，`onDisk` 是磁盘属性给出的状态。
    /// iCloud 容器里的文件都有元数据的键，别处的没有。
    private func makeTable(
        files: [WorkspacePath],
        placeholders: [WorkspacePath] = [],
        onDisk: [WorkspacePath: ICloudItemAvailability] = [:]
    ) -> ICloudItemStatusTable {
        var table = ICloudItemStatusTable()
        scan(&table, files: files, placeholders: placeholders, onDisk: onDisk)
        return table
    }

    private func scan(
        _ table: inout ICloudItemStatusTable,
        files: [WorkspacePath],
        placeholders: [WorkspacePath] = [],
        onDisk: [WorkspacePath: ICloudItemAvailability] = [:]
    ) {
        var diskAvailability = onDisk
        for path in placeholders where diskAvailability[path] == nil {
            diskAvailability[path] = missing
        }
        table.replaceScanResults(
            files: Set(files),
            placeholderURLs: Dictionary(uniqueKeysWithValues: placeholders.map { ($0, placeholderURL($0)) }),
            diskAvailability: diskAvailability,
            metadataKeys: Dictionary(
                uniqueKeysWithValues: files.filter(\.isInICloud).map { ($0, key($0)) }
            )
        )
    }

    /// 每个文件夹的汇总都等于它下面所有文件现在的状态合起来。
    private func assertSummaryMatchesFiles(
        _ table: ICloudItemStatusTable, files: [WorkspacePath], _ note: String = "", file: StaticString = #filePath, line: UInt = #line
    ) {
        var folders: Set<WorkspacePath> = []
        for path in files {
            folders.formUnion(path.ancestors)
        }
        for folder in folders.sorted() {
            let descendants = files.filter { $0.isDescendant(of: folder) }.map { table.fileAvailability(for: $0) }
            let expected = folderSummary(
                descendants.map(\.syncStatus).reduce(.current, ICloudItemSyncStatus.merged),
                canDownload: descendants.contains {
                    ($0.canRequestDownload || $0.isMissingLocalContent) && $0.syncStatus != .downloading
                }
            )
            XCTAssertEqual(table.folderAvailability(for: folder), expected, "“\(folder)”的汇总 \(note)", file: file, line: line)
        }
    }

    // MARK: - 扫描

    func testEmptyTableSaysEverythingIsLocalAndCurrent() {
        let table = ICloudItemStatusTable()
        XCTAssertEqual(table.fileAvailability(for: "笔记/甲.md"), .localCurrent)
        XCTAssertEqual(table.folderAvailability(for: "笔记"), folderSummary(.current, canDownload: false))
        XCTAssertNil(table.placeholderURL(for: "笔记/甲.md"))
    }

    func testScanGivesFileStatusAndSummaryForEveryAncestor() {
        let files: [WorkspacePath] = [
            "\(folder)/甲.md", "\(archive)/乙.md", "\(archive)/丙.md", "iCloud://别处/丁.md", "笔记/戊.md", "iCloud://散.md",
        ]
        // 「已经不在索引里」的那一条是上一轮留下的记录，这一轮的索引里没有这个文件
        let table = makeTable(
            files: files,
            placeholders: ["\(archive)/乙.md", "iCloud://散.md"],
            onDisk: ["\(folder)/已经不在索引里.md": failedAndMissing]
        )

        XCTAssertEqual(table.fileAvailability(for: "\(archive)/乙.md"), missing)
        XCTAssertEqual(table.placeholderURL(for: "\(archive)/乙.md")?.lastPathComponent, ".乙.md.icloud")
        XCTAssertEqual(table.fileAvailability(for: "\(archive)/丙.md"), .localCurrent)
        XCTAssertNil(table.placeholderURL(for: "\(archive)/丙.md"))
        XCTAssertEqual(table.fileAvailability(for: "笔记/戊.md"), .localCurrent)

        // 未下载的文件算到它上面每一级文件夹头上
        XCTAssertEqual(table.folderAvailability(for: archive), folderSummary(.notDownloaded, canDownload: true))
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.notDownloaded, canDownload: true))
        XCTAssertEqual(table.folderAvailability(for: "iCloud://别处"), folderSummary(.current, canDownload: false))
        XCTAssertEqual(table.folderAvailability(for: "笔记"), folderSummary(.current, canDownload: false))
        assertSummaryMatchesFiles(table, files: files)
    }

    func testSummaryShowsTheMostUrgentStatusAndWhetherAnythingCanBeDownloaded() {
        let files: [WorkspacePath] = (1...5).map { "\(folder)/\($0).md" }
        var table = makeTable(files: files, onDisk: [files[0]: uploading])
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.uploading, canDownload: false))

        scan(&table, files: files, onDisk: [files[0]: uploading, files[1]: outdated])
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.outdated, canDownload: true))

        scan(&table, files: files, placeholders: [files[2]], onDisk: [files[0]: uploading, files[1]: outdated])
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.notDownloaded, canDownload: true))

        scan(&table, files: files, placeholders: [files[2]], onDisk: [files[3]: failedButReadable])
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.error, canDownload: true))

        scan(&table, files: files, onDisk: [files[3]: failedButReadable, files[4]: conflicted])
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.hasConflict, canDownload: true))

        // 新的一次扫描整份换掉旧的
        scan(&table, files: files)
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.current, canDownload: false))
        XCTAssertEqual(table.fileAvailability(for: files[3]), .localCurrent)
    }

    // MARK: - 实时元数据

    func testLiveMetadataMergesWithDiskAndFeedsTheSummary() {
        let path: WorkspacePath = "\(folder)/甲.md"
        let local: WorkspacePath = "笔记/甲.md"
        let files = [path, "\(folder)/乙.md", local]
        var table = makeTable(files: files)

        // 磁盘上看着齐全（系统的免数据文件），元数据说正在下、下了四成
        table.replaceMetadata([key(path): downloading(0.4), "/不相干的键": failedAndMissing])
        XCTAssertEqual(table.fileAvailability(for: path), downloading(0.4))
        XCTAssertEqual(
            table.folderAvailability(for: folder), folderSummary(.downloading, canDownload: false), "系统正在下的不算可以立即下载"
        )
        XCTAssertEqual(table.fileAvailability(for: "\(folder)/乙.md"), .localCurrent)
        XCTAssertEqual(table.fileAvailability(for: local), .localCurrent)
        assertSummaryMatchesFiles(table, files: files)

        table.replaceMetadata([key(path): failedAndMissing])
        XCTAssertEqual(table.fileAvailability(for: path), failedAndMissing)
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.error, canDownload: true))

        // 没有元数据键的文件（不在 iCloud 容器里）不看元数据，哪怕键凑巧对得上
        table.replaceMetadata([key(local): failedAndMissing])
        XCTAssertEqual(table.fileAvailability(for: local), .localCurrent)
        XCTAssertEqual(table.folderAvailability(for: "笔记"), folderSummary(.current, canDownload: false))
        XCTAssertEqual(table.fileAvailability(for: path), .localCurrent, "元数据是整份换上的")
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.current, canDownload: false))
    }

    func testLiveMetadataSayingCurrentClearsStaleDiskRecords() {
        let stale: [WorkspacePath] = ["上传中", "云端有更新", "出错"].map { "\(folder)/\($0).md" }
        let kept: [WorkspacePath] = ["缺内容", "有冲突", "元数据说缺内容"].map { "\(folder)/\($0).md" }
        let files = stale + kept
        var table = makeTable(files: files, onDisk: [
            stale[0]: uploading, stale[1]: outdated, stale[2]: failedButReadable,
            kept[0]: failedAndMissing, kept[1]: conflicted, kept[2]: outdated,
        ])
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.hasConflict, canDownload: true))

        var live = Dictionary(uniqueKeysWithValues: files.map { (key($0), ICloudItemAvailability.localCurrent) })
        live[key(kept[2])] = ICloudItemAvailability(syncStatus: .current, isMissingLocalContent: true, canRequestDownload: true)
        table.replaceMetadata(live)

        for path in stale {
            XCTAssertEqual(table.fileAvailability(for: path), .localCurrent, path.address)
        }
        XCTAssertEqual(table.fileAvailability(for: kept[0]), failedAndMissing, "磁盘上缺内容的记录不清")
        XCTAssertEqual(table.fileAvailability(for: kept[1]), conflicted, "有冲突的记录不清")
        XCTAssertEqual(table.fileAvailability(for: kept[2]).syncStatus, .outdated, "元数据自己说缺内容的不算数")
        assertSummaryMatchesFiles(table, files: files)

        // 清掉的是磁盘那边的记录本身，不是被元数据盖住：元数据没了以后也不回来
        table.removeAllMetadata()
        for path in stale {
            XCTAssertEqual(table.fileAvailability(for: path), .localCurrent, path.address)
        }
        XCTAssertEqual(table.fileAvailability(for: kept[2]), outdated)
        assertSummaryMatchesFiles(table, files: files)
    }

    func testRemovingAllMetadataRecomputesTheSummary() {
        let path: WorkspacePath = "\(folder)/甲.md"
        var table = makeTable(files: [path])
        table.replaceMetadata([key(path): failedAndMissing])
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.error, canDownload: true))

        table.removeAllMetadata()
        XCTAssertEqual(table.fileAvailability(for: path), .localCurrent)
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.current, canDownload: false))
    }

    // MARK: - App 发起的下载

    func testSuccessfulDownloadOfAPlaceholder() {
        let path: WorkspacePath = "\(archive)/甲.md"
        let other: WorkspacePath = "\(archive)/乙.md"
        let files = [path, other]
        var table = makeTable(files: files, placeholders: files)

        table.downloadDidStart(at: path)
        XCTAssertEqual(
            table.fileAvailability(for: path),
            ICloudItemAvailability(syncStatus: .downloading, isMissingLocalContent: true, canRequestDownload: false)
        )
        // 乙还没下，文件夹仍然可以「立即下载」；徽标是更要紧的下载中
        XCTAssertEqual(table.folderAvailability(for: archive), folderSummary(.downloading, canDownload: true))
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.downloading, canDownload: true))
        assertSummaryMatchesFiles(table, files: files)

        // 下载途中元数据报了进度，也可能还留着上一次的出错：都按下载中算，进度带上
        table.replaceMetadata([key(path): downloading(0.7)])
        XCTAssertEqual(table.fileAvailability(for: path), downloading(0.7))
        table.replaceMetadata([key(path): failedAndMissing])
        XCTAssertEqual(table.fileAvailability(for: path).syncStatus, .downloading)
        XCTAssertFalse(table.fileAvailability(for: path).canRequestDownload)
        assertSummaryMatchesFiles(table, files: files)

        // 下好了：占位的记录、元数据里的旧状态马上取下，但撤下之前仍算下载中
        table.downloadDidSucceed(at: path)
        XCTAssertNil(table.placeholderURL(for: path))
        XCTAssertEqual(
            table.fileAvailability(for: path),
            ICloudItemAvailability(syncStatus: .downloading, isMissingLocalContent: false, canRequestDownload: false)
        )
        XCTAssertEqual(table.folderAvailability(for: archive), folderSummary(.downloading, canDownload: true))
        assertSummaryMatchesFiles(table, files: files)

        table.downloadDidEnd(at: path)
        XCTAssertEqual(table.fileAvailability(for: path), .localCurrent)
        XCTAssertEqual(table.folderAvailability(for: archive), folderSummary(.notDownloaded, canDownload: true), "乙还没下")
        XCTAssertNotNil(table.placeholderURL(for: other), "别的文件的记录不动")
        assertSummaryMatchesFiles(table, files: files)
    }

    func testDownloadInProgressSurvivesARescan() {
        let path: WorkspacePath = "\(folder)/甲.md"
        var table = makeTable(files: [path], placeholders: [path])
        table.downloadDidStart(at: path)

        // 下载途中别的操作带起一次扫描：占位文件还在，这一篇仍然算下载中
        scan(&table, files: [path], placeholders: [path])
        XCTAssertEqual(table.fileAvailability(for: path).syncStatus, .downloading)
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.downloading, canDownload: false))

        // 成功以后、撤下以前的那一次扫描（真文件已经在了）
        table.downloadDidSucceed(at: path)
        scan(&table, files: [path])
        XCTAssertEqual(table.fileAvailability(for: path).syncStatus, .downloading)
        table.downloadDidEnd(at: path)
        XCTAssertEqual(table.fileAvailability(for: path), .localCurrent)
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.current, canDownload: false))
    }

    func testSuccessOverridesOnlyTheKindsOfLiveMetadataADownloadMakesStale() {
        let becomesCurrent: [ICloudItemAvailability] = [missing, downloading(0.2), failedAndMissing, failedButReadable, outdated]
        let stays: [ICloudItemAvailability] = [uploading, conflicted]
        for live in becomesCurrent + stays {
            let path: WorkspacePath = "\(folder)/甲.md"
            let other: WorkspacePath = "\(folder)/乙.md"
            var table = makeTable(files: [path, other])
            table.replaceMetadata([key(path): live, key(other): live])
            table.downloadDidStart(at: path)
            table.downloadDidSucceed(at: path)
            table.downloadDidEnd(at: path)

            if stays.contains(live) {
                XCTAssertEqual(table.fileAvailability(for: path), live, "\(live.syncStatus) 不是下载能解决的，留着")
            } else {
                XCTAssertEqual(table.fileAvailability(for: path), .localCurrent, "\(live.syncStatus) 下完就过时了")
            }
            XCTAssertEqual(table.fileAvailability(for: other), live, "别的文件的元数据不动")
            assertSummaryMatchesFiles(table, files: [path, other], "\(live.syncStatus)")
        }
    }

    func testFailedDownloadOfAPlaceholderDoesNotTouchTheDisk() {
        let path: WorkspacePath = "\(folder)/甲.md"
        for wasCancelled in [false, true] {
            var table = makeTable(files: [path], placeholders: [path])
            table.downloadDidStart(at: path)
            table.downloadDidFail(at: path, wasCancelled: wasCancelled) {
                XCTFail("表里记着它是占位文件，本机就没有内容，不用去磁盘上查")
                return .localCurrent
            }
            XCTAssertEqual(table.fileAvailability(for: path).syncStatus, .downloading, "撤下之前仍算下载中")
            table.downloadDidEnd(at: path)

            // 出错的记出错；取消的回到未下载。都缺内容，都可以再下
            XCTAssertEqual(table.fileAvailability(for: path), wasCancelled ? missing : failedAndMissing)
            XCTAssertNotNil(table.placeholderURL(for: path))
            XCTAssertEqual(
                table.folderAvailability(for: folder), folderSummary(wasCancelled ? .notDownloaded : .error, canDownload: true)
            )
        }
    }

    func testFailedDownloadWithoutAPlaceholderGoesByWhatIsOnDisk() {
        let path: WorkspacePath = "\(folder)/甲.md"
        let noLongerDownloadable = ICloudItemAvailability(syncStatus: .current, isMissingLocalContent: false, canRequestDownload: false)
        let cases: [(onDisk: ICloudItemAvailability?, wasCancelled: Bool, expected: ICloudItemAvailability)] = [
            // 出错：不管本机有没有旧的一份，都记出错、可以重试；缺不缺内容照磁盘上的
            (.localCurrent, false, failedButReadable),
            (outdated, false, failedButReadable),
            (missing, false, failedAndMissing),
            (nil, false, failedAndMissing),
            // 取消：回到下载以前的样子
            (.localCurrent, true, noLongerDownloadable),
            (outdated, true, outdated),
            (uploading, true, noLongerDownloadable),
            (missing, true, missing),
            (downloading(0.5), true, missing),
            (nil, true, missing),
        ]
        for (onDisk, wasCancelled, expected) in cases {
            var table = makeTable(files: [path])
            table.downloadDidStart(at: path)
            var lookups = 0
            table.downloadDidFail(at: path, wasCancelled: wasCancelled) {
                lookups += 1
                return onDisk
            }
            table.downloadDidEnd(at: path)
            let note = "磁盘上 \(onDisk.map { "\($0.syncStatus)" } ?? "查不到")，\(wasCancelled ? "取消" : "出错")"
            XCTAssertEqual(lookups, 1, note)
            XCTAssertEqual(table.fileAvailability(for: path), expected, note)
            assertSummaryMatchesFiles(table, files: [path], note)
        }
    }

    func testFailureRecordIsMergedWithLiveMetadataAndReplacedByTheNextScan() {
        let path: WorkspacePath = "\(folder)/甲.md"
        var table = makeTable(files: [path])
        table.replaceMetadata([key(path): outdated])
        table.downloadDidStart(at: path)
        table.downloadDidFail(at: path, wasCancelled: true) { .localCurrent }
        table.downloadDidEnd(at: path)
        // 取消以后磁盘那边记的是「已是最新」，元数据仍然说云端有更新：合起来还是可以再下
        XCTAssertEqual(table.fileAvailability(for: path), outdated)
        XCTAssertEqual(table.folderAvailability(for: folder), folderSummary(.outdated, canDownload: true))

        table.downloadDidStart(at: path)
        table.downloadDidFail(at: path, wasCancelled: false) { .localCurrent }
        table.downloadDidEnd(at: path)
        XCTAssertEqual(table.fileAvailability(for: path), failedButReadable)

        // 出错的记录只留到下一次扫描
        scan(&table, files: [path])
        XCTAssertEqual(table.fileAvailability(for: path), outdated)
    }

    // MARK: - 汇总总是跟着重算

    /// 不管按什么顺序改（包括没开始就报成功这类乱序的调用），每改一步汇总都等于各个文件的状态合起来。
    func testSummaryMatchesFilesAfterAnySequenceOfChanges() {
        let files: [WorkspacePath] = [
            "\(folder)/甲.md", "\(folder)/乙.md", "\(archive)/丙.md", "\(archive)/丁.md", "\(archive)/旧/戊.md",
            "iCloud://别处/己.md", "iCloud://散.md", "笔记/庚.md",
        ]
        let choices: [ICloudItemAvailability] = [
            .localCurrent, missing, outdated, uploading, conflicted, failedButReadable, failedAndMissing, downloading(0.5),
        ]
        var random = Lehmer(seed: 20_261_216)
        // 汇总只算索引里有的文件，所以先扫一次；后面每次扫描换的是占位和磁盘状态，文件还是这些
        var table = makeTable(files: files)

        for step in 0..<3_000 {
            let path = files[random.next(below: files.count)]
            let operation = random.next(below: 7)
            switch operation {
            case 0:
                var placeholders: [WorkspacePath] = []
                var onDisk: [WorkspacePath: ICloudItemAvailability] = ["\(folder)/不在索引里.md": failedAndMissing]
                for candidate in files where candidate.isInICloud {
                    switch random.next(below: 4) {
                    case 0: placeholders.append(candidate)
                    case 1: onDisk[candidate] = choices[1 + random.next(below: choices.count - 1)]
                    default: break
                    }
                }
                scan(&table, files: files, placeholders: placeholders, onDisk: onDisk)
            case 1:
                var live: [String: ICloudItemAvailability] = [:]
                for candidate in files where random.next(below: 2) == 0 {
                    live[key(candidate)] = choices[random.next(below: choices.count)]
                }
                table.replaceMetadata(live)
            case 2:
                table.removeAllMetadata()
            case 3:
                table.downloadDidStart(at: path)
            case 4:
                table.downloadDidSucceed(at: path)
            case 5:
                let onDisk: ICloudItemAvailability? = random.next(below: 5) == 0 ? nil : choices[random.next(below: choices.count)]
                table.downloadDidFail(at: path, wasCancelled: random.next(below: 2) == 0) { onDisk }
            default:
                table.downloadDidEnd(at: path)
            }
            assertSummaryMatchesFiles(table, files: files, "第 \(step) 步，操作 \(operation)，\(path)")
        }
    }
}

/// 固定种子的伪随机数（Lehmer），每次跑出来的顺序一样，失败了能照着步数重现。
private struct Lehmer {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed % 2_147_483_647
        if state == 0 { state = 1 }
    }

    mutating func next(below bound: Int) -> Int {
        state = state * 48_271 % 2_147_483_647
        return Int(state % UInt64(bound))
    }
}
