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
        public enum Reason: Equatable, Sendable {
            /// 没有这个文件。iCloud 里的（`target` 带着 `iCloud:`）也可能只是还没同步到这台设备，App 分不出来，界面上要这样说。
            case noFile
            /// 只差大小写，后面是真名。GitHub 和 iPhone 上都分大小写，这样写打不开。
            case wrongCase(actual: String)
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
        /// 链接写的那个路径（逻辑路径）；指向本篇标题的是本篇，指向设置的是 `Settings://` 后面写的。
        public let target: String
        public let reason: Reason

        public init(link: LinkAnalysis.Link, source: String, target: String, reason: Reason) {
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
    ///   - documentPath: 这篇文稿的逻辑路径。
    ///   - files: 索引里的全部文件。
    ///   - folders: 索引里的全部文件夹。
    ///   - settings: 设置现在有哪些级。
    ///   - presence: 索引里没有的这些路径，磁盘上有没有。没交回的当作不知道。
    ///   - analyses: 这些文稿里有哪些锚点。没下载、读不出的不交回。
    public static func report(
        on analysis: LinkAnalysis, of text: String, at documentPath: String, files: Set<String>, folders: Set<String>, settings: SettingsMap,
        presence: @Sendable (Set<String>) async -> [String: DiskPresence],
        analyses: @Sendable (Set<String>) async -> [String: LinkAnalysis]
    ) async -> Report {
        var report = Report()
        let content = text as NSString
        func add(_ link: LinkAnalysis.Link, _ target: String, _ reason: BrokenLink.Reason) {
            report.broken.append(.init(link: link, source: link.source(in: content), target: target, reason: reason))
        }
        var misspelled: [(link: LinkAnalysis.Link, corrected: String)] = []
        var unlisted: [(link: LinkAnalysis.Link, names: [String], fragment: String?)] = []
        var anchored: [(link: LinkAnalysis.Link, file: String, fragment: String)] = []
        /// 文件在。还要看它的正文才知道跳不跳得到时，交回 `#` 后面那一段。
        func heading(_ fragment: String?, in file: String, for link: LinkAnalysis.Link) -> String? {
            fragment.flatMap { link.kind == .link && DocumentSessionCore.isMarkdownFile(file) && LinkAnalysis.lineWithoutAnchor($0) == nil ? $0 : nil }
        }

        for link in analysis.links {
            if link.kind == .media, AddressInput.isAppAddress(link.href) {
                add(link, documentPath, .fullAddressInMedia)
                continue
            }
            switch LinkDestination(href: link.href, in: documentPath, isMedia: link.kind == .media) {
            case .external, .section: break
            case .unreachable: report.unchecked += 1
            case .misspelled(let corrected): misspelled.append((link, corrected))
            case .settings(let path):
                switch settings.match(path) {
                case .exact: break
                case .caseMismatch(let place): add(link, path, .misspelled(correct: LinkAddress.encoded(settings.path(to: place))))
                case .ambiguous(let places): add(link, path, .ambiguousSetting(places.map(settings.title(of:))))
                case .missing: add(link, path, .noSetting)
                case .unknown: report.unchecked += 1
                }
            case .here(let fragment): anchored.append((link, documentPath, fragment))
            case .path(let path, let fragment):
                let names = LocalLinkMatch.names(writtenAs: path, in: link.href, isMedia: link.kind == .media)
                switch LocalLinkMatch.listed(names, writtenAs: link.href, files: files, folders: folders) {
                case .file(let file): if let fragment = heading(fragment, in: file, for: link) { anchored.append((link, file, fragment)) }
                case .folder: break
                case nil: unlisted.append((link, names, fragment))
                }
            }
        }

        if !misspelled.isEmpty {
            let corrections = LinkDestination.corrections(of: Set(misspelled.map(\.corrected)), files: files, folders: folders, settings: settings)
            for (link, corrected) in misspelled { add(link, documentPath, .misspelled(correct: corrections[corrected] ?? corrected)) }
        }

        if !unlisted.isEmpty {
            let known = await presence(Set(unlisted.flatMap(\.names)))
            let absent = unlisted.filter { $0.names.allSatisfy { known[$0] == .absent } }
            let actualFiles = LocalLinkMatch.caseVariants(of: Set(absent.flatMap(\.names)), in: files)
            let actualFolders = LocalLinkMatch.caseVariants(of: Set(absent.map { $0.names[0] }), in: folders)
            for (link, names, fragment) in unlisted {
                if let file = names.first(where: { known[$0] == .present }) {
                    // 不在索引里的不去读，里面有没有这个标题不知道
                    if heading(fragment, in: file, for: link) != nil { report.unchecked += 1 }
                } else if names.allSatisfy({ known[$0] == .absent }) {
                    let variant = LocalLinkMatch.caseVariant(of: names, writtenAs: link.href, files: actualFiles, folders: actualFolders)
                    add(link, names[0], variant.map { .wrongCase(actual: $0) } ?? .noFile)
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
                add(link, file, .noAnchor(fragment.removingPercentEncoding ?? fragment))
            }
        }

        report.broken.sort { $0.link.start < $1.link.start }
        return report
    }
}
