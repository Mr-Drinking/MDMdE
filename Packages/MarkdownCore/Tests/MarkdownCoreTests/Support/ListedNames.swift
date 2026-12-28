// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore

// 产品代码里名字表一定要给，漏传编译不过。测试里外部文件夹都是索引里列着的那几个，用下面这几个不带表的：表从索引里取。
// 名字和编号对不上、没列着的，用例自己给表。

extension WorkspacePath {
    /// 只照写法认，不管外部文件夹列没列着。
    static func resolveLink(_ link: String, from document: WorkspacePath, isMedia: Bool = false) -> WorkspacePath? {
        ShownPath.resolveLink(link, from: document.shown, isMedia: isMedia).map { WorkspacePath(test: $0.address) }
    }

    func isListed(before other: WorkspacePath) -> Bool { shown.isListed(before: other.shown) }
}

extension Sequence<WorkspacePath> {
    func sortedForListing() -> [WorkspacePath] { sortedForListing(ExternalFolderNames(listing: self)) }
}

extension LinkDestination {
    static func corrections(of links: Set<String>, files: Set<WorkspacePath>, folders: Set<WorkspacePath>, settings: SettingsMap) -> [String: String] {
        corrections(of: links, files: files, folders: folders, names: ExternalFolderNames(listing: files.union(folders)), settings: settings)
    }
}

extension LocalLinkMatch {
    static func resolve(_ link: String, from source: WorkspacePath, files: Set<WorkspacePath>, folders: Set<WorkspacePath> = []) -> LocalLinkMatch {
        resolve(link, from: source, files: files, folders: folders, names: ExternalFolderNames(listing: files.union(folders).union([source])))
    }
}

extension PathResolver {
    static func resolve(
        _ raw: String, currentDocument: WorkspacePath?, lastOpenedFolder: WorkspacePath?, roots: [WorkspacePath], documents: Set<WorkspacePath>,
        folders: Set<WorkspacePath>, settings: SettingsMap = SettingsMap()
    ) -> PathResolution {
        resolve(
            raw, currentDocument: currentDocument, lastOpenedFolder: lastOpenedFolder, roots: roots, documents: documents, folders: folders,
            names: ExternalFolderNames(listing: documents.union(folders).union(roots)), settings: settings
        )
    }

    static func suggestedNewDocumentPath(
        from raw: String, currentDocument: WorkspacePath?, defaultWorkspace: WorkspacePath?, roots: [WorkspacePath], documents: Set<WorkspacePath>,
        folders: Set<WorkspacePath>
    ) -> WorkspacePath? {
        suggestedNewDocumentPath(
            from: raw, currentDocument: currentDocument, defaultWorkspace: defaultWorkspace, roots: roots, documents: documents, folders: folders,
            names: ExternalFolderNames(listing: documents.union(folders).union(roots))
        )
    }
}

@available(macOS 14, iOS 17, *)
extension LinkCheck {
    static func report(
        on analysis: LinkAnalysis, of text: String, at document: WorkspacePath, files: Set<WorkspacePath>, folders: Set<WorkspacePath>, settings: SettingsMap,
        presence: @Sendable (Set<WorkspacePath>) async -> [WorkspacePath: DiskPresence],
        analyses: @Sendable (Set<WorkspacePath>) async -> [WorkspacePath: LinkAnalysis]
    ) async -> Report {
        await report(
            on: analysis, of: text, at: document, files: files, folders: folders, names: ExternalFolderNames(listing: files.union(folders).union([document])),
            settings: settings, presence: presence, analyses: analyses
        )
    }
}

@available(macOS 14, iOS 17, *)
extension Backlinks {
    static func links(
        to target: WorkspacePath, in analysis: LinkAnalysis, at path: WorkspacePath, text: String, files: Set<WorkspacePath>, folders: Set<WorkspacePath>
    ) -> [Backlink] {
        links(
            to: target, in: analysis, at: path, text: text, files: files, folders: folders,
            names: ExternalFolderNames(listing: files.union(folders).union([path]))
        )
    }
}

@available(macOS 14, iOS 17, *)
extension Backlinks {
    static func reports(
        for target: WorkspacePath, in sources: [DocumentSweep.Source], files: Set<WorkspacePath>, folders: Set<WorkspacePath>, patience: Duration? = nil,
        reading read: @escaping @Sendable (WorkspacePath) async -> String?, analyzing analyze: @escaping @Sendable (String) async -> LinkAnalysis?
    ) -> AsyncMapSequence<AsyncStream<[Report]>, Report> {
        reports(
            for: target, in: sources, files: files, folders: folders, names: ExternalFolderNames(listing: files.union(folders)), patience: patience,
            reading: read, analyzing: analyze
        )
    }
}

@available(macOS 14, iOS 17, *)
extension DocumentSweep {
    static func results<Item: Sendable>(
        in sources: [Source], startingWith isFirst: @escaping @Sendable (_ path: WorkspacePath) -> Bool = { _ in false },
        limit: Int = .max, counting size: @escaping @Sendable (Item) -> Int = { _ in 1 }, within time: Duration? = nil, patience: Duration? = nil,
        reading read: @escaping @Sendable (WorkspacePath) async -> String?,
        looking look: @escaping @Sendable (_ path: WorkspacePath, _ text: String?) async -> [Item]
    ) -> AsyncStream<[Item]> {
        results(
            in: sources, names: ExternalFolderNames(listing: sources.map(\.path)), startingWith: isFirst, limit: limit, counting: size, within: time,
            patience: patience, reading: read, looking: look
        )
    }
}

@available(macOS 14, iOS 17, *)
extension TextSearch {
    static func reports(
        for needle: String, in sources: [DocumentSweep.Source], patience: Duration? = nil, reading read: @escaping @Sendable (WorkspacePath) async -> String?
    ) -> AsyncMapSequence<AsyncStream<[Report]>, Report> {
        reports(for: needle, in: sources, names: ExternalFolderNames(listing: sources.map(\.path)), patience: patience, reading: read)
    }
}

extension FileTreeCreateRules {
    static func promptMessage(destination: CreateItemDestination, defaultName: String, showsLongPressHint: Bool) -> String {
        promptMessage(
            destination: destination, names: ExternalFolderNames(listing: [destination.container]), defaultName: defaultName,
            showsLongPressHint: showsLongPressHint
        )
    }
}

extension LinkCompletion {
    static func folder(at place: Place, in document: WorkspacePath) -> WorkspacePath? {
        guard case .folder(let written) = place.request else { return nil }
        return folder(writtenAs: written, in: document, isMedia: place.isMedia)
    }

    static func folder(writtenAs written: String, in document: WorkspacePath, isMedia: Bool = false) -> WorkspacePath? {
        folder(writtenAs: written, in: document, names: names(listing: [document], written: written), isMedia: isMedia)
    }

    static func items(
        for children: [WorkspacePath], folders: Set<WorkspacePath>, looseFiles: [WorkspacePath] = [], sectionTitle: String = "", at place: Place,
        in document: WorkspacePath
    ) -> [Item] {
        let written = if case .folder(let written) = place.request { written } else { "" }
        return items(
            for: children, folders: folders, names: names(listing: children + folders + [document], written: written), looseFiles: looseFiles,
            sectionTitle: sectionTitle, at: place, in: document
        )
    }

    static func nearbyDocuments(of document: WorkspacePath, in files: Set<WorkspacePath>) -> [WorkspacePath] {
        nearbyDocuments(of: document, in: files, names: ExternalFolderNames(listing: files.union([document])))
    }

    /// 正写着的那个外部文件夹也算列着。
    private static func names(listing paths: [WorkspacePath], written: String) -> ExternalFolderNames {
        ExternalFolderNames(listing: paths + [ShownPath.resolveLink(written + "a", from: "稿.md")].compactMap { $0.map { WorkspacePath(test: $0.address) } })
    }
}
