// Git 独立标签页（原型 UI，参考 VS Code Source Control 与 Xed-Editor Git）：
//   · 自适应横竖屏与宽窄屏：
//     - 竖屏（verticalSizeClass == .regular 且较窄）：清爽双行仓库头 + 分段切换 + 列表，点选文件/提交弹出 Diff；
//     - 紧凑高度横屏（iPhone 横屏）：合并为单行紧凑仓库控制条（~44pt），释放纵向空间；
//     - 宽屏（容器宽 ≥ 680pt，如 iPad 横屏 / 18 Pro Max 横屏）：「更改」与「时间线」自动启用 VS Code 式左右双栏
//       （左栏更改/提交图，右栏实时内联词级 Diff 与提交详情），「分支」与「储藏」居中限宽，避免单列过度拉伸。

import SwiftUI
import UIKit

struct GitTabView: View {
    let repoName: String
    let initialSection: GitSection
    let filterPath: String?

    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var selectedSection: GitSection
    @State private var activeFilterPath: String?

    /// 窄屏下以 Sheet 弹出的 Diff / 提交详情 / 冲突解决
    @State private var sheetDiff: DiffPresentation?
    @State private var sheetCommit: GitCommit?
    @State private var conflictItem: GitFileChange?

    /// 宽屏双栏模式下右栏实时选中的文件或提交
    @State private var inlineSelectedChangePath: String?
    @State private var inlineSelectedCommitID: String?
    @State private var inlineSelectedCommitFilePath: String?

    @State private var showsCreateBranch = false
    @State private var newBranchName = ""
    @State private var showsStashPrompt = false
    @State private var stashMessage = ""
    @State private var showsAddRemote = false
    @State private var remoteName = "upstream"
    @State private var remoteURL = "https://github.com/"
    @State private var showsIdentitySheet = false

    struct DiffPresentation: Identifiable {
        let id = UUID()
        let title: String
        let relativePath: String
        let oldText: String
        let newText: String
        let subtitle: String
    }

    init(repoName: String, initialSection: GitSection, filterPath: String?) {
        self.repoName = repoName
        self.initialSection = initialSection
        self.filterPath = filterPath
        _selectedSection = State(initialValue: initialSection)
        _activeFilterPath = State(initialValue: filterPath)
    }

    private var repo: GitRepositoryState? {
        model.gitRepos[repoName]
    }

    private var isSyncing: Bool {
        model.gitSyncInProgress.contains(repoName)
    }

    private var isCompactHeight: Bool {
        verticalSizeClass == .compact
    }

    var body: some View {
        GeometryReader { geometry in
            let isTwoColumn = geometry.size.width >= 680

            if let repo {
                VStack(spacing: 0) {
                    if isCompactHeight {
                        compactLandscapeBar(repo)
                    } else {
                        standardHeader(repo)
                        sectionPicker(repo)
                            .frame(maxWidth: 680)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                    }

                    Divider()

                    Group {
                        switch selectedSection {
                        case .changes:
                            if isTwoColumn {
                                twoColumnChangesView(repo, totalWidth: geometry.size.width)
                            } else {
                                changesList(repo, twoColumn: false)
                            }
                        case .history:
                            if isTwoColumn {
                                twoColumnHistoryView(repo, totalWidth: geometry.size.width)
                            } else {
                                historyList(repo, twoColumn: false)
                            }
                        case .branches:
                            branchesSection(repo)
                        case .stash:
                            stashSection(repo)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
                .onAppear {
                    seedInlineSelection(repo)
                }
                .sheet(item: $sheetDiff) { diff in
                    NavigationStack {
                        StandaloneDiffView(
                            repoName: repoName,
                            title: diff.title,
                            relativePath: diff.relativePath,
                            oldText: diff.oldText,
                            newText: diff.newText,
                            subtitle: diff.subtitle
                        )
                        .environment(model)
                        .navigationTitle(diff.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("在新标签页打开") {
                                    sheetDiff = nil
                                    model.openDiffTab(
                                        repo: repoName,
                                        title: diff.title,
                                        path: diff.relativePath,
                                        oldText: diff.oldText,
                                        newText: diff.newText,
                                        subtitle: diff.subtitle
                                    )
                                }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { sheetDiff = nil }
                            }
                        }
                    }
                }
                .sheet(item: $sheetCommit) { commit in
                    CommitDetailSheet(repoName: repoName, commit: commit) { file in
                        sheetCommit = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            sheetDiff = DiffPresentation(
                                title: Paths.name(of: file.relativePath),
                                relativePath: file.relativePath,
                                oldText: file.oldText,
                                newText: file.newText,
                                subtitle: "\(commit.shortHash) · \(commit.message)"
                            )
                        }
                    }
                    .environment(model)
                }
                .sheet(item: $conflictItem) { item in
                    ConflictResolverSheet(repoName: repoName, change: item) { choice in
                        model.gitResolveConflict(repo: repoName, relativePath: item.relativePath, choice: choice)
                        conflictItem = nil
                    }
                }
                .sheet(isPresented: $showsIdentitySheet) {
                    GitRepoSettingsSheet(repoName: repoName)
                        .environment(model)
                }
                .alert("新建分支", isPresented: $showsCreateBranch) {
                    TextField("分支名称（如 feat/outline）", text: $newBranchName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("取消", role: .cancel) { newBranchName = "" }
                    Button("创建并切换") {
                        model.gitCreateBranch(repo: repoName, branchName: newBranchName, checkout: true)
                        newBranchName = ""
                    }
                } message: {
                    Text("将基于当前分支「\(repo.currentBranch)」创建新分支。")
                }
                .alert("新建储藏（Stash）", isPresented: $showsStashPrompt) {
                    TextField("储藏备注（可选）", text: $stashMessage)
                    Button("取消", role: .cancel) { stashMessage = "" }
                    Button("储藏") {
                        model.gitStashPush(repo: repoName, message: stashMessage, includeUntracked: true)
                        stashMessage = ""
                    }
                } message: {
                    Text("将当前工作区的未提交更改暂存到储藏栈。")
                }
                .alert("添加远程仓库（HTTPS）", isPresented: $showsAddRemote) {
                    TextField("远程名（如 upstream）", text: $remoteName)
                        .textInputAutocapitalization(.never)
                    TextField("HTTPS 仓库地址", text: $remoteURL)
                        .textInputAutocapitalization(.never)
                    Button("取消", role: .cancel) {}
                    Button("保存") {
                        model.gitAddRemote(repo: repoName, remoteName: remoteName, url: remoteURL)
                    }
                }
            } else {
                ContentUnavailableView(
                    "未找到 Git 仓库",
                    systemImage: "arrow.triangle.branch",
                    description: Text("该工作区尚未初始化 Git，或仓库已被移除。")
                )
            }
        }
        .onChange(of: initialSection) { _, newValue in
            withAnimation(.snappy(duration: 0.2)) { selectedSection = newValue }
        }
        .onChange(of: filterPath) { _, newValue in
            activeFilterPath = newValue
        }
    }

    private func seedInlineSelection(_ repo: GitRepositoryState) {
        if inlineSelectedChangePath == nil {
            inlineSelectedChangePath = repo.stagedChanges.first?.relativePath
                ?? repo.unstagedChanges.first?.relativePath
                ?? repo.untrackedChanges.first?.relativePath
                ?? repo.conflictedChanges.first?.relativePath
        }
        if inlineSelectedCommitID == nil {
            let commits = repo.commits(matchingFilter: activeFilterPath)
            inlineSelectedCommitID = commits.first?.id
            inlineSelectedCommitFilePath = commits.first?.files.first?.relativePath
        }
    }

    // MARK: 紧凑高度横屏：单行整合控制条（~46pt，不吃掉纵向内容区）

    private func compactLandscapeBar(_ repo: GitRepositoryState) -> some View {
        HStack(spacing: 10) {
            repoSwitcherMenu(repo)
            branchSwitcherPill(repo)

            sectionPicker(repo)
                .frame(maxWidth: 360)

            Spacer(minLength: 4)

            if isSyncing {
                ProgressView().controlSize(.small)
            }

            Button {
                model.gitPerformSyncAction(repo: repoName, kind: "同步")
            } label: {
                Label("同步", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        (repo.ahead > 0 || repo.behind > 0) ? Color.accentColor : Color(.tertiarySystemFill),
                        in: Capsule()
                    )
                    .foregroundStyle((repo.ahead > 0 || repo.behind > 0) ? .white : .primary)
            }
            .buttonStyle(.plain)
            .disabled(isSyncing)

            repoMoreMenu(repo)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color(.secondarySystemGroupedBackground).ignoresSafeArea(edges: .horizontal))
    }

    // MARK: 竖屏与常规高度：清爽双行仓库头

    private func standardHeader(_ repo: GitRepositoryState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                repoSwitcherMenu(repo)
                branchSwitcherPill(repo)
                Spacer()
                if isSyncing {
                    ProgressView().controlSize(.small)
                }
                repoMoreMenu(repo)
            }

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    quickGitButton("同步", symbol: "arrow.triangle.2.circlepath", prominent: repo.ahead > 0 || repo.behind > 0) {
                        model.gitPerformSyncAction(repo: repoName, kind: "同步")
                    }
                    quickGitButton("拉取\(repo.behind > 0 ? " (\(repo.behind))" : "")", symbol: "arrow.down") {
                        model.gitPerformSyncAction(repo: repoName, kind: "拉取")
                    }
                    quickGitButton("推送\(repo.ahead > 0 ? " (\(repo.ahead))" : "")", symbol: "arrow.up") {
                        model.gitPerformSyncAction(repo: repoName, kind: "推送")
                    }
                    quickGitButton("储藏", symbol: "archivebox") {
                        showsStashPrompt = true
                    }
                    quickGitButton("克隆", symbol: "plus.circle") {
                        model.activeSheet = .cloneRepo
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Color(.secondarySystemGroupedBackground).ignoresSafeArea(edges: .horizontal))
    }

    private func repoSwitcherMenu(_ repo: GitRepositoryState) -> some View {
        Menu {
            Section("切换 Git 仓库") {
                ForEach(model.gitWorkspaces) { ws in
                    Button {
                        model.openGitTab(repo: ws.name, section: selectedSection)
                    } label: {
                        if ws.name == repoName {
                            Label(ws.name, systemImage: "checkmark")
                        } else {
                            Label(ws.name, systemImage: "folder")
                        }
                    }
                }
            }
            Divider()
            Button("克隆新仓库…", systemImage: "arrow.down.circle") {
                model.activeSheet = .cloneRepo
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.orange)
                Text(repo.rootFolder)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .tint(.primary)
    }

    private func branchSwitcherPill(_ repo: GitRepositoryState) -> some View {
        Menu {
            Section("切换本地分支") {
                ForEach(repo.branches.filter { !$0.isRemote }) { branch in
                    Button {
                        model.gitCheckoutBranch(repo: repoName, branchName: branch.name)
                    } label: {
                        if branch.isCurrent {
                            Label(branch.name, systemImage: "checkmark")
                        } else {
                            Text(branch.name)
                        }
                    }
                }
            }
            Divider()
            Button("新建分支…", systemImage: "plus") {
                showsCreateBranch = true
            }
        } label: {
            HStack(spacing: 4) {
                Text(repo.currentBranch)
                    .font(.caption.weight(.semibold).monospaced())
                    .lineLimit(1)
                if repo.ahead > 0 || repo.behind > 0 {
                    Text("↑\(repo.ahead) ↓\(repo.behind)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .tint(.primary)
    }

    private func repoMoreMenu(_ repo: GitRepositoryState) -> some View {
        Menu {
            Button("获取（Fetch）", systemImage: "arrow.triangle.2.circlepath") {
                model.gitPerformSyncAction(repo: repoName, kind: "获取")
            }
            Button("拉取（Pull）", systemImage: "arrow.down") {
                model.gitPerformSyncAction(repo: repoName, kind: "拉取")
            }
            Button("推送（Push）", systemImage: "arrow.up") {
                model.gitPerformSyncAction(repo: repoName, kind: "推送")
            }
            Divider()
            Button("储藏当前更改…", systemImage: "archivebox") {
                showsStashPrompt = true
            }
            Button("新建分支…", systemImage: "arrow.triangle.branch") {
                showsCreateBranch = true
            }
            Button("添加远程…", systemImage: "network") {
                showsAddRemote = true
            }
            Divider()
            Button("身份、SSH 签名与仓库设置", systemImage: "key.horizontal") {
                showsIdentitySheet = true
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
        }
        .tint(.primary)
    }

    private func quickGitButton(
        _ title: String,
        symbol: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    prominent ? Color.accentColor : Color(.tertiarySystemFill),
                    in: Capsule()
                )
                .foregroundStyle(prominent ? .white : .primary)
        }
        .buttonStyle(.plain)
        .disabled(isSyncing)
    }

    private func sectionPicker(_ repo: GitRepositoryState) -> some View {
        Picker("Git 分区", selection: $selectedSection) {
            ForEach(GitSection.allCases) { sec in
                Text(sectionLabel(sec, repo: repo)).tag(sec)
            }
        }
        .pickerStyle(.segmented)
    }

    private func sectionLabel(_ section: GitSection, repo: GitRepositoryState) -> String {
        switch section {
        case .changes:
            return repo.totalChangeCount > 0 ? "更改(\(repo.totalChangeCount))" : "更改"
        case .history:
            return "时间线"
        case .branches:
            return "分支(\(repo.branches.filter { !$0.isRemote }.count))"
        case .stash:
            return repo.stashes.isEmpty ? "储藏" : "储藏(\(repo.stashes.count))"
        }
    }

    // MARK: 宽屏双栏：1. 更改 + 实时内联 Diff（VS Code 布局）

    private func twoColumnChangesView(_ repo: GitRepositoryState, totalWidth: CGFloat) -> some View {
        let leftWidth = min(max(300, totalWidth * 0.40), 400)
        let activeChange = repo.changes.first(where: { $0.relativePath == inlineSelectedChangePath })
            ?? repo.changes.first

        return HStack(spacing: 0) {
            changesList(repo, twoColumn: true)
                .frame(width: leftWidth)

            Divider()

            Group {
                if let item = activeChange {
                    if item.status == .conflicted {
                        inlineConflictPanel(item)
                    } else {
                        StandaloneDiffView(
                            repoName: repoName,
                            title: item.fileName,
                            relativePath: item.relativePath,
                            oldText: item.originalText,
                            newText: item.modifiedText,
                            subtitle: item.staged ? "已暂存更改" : "工作区更改"
                        )
                    }
                } else {
                    ContentUnavailableView(
                        "工作区干净",
                        systemImage: "checkmark.circle",
                        description: Text("编辑 Git 工作区内的 Markdown 文稿后，更改与实时差异会出现在这里。")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
        }
    }

    private func inlineConflictPanel(_ change: GitFileChange) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("合并冲突 · \(change.relativePath)", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.pink)
                    Spacer()
                }
                conflictBlock(title: "当前分支更改（HEAD）", text: change.conflictOurs ?? change.modifiedText, tint: .blue)
                conflictBlock(title: "传入分支更改（origin/main）", text: change.conflictTheirs ?? change.originalText, tint: .purple)
                HStack(spacing: 10) {
                    Button("保留当前（HEAD）") {
                        model.gitResolveConflict(repo: repoName, relativePath: change.relativePath, choice: .ours)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("采用传入") {
                        model.gitResolveConflict(repo: repoName, relativePath: change.relativePath, choice: .theirs)
                    }
                    .buttonStyle(.bordered)
                    Button("保留双方") {
                        model.gitResolveConflict(repo: repoName, relativePath: change.relativePath, choice: .both)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(18)
        }
    }

    private func conflictBlock(title: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.callout.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                }
        }
    }

    // MARK: 宽屏双栏：2. 时间线提交图 + 选中提交详情与 Diff

    private func twoColumnHistoryView(_ repo: GitRepositoryState, totalWidth: CGFloat) -> some View {
        let leftWidth = min(max(300, totalWidth * 0.40), 400)
        let commits = repo.commits(matchingFilter: activeFilterPath)
        let activeCommit = commits.first(where: { $0.id == inlineSelectedCommitID }) ?? commits.first

        return HStack(spacing: 0) {
            historyList(repo, twoColumn: true)
                .frame(width: leftWidth)

            Divider()

            Group {
                if let commit = activeCommit {
                    let activeFile = commit.files.first(where: { $0.relativePath == inlineSelectedCommitFilePath })
                        ?? commit.files.first

                    VStack(spacing: 0) {
                        // 提交摘要 + 文件切换胶囊
                        VStack(alignment: .leading, spacing: 8) {
                            Text(commit.message)
                                .font(.headline)
                            HStack(spacing: 10) {
                                Label(commit.shortHash, systemImage: "number")
                                Label(commit.author, systemImage: "person")
                                Text(commit.relativeDate)
                                if commit.isSigned {
                                    Label("SSH 已验证", systemImage: "checkmark.seal.fill")
                                        .foregroundStyle(.green)
                                }
                                Spacer()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)

                            if !commit.files.isEmpty {
                                ScrollView(.horizontal) {
                                    HStack(spacing: 8) {
                                        ForEach(commit.files) { file in
                                            let selected = file.relativePath == activeFile?.relativePath
                                            Button {
                                                inlineSelectedCommitFilePath = file.relativePath
                                            } label: {
                                                HStack(spacing: 5) {
                                                    Text(file.status.rawValue)
                                                        .font(.caption2.bold().monospaced())
                                                        .foregroundStyle(selected ? .white : file.status.tint)
                                                    Text(Paths.name(of: file.relativePath))
                                                        .font(.caption.weight(.medium))
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background(
                                                    selected ? Color.accentColor : Color(.tertiarySystemFill),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(selected ? .white : .primary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .scrollIndicators(.hidden)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemGroupedBackground))

                        Divider()

                        if let file = activeFile {
                            StandaloneDiffView(
                                repoName: repoName,
                                title: Paths.name(of: file.relativePath),
                                relativePath: file.relativePath,
                                oldText: file.oldText,
                                newText: file.newText,
                                subtitle: "\(commit.shortHash) · \(commit.relativeDate)"
                            )
                        } else {
                            ContentUnavailableView(
                                "无文件变更",
                                systemImage: "doc.text",
                                description: Text("该提交未改动文件内容（如合并提交）。")
                            )
                        }
                    }
                } else {
                    ContentUnavailableView("暂无历史提交", systemImage: "clock")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
        }
    }

    // MARK: 更改列表（竖屏整页 / 宽屏左栏共用）

    private func changesList(_ repo: GitRepositoryState, twoColumn: Bool) -> some View {
        let messageBinding = Binding<String>(
            get: { model.gitRepos[repoName]?.commitMessage ?? "" },
            set: { model.gitRepos[repoName]?.commitMessage = $0 }
        )
        let amendBinding = Binding<Bool>(
            get: { model.gitRepos[repoName]?.amendLastCommit ?? false },
            set: { model.gitRepos[repoName]?.amendLastCommit = $0 }
        )

        return List {
            // 提交面板
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("提交说明（必填）", text: messageBinding, axis: .vertical)
                        .lineLimit(1...3)
                        .font(.subheadline)
                        .padding(9)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                model.gitGenerateCommitMessage(repo: repoName)
                            }
                        } label: {
                            Label("AI 生成", systemImage: "sparkles")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Toggle("Amend", isOn: amendBinding)
                            .toggleStyle(.button)
                            .font(.caption.weight(.medium))
                            .controlSize(.small)

                        Spacer()

                        if repo.sshSigningEnabled {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                                .accessibilityLabel("SSH 已签名")
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                _ = model.gitCommit(repo: repoName, andSync: false)
                            }
                        } label: {
                            Label(
                                repo.stagedChanges.isEmpty ? "暂存并提交" : "提交（\(repo.stagedChanges.count)）",
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(repo.changes.isEmpty || !repo.conflictedChanges.isEmpty)

                        Menu {
                            Button("提交并同步", systemImage: "arrow.triangle.2.circlepath") {
                                _ = model.gitCommit(repo: repoName, andSync: true)
                            }
                            Button("仅提交（不推送）", systemImage: "checkmark") {
                                _ = model.gitCommit(repo: repoName, andSync: false)
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 34, height: 34)
                                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .disabled(repo.changes.isEmpty || !repo.conflictedChanges.isEmpty)
                    }
                }
                .padding(.vertical, 2)
            }

            if !repo.conflictedChanges.isEmpty {
                Section {
                    ForEach(repo.conflictedChanges) { item in
                        Button {
                            if twoColumn {
                                inlineSelectedChangePath = item.relativePath
                            } else {
                                conflictItem = item
                            }
                        } label: {
                            HStack(spacing: 10) {
                                statusBadge(item.status)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.fileName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(item.parentFolder.isEmpty ? "合并冲突" : item.parentFolder)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("解决")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.pink)
                            }
                        }
                        .listRowBackground(
                            twoColumn && inlineSelectedChangePath == item.relativePath
                                ? Color.accentColor.opacity(0.12) : nil
                        )
                    }
                } header: {
                    Label("合并冲突（\(repo.conflictedChanges.count)）", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.pink)
                }
            }

            Section {
                if repo.stagedChanges.isEmpty {
                    Text("暂无已暂存更改")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(repo.stagedChanges) { item in
                        changeRow(item, staged: true, twoColumn: twoColumn)
                    }
                }
            } header: {
                HStack {
                    Text("已暂存（\(repo.stagedChanges.count)）")
                    Spacer()
                    if !repo.stagedChanges.isEmpty {
                        Button("全部取消") {
                            withAnimation(.snappy(duration: 0.2)) {
                                model.gitUnstageAll(repo: repoName)
                            }
                        }
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                    }
                }
            }

            let working = repo.unstagedChanges + repo.untrackedChanges
            Section {
                if working.isEmpty {
                    Text("没有未暂存的更改")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(working) { item in
                        changeRow(item, staged: false, twoColumn: twoColumn)
                    }
                }
            } header: {
                HStack {
                    Text("更改与未跟踪（\(working.count)）")
                    Spacer()
                    if !working.isEmpty {
                        Button("全部暂存") {
                            withAnimation(.snappy(duration: 0.2)) {
                                model.gitStageAll(repo: repoName)
                            }
                        }
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
    }

    private func changeRow(_ item: GitFileChange, staged: Bool, twoColumn: Bool) -> some View {
        let stats = item.stats
        let isHighlighted = twoColumn && inlineSelectedChangePath == item.relativePath

        return HStack(spacing: 10) {
            Button {
                if twoColumn {
                    inlineSelectedChangePath = item.relativePath
                } else {
                    sheetDiff = DiffPresentation(
                        title: item.fileName,
                        relativePath: item.relativePath,
                        oldText: item.originalText,
                        newText: item.modifiedText,
                        subtitle: staged ? "已暂存更改" : "工作区更改"
                    )
                }
            } label: {
                HStack(spacing: 9) {
                    statusBadge(item.status)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.fileName)
                            .font(.subheadline.weight(isHighlighted ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if !item.parentFolder.isEmpty {
                                Text(item.parentFolder)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Text("+\(stats.added)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.green)
                            Text("-\(stats.removed)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.red)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if staged {
                        model.gitUnstage(repo: repoName, relativePath: item.relativePath)
                    } else {
                        model.gitStage(repo: repoName, relativePath: item.relativePath)
                    }
                }
            } label: {
                Image(systemName: staged ? "minus.circle.fill" : "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(staged ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(staged ? "取消暂存" : "暂存更改")
        }
        .listRowBackground(isHighlighted ? Color.accentColor.opacity(0.12) : nil)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !staged {
                Button("放弃更改", role: .destructive) {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.gitDiscard(repo: repoName, relativePath: item.relativePath)
                    }
                }
            }
            Button(staged ? "取消暂存" : "暂存") {
                withAnimation(.snappy(duration: 0.2)) {
                    if staged {
                        model.gitUnstage(repo: repoName, relativePath: item.relativePath)
                    } else {
                        model.gitStage(repo: repoName, relativePath: item.relativePath)
                    }
                }
            }
            .tint(staged ? .gray : .blue)
        }
        .contextMenu {
            Button("在新标签页打开差异", systemImage: "plus.square.on.square") {
                model.openDiffTab(
                    repo: repoName,
                    title: item.fileName,
                    path: item.relativePath,
                    oldText: item.originalText,
                    newText: item.modifiedText,
                    subtitle: staged ? "已暂存更改" : "工作区更改"
                )
            }
            Button("打开文稿编辑", systemImage: "pencil") {
                model.openDocument("\(repoName)/\(item.relativePath)")
            }
            Button("查看该文件时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                activeFilterPath = item.relativePath
                selectedSection = .history
            }
            Divider()
            Button(staged ? "取消暂存" : "暂存更改", systemImage: staged ? "minus.circle" : "plus.circle") {
                if staged {
                    model.gitUnstage(repo: repoName, relativePath: item.relativePath)
                } else {
                    model.gitStage(repo: repoName, relativePath: item.relativePath)
                }
            }
            if !staged {
                Button("放弃更改", systemImage: "arrow.uturn.backward", role: .destructive) {
                    model.gitDiscard(repo: repoName, relativePath: item.relativePath)
                }
            }
        }
    }

    private func statusBadge(_ status: GitFileStatus) -> some View {
        Text(status.rawValue)
            .font(.caption.weight(.bold).monospaced())
            .foregroundStyle(status.tint)
            .frame(width: 22, height: 22)
            .background(status.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: 时间线提交图列表

    private func historyList(_ repo: GitRepositoryState, twoColumn: Bool) -> some View {
        let filteredCommits = repo.commits(matchingFilter: activeFilterPath)

        return List {
            if let filter = activeFilterPath, !filter.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("路径时间线")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(filter)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer()
                        Button("全部") {
                            withAnimation(.snappy(duration: 0.2)) {
                                activeFilterPath = nil
                            }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            }

            Section("提交图（\(filteredCommits.count)）") {
                if filteredCommits.isEmpty {
                    Text("该路径下暂无历史提交记录")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(filteredCommits.enumerated()), id: \.element.id) { index, commit in
                        let isHighlighted = twoColumn && inlineSelectedCommitID == commit.id
                        Button {
                            if twoColumn {
                                inlineSelectedCommitID = commit.id
                                inlineSelectedCommitFilePath = commit.files.first?.relativePath
                            } else {
                                sheetCommit = commit
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                commitGraphColumn(
                                    lane: commit.lane,
                                    isFirst: index == 0,
                                    isLast: index == filteredCommits.count - 1
                                )
                                .frame(width: 22)

                                VStack(alignment: .leading, spacing: 4) {
                                    if !commit.refs.isEmpty {
                                        ScrollView(.horizontal) {
                                            HStack(spacing: 5) {
                                                ForEach(commit.refs, id: \.self) { ref in
                                                    Text(ref)
                                                        .font(.caption2.weight(.semibold).monospaced())
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(
                                                            ref.contains("HEAD") ? Color.accentColor.opacity(0.18) : Color.orange.opacity(0.16),
                                                            in: Capsule()
                                                        )
                                                        .foregroundStyle(ref.contains("HEAD") ? Color.accentColor : .orange)
                                                }
                                            }
                                        }
                                        .scrollIndicators(.hidden)
                                    }

                                    Text(commit.message)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)

                                    HStack(spacing: 6) {
                                        Text(commit.shortHash)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                        Text(commit.relativeDate)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                        if commit.isSigned {
                                            Image(systemName: "checkmark.seal.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.green)
                                        }
                                        Spacer()
                                        Text("\(commit.files.count) 文件")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(isHighlighted ? Color.accentColor.opacity(0.12) : nil)
                        .contextMenu {
                            Button("拷贝提交哈希", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = commit.id
                                model.showToast("已拷贝哈希：\(commit.shortHash)")
                            }
                            Button("在此提交创建标签", systemImage: "tag") {
                                model.gitCreateTag(
                                    repo: repoName,
                                    tagName: "v0.\(repo.tags.count + 2)",
                                    commitHash: commit.shortHash,
                                    message: commit.message
                                )
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func commitGraphColumn(lane: Int, isFirst: Bool, isLast: Bool) -> some View {
        let color: Color = lane == 0 ? .accentColor : .orange
        let xOffset: CGFloat = lane == 0 ? 0 : 7
        return ZStack {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isFirst ? Color.clear : Color.accentColor.opacity(0.35))
                    .frame(width: 2)
                Rectangle()
                    .fill(isLast ? Color.clear : Color.accentColor.opacity(0.35))
                    .frame(width: 2)
            }
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
                .overlay {
                    Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 2)
                }
                .offset(x: xOffset)
        }
        .frame(minHeight: 40)
    }

    // MARK: 分支、远程与标签

    private func branchesSection(_ repo: GitRepositoryState) -> some View {
        let locals = repo.branches.filter { !$0.isRemote }
        let remotes = repo.branches.filter { $0.isRemote }

        return List {
            Section {
                ForEach(locals) { branch in
                    HStack(spacing: 10) {
                        Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch")
                            .foregroundStyle(branch.isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(branch.name)
                                    .font(.body.weight(branch.isCurrent ? .semibold : .regular))
                                if let upstream = branch.upstream {
                                    Text("→ \(upstream)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(branch.lastCommitSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if !branch.isCurrent {
                            Button("切换") {
                                withAnimation(.snappy(duration: 0.2)) {
                                    model.gitCheckoutBranch(repo: repoName, branchName: branch.name)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .contextMenu {
                        if !branch.isCurrent {
                            Button("检出分支", systemImage: "arrow.right.circle") {
                                model.gitCheckoutBranch(repo: repoName, branchName: branch.name)
                            }
                            Button("合并到 \(repo.currentBranch)", systemImage: "arrow.triangle.merge") {
                                model.gitMergeBranch(repo: repoName, sourceBranch: branch.name)
                            }
                            Divider()
                            Button("删除分支", systemImage: "trash", role: .destructive) {
                                model.gitDeleteBranch(repo: repoName, branchName: branch.name)
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("本地分支（\(locals.count)）")
                    Spacer()
                    Button("新建分支") { showsCreateBranch = true }
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                }
            }

            if !remotes.isEmpty {
                Section("远程分支（\(remotes.count)）") {
                    ForEach(remotes) { branch in
                        HStack {
                            Image(systemName: "cloud").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(branch.name).font(.subheadline.monospaced())
                                Text(branch.lastCommitSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            Section {
                if repo.remotes.isEmpty {
                    Text("尚未配置远程仓库")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(repo.remotes) { remote in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(remote.name).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(remote.authLabel)
                                    .font(.caption2)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.green)
                            }
                            Text(remote.url)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                HStack {
                    Text("远程仓库（HTTPS）")
                    Spacer()
                    Button("添加远程") { showsAddRemote = true }
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                }
            }

            Section("标签（Tags）") {
                if repo.tags.isEmpty {
                    Text("暂无标签")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(repo.tags) { tag in
                        HStack {
                            Image(systemName: "tag.fill").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tag.name).font(.subheadline.weight(.semibold))
                                Text("\(tag.commitHash) · \(tag.message)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: 储藏（Stash）

    private func stashSection(_ repo: GitRepositoryState) -> some View {
        List {
            Section {
                Button {
                    showsStashPrompt = true
                } label: {
                    Label("储藏当前工作区更改…", systemImage: "archivebox.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(repo.changes.filter { $0.status != .conflicted }.isEmpty)
            }

            Section("储藏栈（\(repo.stashes.count)）") {
                if repo.stashes.isEmpty {
                    Text("储藏栈为空")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(repo.stashes.enumerated()), id: \.element.id) { idx, entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("stash@{\(idx)}")
                                    .font(.caption.weight(.semibold).monospaced())
                                    .foregroundStyle(.tint)
                                Text("· \(entry.branch)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.relativeDate)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(entry.message)
                                .font(.subheadline.weight(.medium))
                            HStack(spacing: 8) {
                                Text("\(entry.changes.count) 个文件")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("应用") {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        model.gitStashApply(repo: repoName, stashID: entry.id, drop: false)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button("弹出") {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        model.gitStashApply(repo: repoName, stashID: entry.id, drop: true)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                Button(role: .destructive) {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        model.gitStashDrop(repo: repoName, stashID: entry.id)
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

// MARK: - 窄屏提交详情 / 冲突解决 / 仓库设置 Sheet

private struct CommitDetailSheet: View {
    let repoName: String
    let commit: GitCommit
    let onSelectFile: (GitCommitFile) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("提交信息") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(commit.message).font(.headline)
                        if !commit.body.isEmpty {
                            Text(commit.body).font(.subheadline).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Label(commit.shortHash, systemImage: "number")
                            Label(commit.author, systemImage: "person")
                            if commit.isSigned {
                                Label("SSH 签名已验证", systemImage: "checkmark.seal.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("变更文件（\(commit.files.count)）") {
                    if commit.files.isEmpty {
                        Text("此提交未包含文件差异")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(commit.files) { file in
                            let stats = file.stats
                            Button {
                                onSelectFile(file)
                            } label: {
                                HStack {
                                    Text(file.status.rawValue)
                                        .font(.caption.weight(.bold).monospaced())
                                        .foregroundStyle(file.status.tint)
                                        .frame(width: 22, height: 22)
                                        .background(file.status.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(Paths.name(of: file.relativePath)).foregroundStyle(.primary)
                                        Text(file.relativePath)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.head)
                                    }
                                    Spacer()
                                    Text("+\(stats.added) -\(stats.removed)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("提交 \(commit.shortHash)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct ConflictResolverSheet: View {
    let repoName: String
    let change: GitFileChange
    let onResolve: (ConflictResolution) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("检测到 1 处合并冲突，请选择要保留的版本：")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    block(title: "当前分支更改（HEAD）", text: change.conflictOurs ?? change.modifiedText, tint: .blue)
                    block(title: "传入分支更改（origin/main）", text: change.conflictTheirs ?? change.originalText, tint: .purple)

                    VStack(spacing: 10) {
                        Button { onResolve(.ours) } label: { Text("保留当前更改（HEAD）").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                        Button { onResolve(.theirs) } label: { Text("采用传入更改").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                        Button { onResolve(.both) } label: { Text("保留双方更改").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(18)
            }
            .navigationTitle("解决冲突 · \(change.fileName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func block(title: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(tint)
            Text(text)
                .font(.callout.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                }
        }
    }
}

private struct GitRepoSettingsSheet: View {
    let repoName: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let repo = model.gitRepos[repoName] {
                Form {
                    Section("提交身份") {
                        TextField("作者名", text: Binding(
                            get: { model.gitRepos[repoName]?.authorName ?? "" },
                            set: { model.gitRepos[repoName]?.authorName = $0 }
                        ))
                        TextField("邮箱", text: Binding(
                            get: { model.gitRepos[repoName]?.authorEmail ?? "" },
                            set: { model.gitRepos[repoName]?.authorEmail = $0 }
                        ))
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                    }

                    Section {
                        Toggle("启用 SSH 提交签名（CryptoKit）", isOn: Binding(
                            get: { model.gitRepos[repoName]?.sshSigningEnabled ?? true },
                            set: { model.gitRepos[repoName]?.sshSigningEnabled = $0 }
                        ))
                        LabeledContent("密钥指纹") {
                            Text(repo.sshKeyFingerprint)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } header: {
                        Text("安全与签名")
                    } footer: {
                        Text("使用安全隔区保管的 Ed25519 密钥按 SSH 格式对提交签名，不依赖 SSH 传输，HTTPS 推送同样可用。")
                    }
                }
                .navigationTitle("\(repoName) · 仓库设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
    }
}
