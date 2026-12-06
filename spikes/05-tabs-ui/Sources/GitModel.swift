// 原型里的 Git 数据模型与交互引擎（参考 VS Code Source Control 与 Xed-Editor Git）。
// 支持多仓库、暂存/取消暂存、放弃更改、合并冲突逐块解决、提交（含 Amend / AI 生成说明 / SSH 签名）、
// 分支管理（切换/新建/合并/删除）、远程与标签管理、拉取/推送/同步、储藏（Stash）、提交图与单文件时间线、
// 以及面向 Markdown 写作的行级/词级 Diff 计算。

import Foundation
import SwiftUI

enum GitSection: String, CaseIterable, Identifiable, Codable, Hashable {
    case changes = "更改"
    case history = "时间线"
    case branches = "分支"
    case stash = "储藏"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .changes: return "doc.badge.gearshape"
        case .history: return "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .branches: return "arrow.triangle.branch"
        case .stash: return "archivebox"
        }
    }
}

enum GitFileStatus: String, Codable, Hashable {
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case renamed = "R"
    case untracked = "U"
    case conflicted = "C"

    var label: String {
        switch self {
        case .modified: return "已修改"
        case .added: return "已新增"
        case .deleted: return "已删除"
        case .renamed: return "已重命名"
        case .untracked: return "未跟踪"
        case .conflicted: return "合并冲突"
        }
    }

    var tint: Color {
        switch self {
        case .modified: return .orange
        case .added: return .green
        case .deleted: return .red
        case .renamed: return .blue
        case .untracked: return .mint
        case .conflicted: return .pink
        }
    }
}

enum ConflictResolution {
    case ours, theirs, both
}

struct GitFileChange: Identifiable, Hashable, Codable {
    var id: String { "\(staged ? "S" : "W"):\(relativePath)" }
    let relativePath: String
    var status: GitFileStatus
    var staged: Bool
    var originalText: String
    var modifiedText: String
    var conflictOurs: String?
    var conflictTheirs: String?

    var fileName: String { Paths.name(of: relativePath) }
    var parentFolder: String { Paths.parent(of: relativePath) }

    var stats: (added: Int, removed: Int) {
        let lines = LineDiff.compute(old: originalText, new: modifiedText)
        let added = lines.filter { $0.kind == .added }.count
        let removed = lines.filter { $0.kind == .removed }.count
        return (added, removed)
    }
}

struct GitCommitFile: Identifiable, Hashable, Codable {
    var id: String { relativePath }
    let relativePath: String
    let status: GitFileStatus
    let oldText: String
    let newText: String

    var stats: (added: Int, removed: Int) {
        let lines = LineDiff.compute(old: oldText, new: newText)
        return (
            lines.filter { $0.kind == .added }.count,
            lines.filter { $0.kind == .removed }.count
        )
    }
}

struct GitCommit: Identifiable, Hashable, Codable {
    let id: String
    let message: String
    let body: String
    let author: String
    let relativeDate: String
    let lane: Int
    let refs: [String]
    let isSigned: Bool
    let files: [GitCommitFile]

    var shortHash: String { String(id.prefix(7)) }
}

struct GitBranch: Identifiable, Hashable, Codable {
    var id: String { "\(isRemote ? "R" : "L"):\(name)" }
    var name: String
    var isCurrent: Bool
    var isRemote: Bool
    var upstream: String?
    var ahead: Int
    var behind: Int
    var lastCommitSummary: String
}

struct GitRemote: Identifiable, Hashable, Codable {
    var id: String { name }
    var name: String
    var url: String
    var authLabel: String
}

struct GitTag: Identifiable, Hashable, Codable {
    var id: String { name }
    var name: String
    let commitHash: String
    let message: String
}

struct GitStashEntry: Identifiable, Hashable, Codable {
    let id: UUID
    var message: String
    let branch: String
    let relativeDate: String
    let changes: [GitFileChange]
}

struct GitRepositoryState: Identifiable {
    var id: String { rootFolder }
    let rootFolder: String
    var currentBranch: String
    var ahead: Int
    var behind: Int
    var changes: [GitFileChange]
    var commits: [GitCommit]
    var branches: [GitBranch]
    var remotes: [GitRemote]
    var tags: [GitTag]
    var stashes: [GitStashEntry]
    var sshSigningEnabled: Bool
    var sshKeyFingerprint: String
    var authorName: String
    var authorEmail: String
    var commitMessage: String = ""
    var amendLastCommit: Bool = false

    var stagedChanges: [GitFileChange] {
        changes.filter { $0.staged && $0.status != .conflicted }
    }

    var unstagedChanges: [GitFileChange] {
        changes.filter { !$0.staged && $0.status != .untracked && $0.status != .conflicted }
    }

    var untrackedChanges: [GitFileChange] {
        changes.filter { !$0.staged && $0.status == .untracked }
    }

    var conflictedChanges: [GitFileChange] {
        changes.filter { $0.status == .conflicted }
    }

    var totalChangeCount: Int {
        changes.count
    }

    func status(forRelativePath relativePath: String) -> GitFileStatus? {
        changes.first(where: { $0.relativePath == relativePath })?.status
    }

    func commits(matchingFilter filterPath: String?) -> [GitCommit] {
        guard let filterPath, !filterPath.isEmpty else { return commits }
        return commits.filter { commit in
            commit.files.contains { file in
                file.relativePath == filterPath || file.relativePath.hasPrefix(filterPath + "/")
            }
        }
    }
}

// MARK: - 面向 Markdown 写作的逐行 / 逐词 Diff 计算

struct DiffSegment: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let emphasized: Bool
}

struct DiffLine: Identifiable, Hashable {
    enum Kind: Hashable {
        case context, added, removed
    }

    let id = UUID()
    let kind: Kind
    let oldLineNumber: Int?
    let newLineNumber: Int?
    let text: String
    var segments: [DiffSegment] = []
}

enum LineDiff {
    /// 用 Swift 标准库 `difference(from:)` 计算行级 Diff，并为相邻替换行补充词级/字级高亮区间。
    static func compute(old: String, new: String) -> [DiffLine] {
        let oldLines = old.isEmpty ? [] : old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = new.isEmpty ? [] : new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let diff = newLines.difference(from: oldLines)

        var removedIndices = Set<Int>()
        var insertedIndices = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removedIndices.insert(offset)
            case .insert(let offset, _, _): insertedIndices.insert(offset)
            }
        }

        var result: [DiffLine] = []
        var i = 0
        var j = 0
        while i < oldLines.count || j < newLines.count {
            if i < oldLines.count && removedIndices.contains(i) {
                result.append(DiffLine(kind: .removed, oldLineNumber: i + 1, newLineNumber: nil, text: oldLines[i]))
                i += 1
            } else if j < newLines.count && insertedIndices.contains(j) {
                result.append(DiffLine(kind: .added, oldLineNumber: nil, newLineNumber: j + 1, text: newLines[j]))
                j += 1
            } else if i < oldLines.count && j < newLines.count {
                result.append(DiffLine(kind: .context, oldLineNumber: i + 1, newLineNumber: j + 1, text: newLines[j]))
                i += 1
                j += 1
            } else {
                break
            }
        }

        // 对成对出现的「删一行 + 增一行」做字级高亮，便于 Markdown 散文校对
        var idx = 0
        while idx + 1 < result.count {
            if result[idx].kind == .removed && result[idx + 1].kind == .added {
                let (oldSegs, newSegs) = inlineHighlights(old: result[idx].text, new: result[idx + 1].text)
                result[idx].segments = oldSegs
                result[idx + 1].segments = newSegs
                idx += 2
            } else {
                idx += 1
            }
        }
        return result
    }

    private static func inlineHighlights(old: String, new: String) -> ([DiffSegment], [DiffSegment]) {
        let a = Array(old)
        let b = Array(new)
        var prefix = 0
        while prefix < a.count && prefix < b.count && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (a.count - prefix) && suffix < (b.count - prefix)
            && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }

        func makeSegments(_ chars: [Character]) -> [DiffSegment] {
            var segs: [DiffSegment] = []
            if prefix > 0 {
                segs.append(DiffSegment(text: String(chars[0..<prefix]), emphasized: false))
            }
            let midEnd = chars.count - suffix
            if midEnd > prefix {
                segs.append(DiffSegment(text: String(chars[prefix..<midEnd]), emphasized: true))
            }
            if suffix > 0 {
                segs.append(DiffSegment(text: String(chars[midEnd..<chars.count]), emphasized: false))
            }
            return segs
        }

        return (makeSegments(a), makeSegments(b))
    }
}

// MARK: - 样例 Git 仓库初始化

enum SampleGitData {
    static func makeInitialRepos(files: [String: String]) -> [String: GitRepositoryState] {
        let mdmdeScopeNew = files["MDMdE/docs/scope.md"] ?? ""
        let mdmdeScopeOld = """
        # 范围

        逐项列出需求、做法和目前的状态。

        技术决策见 [decisions](decisions.md)。
        """

        let mdmdeTabsNew = files["MDMdE/docs/safari-tabs.md"] ?? ""
        let mdmdeTabsOld = """
        # 主界面与标签页设计

        ## 两种状态

        没有打开文稿时只有文件树（照备忘录），打开第一篇进入 Safari 标签页。

        ## 导航与搜索

        - 顶部地址栏支持快速打开。
        - 底栏只有后退按钮，没有前进。
        """

        let mdmdeRepo = GitRepositoryState(
            rootFolder: "MDMdE",
            currentBranch: "main",
            ahead: 2,
            behind: 1,
            changes: [
                GitFileChange(
                    relativePath: "docs/safari-tabs.md",
                    status: .modified,
                    staged: true,
                    originalText: mdmdeTabsOld,
                    modifiedText: mdmdeTabsNew
                ),
                GitFileChange(
                    relativePath: "docs/scope.md",
                    status: .modified,
                    staged: false,
                    originalText: mdmdeScopeOld,
                    modifiedText: mdmdeScopeNew
                ),
                GitFileChange(
                    relativePath: "docs/research/git_ui_notes.md",
                    status: .untracked,
                    staged: false,
                    originalText: "",
                    modifiedText: "# Git 界面参考笔记\n\n- VS Code Source Control 分组与提交图\n- Xed-Editor 仓库与分支快速操作\n"
                ),
                GitFileChange(
                    relativePath: "docs/decisions.md",
                    status: .conflicted,
                    staged: false,
                    originalText: "## ADR-006 主界面与标签页\n\n采用 UIKit 外壳与自绘标签条。\n",
                    modifiedText: files["MDMdE/docs/decisions.md"] ?? "",
                    conflictOurs: "## ADR-006 主界面与标签页\n\n纯 SwiftUI 优先，标签条采用原生 Liquid Glass 组合，标签页总览照抄 Safari（不含分组）。\n",
                    conflictTheirs: "## ADR-006 主界面与标签页\n\n采用 iOS 27 原生控件，减少自绘组件，Git 以独立标签页提供。\n"
                ),
            ],
            commits: [
                GitCommit(
                    id: "a84f31d9c204",
                    message: "重构主界面：起始页取代备忘录模式，Git 改为独立标签页",
                    body: "依据新版手绘草图更新 SwiftUI 原型与设计文档。",
                    author: "Mr. Drinking",
                    relativeDate: "12 分钟前",
                    lane: 0,
                    refs: ["HEAD -> main"],
                    isSigned: true,
                    files: [
                        GitCommitFile(
                            relativePath: "docs/safari-tabs.md",
                            status: .modified,
                            oldText: mdmdeTabsOld,
                            newText: mdmdeTabsNew
                        ),
                        GitCommitFile(
                            relativePath: "docs/decisions.md",
                            status: .modified,
                            oldText: "## ADR-006\n\n照着 Safari 自己画。\n",
                            newText: files["MDMdE/docs/decisions.md"] ?? ""
                        ),
                    ]
                ),
                GitCommit(
                    id: "6a42bbd7091a",
                    message: "iOS 27 复核：最低系统定为 27.2，补 iPhone Duo 说明",
                    body: "依据本机 Xcode 27.2 SDK 核对弃用标记与折叠屏接口。",
                    author: "Mr. Drinking",
                    relativeDate: "昨天",
                    lane: 0,
                    refs: ["origin/main"],
                    isSigned: true,
                    files: [
                        GitCommitFile(
                            relativePath: "docs/research/apple_platform.md",
                            status: .modified,
                            oldText: "# Apple platform notes\n\nSafari tab UI notes.\n",
                            newText: files["MDMdE/docs/research/apple_platform.md"] ?? ""
                        ),
                    ]
                ),
                GitCommit(
                    id: "7049aca318fe",
                    message: "实验 05 交互梳理与快速打开路径匹配",
                    body: "验证工作区展开状态记忆与文件树长按菜单。",
                    author: "Mr. Drinking",
                    relativeDate: "2 天前",
                    lane: 1,
                    refs: ["feat/ui-redesign"],
                    isSigned: true,
                    files: [
                        GitCommitFile(
                            relativePath: "docs/scope.md",
                            status: .modified,
                            oldText: "# 范围\n\n初稿。\n",
                            newText: mdmdeScopeOld
                        ),
                    ]
                ),
                GitCommit(
                    id: "00fe27f8b112",
                    message: "实验 04：libgit2 模拟器构建与 HTTPS 克隆跑通",
                    body: "采用 Secure Transport，体积增量约 1 MB。",
                    author: "Mr. Drinking",
                    relativeDate: "3 天前",
                    lane: 0,
                    refs: ["v0.1-spike"],
                    isSigned: true,
                    files: [
                        GitCommitFile(
                            relativePath: "README.md",
                            status: .modified,
                            oldText: "# MDMdE\n\n原型初始化。\n",
                            newText: files["MDMdE/README.md"] ?? ""
                        ),
                    ]
                ),
            ],
            branches: [
                GitBranch(name: "main", isCurrent: true, isRemote: false, upstream: "origin/main", ahead: 2, behind: 1, lastCommitSummary: "重构主界面：起始页取代备忘录模式"),
                GitBranch(name: "feat/ui-redesign", isCurrent: false, isRemote: false, upstream: nil, ahead: 1, behind: 0, lastCommitSummary: "实验 05 交互梳理与快速打开路径匹配"),
                GitBranch(name: "feat/git-workbench", isCurrent: false, isRemote: false, upstream: nil, ahead: 0, behind: 2, lastCommitSummary: "Git 独立标签页草稿"),
                GitBranch(name: "origin/main", isCurrent: false, isRemote: true, upstream: nil, ahead: 0, behind: 0, lastCommitSummary: "iOS 27 复核：最低系统定为 27.2"),
            ],
            remotes: [
                GitRemote(name: "origin", url: "https://github.com/mr-drinking/MDMdE.git", authLabel: "HTTPS 个人令牌"),
            ],
            tags: [
                GitTag(name: "v0.1-spike", commitHash: "00fe27f", message: "阶段 0 技术实验基线"),
            ],
            stashes: [
                GitStashEntry(
                    id: UUID(),
                    message: "暂存：iPad 标签条紧凑间距试验",
                    branch: "main",
                    relativeDate: "3 小时前",
                    changes: [
                        GitFileChange(
                            relativePath: "docs/safari-tabs.md",
                            status: .modified,
                            staged: false,
                            originalText: mdmdeTabsOld,
                            modifiedText: mdmdeTabsNew + "\n- 标签条高度试验 34pt。\n"
                        ),
                    ]
                ),
            ],
            sshSigningEnabled: true,
            sshKeyFingerprint: "SHA256:k9fV2mQ8pLx4R7nT0wYz3bC5eH1jD6gA",
            authorName: "Mr. Drinking",
            authorEmail: "mr-drinking@users.noreply.github.com"
        )

        let blogPostNew = files["技术博客/posts/swiftui-liquid-glass.md"] ?? ""
        let blogPostOld = """
        # iOS 27 SwiftUI Liquid Glass 实战

        记录在 iPadOS 27 上使用原生玻璃态工具栏的踩坑经验。
        """

        let blogRepo = GitRepositoryState(
            rootFolder: "技术博客",
            currentBranch: "main",
            ahead: 1,
            behind: 0,
            changes: [
                GitFileChange(
                    relativePath: "posts/swiftui-liquid-glass.md",
                    status: .modified,
                    staged: false,
                    originalText: blogPostOld,
                    modifiedText: blogPostNew
                ),
            ],
            commits: [
                GitCommit(
                    id: "c19d4e21a083",
                    message: "新增 TextKit 2 中文排版笔记",
                    body: "总结固定行高与中文直立规则。",
                    author: "Mr. Drinking",
                    relativeDate: "昨天",
                    lane: 0,
                    refs: ["HEAD -> main", "origin/main"],
                    isSigned: true,
                    files: [
                        GitCommitFile(
                            relativePath: "posts/textkit2-cjk.md",
                            status: .added,
                            oldText: "",
                            newText: files["技术博客/posts/textkit2-cjk.md"] ?? ""
                        ),
                    ]
                ),
                GitCommit(
                    id: "91ab0024e711",
                    message: "初始化技术博客仓库",
                    body: "",
                    author: "Mr. Drinking",
                    relativeDate: "5 天前",
                    lane: 0,
                    refs: [],
                    isSigned: false,
                    files: [
                        GitCommitFile(
                            relativePath: "README.md",
                            status: .added,
                            oldText: "",
                            newText: files["技术博客/README.md"] ?? ""
                        ),
                    ]
                ),
            ],
            branches: [
                GitBranch(name: "main", isCurrent: true, isRemote: false, upstream: "origin/main", ahead: 1, behind: 0, lastCommitSummary: "新增 TextKit 2 中文排版笔记"),
                GitBranch(name: "draft/ios27", isCurrent: false, isRemote: false, upstream: nil, ahead: 0, behind: 0, lastCommitSummary: "Liquid Glass 调研提纲"),
                GitBranch(name: "origin/main", isCurrent: false, isRemote: true, upstream: nil, ahead: 0, behind: 0, lastCommitSummary: "新增 TextKit 2 中文排版笔记"),
            ],
            remotes: [
                GitRemote(name: "origin", url: "https://github.com/mr-drinking/blog.git", authLabel: "HTTPS 个人令牌"),
            ],
            tags: [],
            stashes: [],
            sshSigningEnabled: true,
            sshKeyFingerprint: "SHA256:k9fV2mQ8pLx4R7nT0wYz3bC5eH1jD6gA",
            authorName: "Mr. Drinking",
            authorEmail: "mr-drinking@users.noreply.github.com"
        )

        return [
            "MDMdE": mdmdeRepo,
            "技术博客": blogRepo,
        ]
    }
}
