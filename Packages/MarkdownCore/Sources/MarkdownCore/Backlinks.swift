// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 反向链接：别的文稿里，哪些链接指向这个文件（文稿、图片、附件都行）。
@available(macOS 14, iOS 17, *)
public enum Backlinks {
    public struct Backlink: Equatable, Sendable {
        /// 写着这个链接的文稿。
        public let path: String
        public let link: LinkAnalysis.Link
        /// 链接上下的字，只取它那一行。
        public let excerpt: String

        public init(path: String, link: LinkAnalysis.Link, excerpt: String) {
            self.path = path
            self.link = link
            self.excerpt = excerpt
        }
    }

    public struct Report: Equatable, Sendable {
        /// 按文稿的路径、在正文里的先后排。
        public var links: [Backlink] = []
        /// 没看成的有几篇：没下载、读不出、算不出。它们里面有没有，不知道。
        public var unread = 0

        public init(links: [Backlink] = [], unread: Int = 0) {
            self.links = links
            self.unread = unread
        }
    }

    /// 在这些文稿里找指向 `target` 的链接，一次次交出目前找到的全部，都看完了结束。`files`、`folders` 是索引里的全部文件、文件夹。
    public static func reports(
        for target: String, in sources: [DocumentSweep.Source], files: Set<String>, folders: Set<String>,
        reading read: @escaping @Sendable (String) async -> String?, analyzing analyze: @escaping @Sendable (String) async -> LinkAnalysis?
    ) -> AsyncMapSequence<AsyncStream<[Report]>, Report> {
        DocumentSweep.results(in: sources, reading: read) { path, text in
            guard let text else { return [Report(unread: 1)] }
            guard mightLink(text, to: target) else { return [] }
            guard let analysis = await analyze(text) else { return [Report(unread: 1)] }
            let links = links(to: target, in: analysis, at: path, text: text, files: files, folders: folders)
            return links.isEmpty ? [] : [Report(links: links)]
        }.map { reports in Report(links: reports.flatMap(\.links), unread: reports.reduce(0) { $0 + $1.unread }) }
    }

    /// 要看哪些文稿：和它同在一个根文件夹里的，加上同一分区根目录下的散文件。别处的链接指不过来（`WorkspacePath.resolveLink`）。
    public static func candidates(for target: String, in files: Set<String>) -> [String] {
        let isLoose = WorkspacePath.parent(of: target).isEmpty
        let root = WorkspacePath.workspace(of: target) + "/"
        let scope = WorkspacePath.displayScope(of: target)
        return files.filter { path in
            guard path != target, DocumentSessionCore.isMarkdownFile(path) else { return false }
            if !isLoose, path.hasPrefix(root) { return true }
            return WorkspacePath.parent(of: path).isEmpty && WorkspacePath.displayScope(of: path) == scope
        }
    }

    /// 粗筛：正文里有没有可能写着指向 `target` 的链接。没有就不用解析。只会多放，不会漏。
    ///
    /// 链接里的文件名可能省了 `.md`，可能写成百分号编码、HTML 实体，标点前面可能有反斜杠。所以只找文件名里最长的一截字，
    /// 正文里有百分号编码或者实体的也放过去。同一个字的几种写法（NFC、NFD、半组合的、兼容汉字）算一样，两边都拆开了再比。
    public static func mightLink(_ text: String, to target: String) -> Bool {
        let name = PathIdentity.nfc((WorkspacePath.name(of: target) as NSString).deletingPathExtension)
        let words = name.unicodeScalars.split { !$0.properties.isAlphabetic && $0.properties.numericType == nil && !$0.properties.isGraphemeExtend }
        guard let longest = words.max(by: { $0.count < $1.count }).map({ String($0) }) else { return true }
        let source = text as NSString
        func contains(_ needle: String, _ options: NSString.CompareOptions = .literal) -> Bool {
            source.range(of: needle, options: options).length > 0
        }
        return contains(longest)
            || contains("%") && contains("%[0-9A-Fa-f]{2}", .regularExpression)
            || contains("&") && contains("&#?[0-9A-Za-z]+;", .regularExpression)
            || (text.decomposedStringWithCanonicalMapping as NSString)
                .range(of: longest.decomposedStringWithCanonicalMapping, options: .literal).length > 0
    }

    /// 一篇文稿里指向 `target` 的链接。`text` 是算出 `analysis` 的那份正文。
    public static func links(
        to target: String, in analysis: LinkAnalysis, at path: String, text: String, files: Set<String>, folders: Set<String>
    ) -> [Backlink] {
        analysis.links.compactMap { link in
            guard case .path(let written, _) = LinkDestination(href: link.href, in: path) else { return nil }
            let names = LocalLinkMatch.names(writtenAs: written, in: link.href, isMedia: link.kind == .media)
            guard LocalLinkMatch.listed(names, writtenAs: link.href, files: files, folders: folders) == .file(target) else { return nil }
            return Backlink(path: path, link: link, excerpt: excerpt(of: link, in: text as NSString))
        }
    }

    /// 链接前面最多留这么多字，后面最多留那么多。
    private static let context = (before: 24, after: 120)

    private static func excerpt(of link: LinkAnalysis.Link, in text: NSString) -> String {
        guard link.start < text.length else { return "" }
        let line = text.lineRange(for: NSRange(location: link.start, length: 0))
        let start = max(line.location, link.start - context.before)
        let end = min(NSMaxRange(line), link.start + context.after)
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let words = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        return (range.location > line.location ? "…" : "") + words + (NSMaxRange(range) < NSMaxRange(line) ? "…" : "")
    }
}
