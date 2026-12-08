// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿页：承载保活的模块化 TextKit 2 编辑器、外部修改冲突横幅、真实 GFM 预览（含双向同步滚动与字号一致）与宽屏并排。

import MarkdownCore
import SwiftUI

struct DocumentTabView: View {
    let tabID: UUID
    let path: String
    let chromeTopInset: CGFloat
    let chromeBottomInset: CGFloat
    let scrollIndicatorTopInset: CGFloat
    let scrollIndicatorBottomInset: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
    let onScrollChromeUpdate: (_ deltaY: CGFloat, _ isAtTop: Bool) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    private var display: DocDisplay {
        model.tabs.first(where: { $0.id == tabID })?.display ?? .edit
    }

    private var surfaceBackground: Color {
        if colorScheme == .dark && model.editorPreferences.usesOLEDBlack {
            return .black
        }
        return Color(.systemBackground)
    }

    var body: some View {
        if let session = model.documentSession(for: path) {
            DocumentSessionContentView(
                session: session,
                path: path,
                display: display,
                isRegularWidth: horizontalSizeClass == .regular,
                surfaceBackground: surfaceBackground,
                chromeTopInset: chromeTopInset,
                chromeBottomInset: chromeBottomInset,
                scrollIndicatorTopInset: scrollIndicatorTopInset,
                scrollIndicatorBottomInset: scrollIndicatorBottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea,
                onScrollChromeUpdate: onScrollChromeUpdate
            )
        } else {
            ContentUnavailableView(
                "找不到文稿",
                systemImage: "doc.questionmark",
                description: Text("文件可能已被移动或外部文件夹需要重新授权。")
            )
            .background(surfaceBackground.ignoresSafeArea())
        }
    }
}

private struct DocumentSessionContentView: View {
    let session: DocumentSession
    let path: String
    let display: DocDisplay
    let isRegularWidth: Bool
    let surfaceBackground: Color
    let chromeTopInset: CGFloat
    let chromeBottomInset: CGFloat
    let scrollIndicatorTopInset: CGFloat
    let scrollIndicatorBottomInset: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
    let onScrollChromeUpdate: (_ deltaY: CGFloat, _ isAtTop: Bool) -> Void

    @Environment(AppModel.self) private var model
    @State private var previewInitialLine: Double = 0

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if let error = session.loadError {
                    ContentUnavailableView("打开失败", systemImage: "exclamationmark.triangle", description: Text(error))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !session.isLoaded {
                    ProgressView("正在打开文稿…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    contentBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if session.hasExternalConflict {
                externalConflictBanner
                    .padding(.top, topSafeArea + chromeTopInset)
            }
        }
        .background(surfaceBackground.ignoresSafeArea())
        .onAppear {
            wireEditorCallbacks()
            previewInitialLine = session.editorController.currentTopLine
        }
        .onChange(of: path) { _, _ in
            wireEditorCallbacks()
        }
        .onChange(of: display) { oldDisplay, newDisplay in
            if oldDisplay == .edit && (newDisplay == .preview || newDisplay == .split) {
                let currentLine = session.editorController.currentTopLine
                previewInitialLine = currentLine
                session.liveTopLine = currentLine
                session.previewScrolledLine = nil
            } else if oldDisplay == .preview && newDisplay == .edit {
                if let line = session.previewScrolledLine {
                    session.editorController.scrollToZeroBasedLine(Int(line.rounded(.down)), animated: false)
                    session.previewScrolledLine = nil
                }
            }
        }
        .onChange(of: session.normalizationNotice) { _, notice in
            if let notice {
                model.showToast(notice)
                session.normalizationNotice = nil
            }
        }
    }

    private func wireEditorCallbacks() {
        session.editorController.onScrollChromeUpdate = { deltaY, isAtTop in
            onScrollChromeUpdate(deltaY, isAtTop)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch display {
        case .edit:
            editorSurface
                .transition(.opacity)
        case .preview:
            previewSurface(syncLine: nil)
                .transition(.opacity)
        case .split:
            if isRegularWidth {
                HStack(spacing: 0) {
                    editorSurface
                    Divider()
                    previewSurface(syncLine: session.liveTopLine)
                }
                .transition(.opacity)
            } else {
                previewSurface(syncLine: nil)
                    .transition(.opacity)
            }
        }
    }

    private var editorSurface: some View {
        EditorHostView(
            editorController: session.editorController,
            preferences: model.editorPreferences,
            chromeTopInset: topSafeArea + chromeTopInset,
            chromeBottomInset: bottomSafeArea + chromeBottomInset,
            scrollIndicatorTopInset: scrollIndicatorTopInset,
            scrollIndicatorBottomInset: scrollIndicatorBottomInset
        )
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private func previewSurface(syncLine: Double?) -> some View {
        GFMPreviewWebView(
            markdown: session.currentText,
            revision: session.textRevision,
            documentDirectoryURL: session.fileURL.deletingLastPathComponent(),
            initialLine: previewInitialLine,
            syncTargetLine: syncLine,
            bodyFontSize: model.editorPreferences.resolvedBodyPointSize,
            topContentInset: topSafeArea + chromeTopInset + 4,
            bottomContentInset: bottomSafeArea + chromeBottomInset,
            scrollIndicatorTopInset: scrollIndicatorTopInset,
            scrollIndicatorBottomInset: scrollIndicatorBottomInset,
            usesOLEDBlack: model.editorPreferences.usesOLEDBlack,
            theme: model.editorPreferences.theme,
            onOpenLink: { href in
                model.openMarkdownLink(href, fromDocument: path)
            },
            onScrollToLine: { line in
                if display == .preview {
                    session.previewScrolledLine = line
                }
            },
            onScrollChromeUpdate: { deltaY, isAtTop in
                onScrollChromeUpdate(deltaY, isAtTop)
            },
            onRegisterSnapshotProvider: { provider in
                session.previewSnapshotProvider = provider
            }
        )
        .ignoresSafeArea(.container, edges: [.top, .bottom])
    }

    private var externalConflictBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("文件已在外部被修改")
                    .font(.subheadline.weight(.semibold))
                Text("为避免丢失未保存内容，请选择保留当前编辑或重新载入磁盘版本。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("重新载入") {
                session.resolveConflictByReloadingDisk()
                model.showToast("已重新载入磁盘版本")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("保留本地") {
                Task {
                    await session.resolveConflictByKeepingLocal()
                    model.showToast("已保存当前编辑版本")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(Color.orange.opacity(0.12).allowsHitTesting(false))
    }
}
