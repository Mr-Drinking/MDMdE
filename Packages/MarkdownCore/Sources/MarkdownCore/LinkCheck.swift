// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 磁盘上有没有。
public enum DiskPresence: Equatable, Sendable {
    case present
    /// 确实没有。
    case absent
    /// 读不出，或者连根文件夹都不在了：不知道有没有。
    case unknown
}

/// 断链检查：一篇文稿里，哪些链接指向的文件、标题确实没有。
///
/// 只报确实没有的。索引没齐、目标够不着、没下载或者读不出的，都是不知道，另外数出来，不当成断链。
@available(macOS 14, iOS 17, *)
public enum LinkCheck {
    public struct BrokenLink: Equatable, Sendable {
        /// 链接指着哪儿。
        public enum Target: Equatable, Sendable {
            /// 一个文件、文件夹，照链接里写的。指向本篇标题的是本篇。
            case path(ShownPath)
            /// 设置里的一级，`Settings://` 后面写的。
            case setting(String)
        }

        public enum Reason: Equatable, Sendable {
            /// 没有这个文件。iCloud 里的也可能只是还没同步到这台设备，App 分不出来，界面上要这样说。
            case noFile
            /// 只差大小写，后面是真名。GitHub 和 iPhone 上都分大小写，这样写打不开。
            case wrongCase(actual: ShownPath)
            /// 文件在，里面没有这个标题。
            case noAnchor(String)
            /// 设置里没有这一级。
            case noSetting
            /// 「附件」里有几个文件夹都叫这个名字，后面是各自该怎么写。
            case ambiguousSetting([String])
            /// 图片、音视频写了斟酌自己的地址：预览只读得到所在根文件夹里的，这样写显示不出。
            case fullAddressInMedia
            /// 斟酌自己的地址写得不对，后面是该怎么写（照抄就是一个好链接）：开头写错了，设置各级的名字只差大小写。
            case misspelled(correct: String)
        }

        public let link: LinkAnalysis.Link
        /// 正文里原样的写法（`LinkAnalysis.Link.source(in:)`）。
        public let source: String
        public let target: Target
        public let reason: Reason

        public init(link: LinkAnalysis.Link, source: String, target: Target, reason: Reason) {
            self.link = link
            self.source = source
            self.target = target
            self.reason = reason
        }
    }

    public struct Report: Equatable, Sendable {
        /// 按在正文里的先后排。
        public var broken: [BrokenLink] = []
        /// 不知道有没有的有几处。
        public var unchecked = 0
    }

    /// - Parameters:
    ///   - text: 算出 `analysis` 的那份正文。
    ///   - documentPath: 这篇文稿在哪。
    ///   - files: 索引里的全部文件。
    ///   - folders: 索引里的全部文件夹。
    ///   - names: 外部文件夹各叫什么。
    ///   - settings: 设置现在有哪些级。
    ///   - presence: 索引里没有的这些路径，磁盘上有没有。没交回的当作不知道。
    ///   - analyses: 这些文稿里有哪些锚点。没下载、读不出的不交回。
    public static func report(
        on analysis: LinkAnalysis, of text: String, at documentPath: WorkspacePath, files: Set<WorkspacePath>, folders: Set<WorkspacePath>,
        names: ExternalFolderNames, settings: SettingsMap,
        presence: @Sendable (Set<WorkspacePath>) async -> [WorkspacePath: DiskPresence],
        analyses: @Sendable (Set<WorkspacePath>) async -> [WorkspacePath: LinkAnalysis]
    ) async -> Report {
        var report = Report()
        let content = text as NSString, shownDocument = names.shown(documentPath)
        func add(_ link: LinkAnalysis.Link, _ target: BrokenLink.Target, _ reason: BrokenLink.Reason) {
            report.broken.append(.init(link: link, source: link.source(in: content), target: target, reason: reason))
        }
        var misspelled: [(link: LinkAnalysis.Link, corrected: String)] = []
        var unlisted: [(link: LinkAnalysis.Link, written: [ShownPath], fragment: String?)] = []
        var anchored: [(link: LinkAnalysis.Link, file: WorkspacePath, fragment: String)] = []
        /// 文件在。还要看它的正文才知道跳不跳得到时，交回 `#` 后面那一段。
        func heading(_ fragment: String?, in file: WorkspacePath, for link: LinkAnalysis.Link) -> String? {
            fragment.flatMap { link.kind == .link && file.isMarkdown && LinkAnalysis.lineWithoutAnchor($0) == nil ? $0 : nil }
        }

        for link in analysis.links {
            if link.kind == .media, AddressInput.isAppAddress(link.href) {
                add(link, .path(shownDocument), .fullAddressInMedia)
                continue
            }
            switch LinkDestination(href: link.href, in: shownDocument, isMedia: link.kind == .media) {
            case .external, .section: break
            case .unreachable: report.unchecked += 1
            case .misspelled(let corrected): misspelled.append((link, corrected))
            case .settings(let path):
                switch settings.match(path) {
                case .exact: break
                case .caseMismatch(let place): add(link, .setting(path), .misspelled(correct: LinkAddress.encoded(settings.path(to: place))))
                case .ambiguous(let places): add(link, .setting(path), .ambiguousSetting(places.map(settings.title(of:))))
                case .missing: add(link, .setting(path), .noSetting)
                case .unknown: report.unchecked += 1
                }
            case .here(let fragment): anchored.append((link, documentPath, fragment))
            case .path(let path, let fragment):
                let written = LocalLinkMatch.names(writtenAs: path, in: link.href, isMedia: link.kind == .media)
                switch LocalLinkMatch.listed(written, writtenAs: link.href, files: files, folders: folders, names: names) {
                case .file(let file): if let fragment = heading(fragment, in: file, for: link) { anchored.append((link, file, fragment)) }
                case .folder: break
                case nil: unlisted.append((link, written, fragment))
                }
            }
        }

        if !misspelled.isEmpty {
            let corrections = LinkDestination.corrections(
                of: Set(misspelled.map(\.corrected)), files: files, folders: folders, names: names, settings: settings
            )
            for (link, corrected) in misspelled { add(link, .path(shownDocument), .misspelled(correct: corrections[corrected] ?? corrected)) }
        }

        if !unlisted.isEmpty {
            // 外部文件夹的名字只差大小写的，到真的那个里去看
            let places = Dictionary(uniqueKeysWithValues: Set(unlisted.flatMap(\.written)).compactMap { written in
                names.path(closestTo: written).map { (written, $0) }
            })
            let onDisk = await presence(Set(places.values))
            /// 照写的那样有没有。文件夹的名字写错了大小写的，里面有也不算有；没有列着这个文件夹的不知道。
            func known(_ written: ShownPath) -> DiskPresence? {
                let found = places[written].flatMap { onDisk[$0] }
                return found == .present && names.path(of: written) == nil ? .absent : found
            }
            let absent = unlisted.filter { $0.written.allSatisfy { known($0) == .absent } }
            let actualFiles = LocalLinkMatch.caseVariants(of: Set(absent.flatMap(\.written)), in: files, names: names)
            let actualFolders = LocalLinkMatch.caseVariants(of: Set(absent.map { $0.written[0] }), in: folders, names: names)
            for (link, written, fragment) in unlisted {
                if let file = written.first(where: { known($0) == .present }).flatMap(names.path(of:)) {
                    // 不在索引里的不去读，里面有没有这个标题不知道
                    if heading(fragment, in: file, for: link) != nil { report.unchecked += 1 }
                } else if written.allSatisfy({ known($0) == .absent }) {
                    let variant = LocalLinkMatch.caseVariant(of: written, writtenAs: link.href, files: actualFiles, folders: actualFolders)
                    add(link, .path(written[0]), variant.map { .wrongCase(actual: names.shown($0)) } ?? .noFile)
                } else {
                    report.unchecked += 1
                }
            }
        }

        if !anchored.isEmpty {
            var known = await analyses(Set(anchored.map(\.file)).subtracting([documentPath]))
            known[documentPath] = analysis
            for (link, file, fragment) in anchored {
                guard let target = known[file] else {
                    report.unchecked += 1
                    continue
                }
                guard !target.reaches(fragment) else { continue }
                add(link, .path(names.shown(file)), .noAnchor(fragment.removingPercentEncoding ?? fragment))
            }
        }

        report.broken.sort { $0.link.start < $1.link.start }
        return report
    }
}
