// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 标签页内容截图：总览卡片上的缩略图，进出总览时也用它盖在页面上（docs/safari-tabs.md「标签页总览」）：
//   · 只截内容视图（起始页、编辑器、预览 WKWebView），不含悬浮的顶栏、标签条、底栏；
//   · 顶栏后面那一截直接不截：系统的顶部边缘虚化画在这一截里，裁掉它，卡片顶部就不会有雾带，
//     不用临时藏起虚化，也不用为此同步渲染，任何时候都直接取最近画好的一帧
//     （虚化的渐隐会不会越过这一截，未在真机验证）；
//   · 按屏幕倍率的一半渲染，不低于 1 倍：卡片宽约为屏宽的三到四成，这个精度够用，内存约为全倍率的四分之一。

import ImageIO
import MarkdownCore
import UIKit
import UniformTypeIdentifiers

/// 截图结果。
struct TabContentSnapshot {
    let image: UIImage
    /// 截下的那块区域（已裁掉顶栏后面那一截）在窗口坐标里的位置
    let frameInWindow: CGRect
    /// 深色还是浅色时拍的
    var isDark = false
}

/// 标签页总览卡片上的那一张。
struct TabThumbnail {
    let image: UIImage
    /// 拍的是哪一页。标签页换了页就不拿它用；文稿改名、移走时跟着换（`WindowModel.rewriteWindowReferences`）
    var page: TabPage
    /// 深色还是浅色时拍的。不能一换深浅色就清掉：App 退到后台时系统会临时换一次，各拍一张多任务快照，
    /// 那样每切出去一次，卡片就全没了
    var isDark = false
}

enum TabContentSnapshotter {
    /// 截取 `view` 当前的画面，裁掉顶部 `topInset` 那一截（顶栏、标签条和状态栏后面的留白，边缘虚化就画在这里）
    /// 和底部 `bottomInset` 那一截。返回 nil：视图不在屏幕上，裁完太小，或者系统说没画全。
    static func capture(_ view: UIView, croppingTop topInset: CGFloat, bottom bottomInset: CGFloat = 0) -> TabContentSnapshot? {
        let bounds = view.bounds
        let cropTop = min(max(0, topInset), bounds.height)
        let cropBottom = min(max(0, bottomInset), bounds.height - cropTop)
        let captureRect = CGRect(
            x: bounds.minX,
            y: bounds.minY + cropTop,
            width: bounds.width,
            height: bounds.height - cropTop - cropBottom
        )
        guard view.window != nil,
              !view.isHidden,
              captureRect.width > 40,
              captureRect.height > 40
        else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, view.traitCollection.displayScale * 0.5)
        format.opaque = true
        // 缩略图用不着广色域，默认的每像素占 8 字节，大一倍
        format.preferredRange = .standard
        // 画布只覆盖裁剪后的区域：整个视图照常画进去，顶上那一截落在画布外面
        let renderer = UIGraphicsImageRenderer(bounds: captureRect, format: format)
        var isComplete = false
        let image = renderer.image { _ in
            isComplete = view.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        // App 退到后台时系统会换一次深浅色，跟着重拍的那一张，网页已经不画了，拍到的是一片黑
        guard isComplete else { return nil }
        return TabContentSnapshot(
            image: image, frameInWindow: view.convert(captureRect, to: nil),
            isDark: view.traitCollection.userInterfaceStyle == .dark
        )
    }

    /// 并排显示时，把编辑器和预览两张图按各自在窗口里的位置左右拼起来（两边裁掉的高度可能差几点，按实际位置对齐）。
    static func sideBySide(_ left: TabContentSnapshot, _ right: TabContentSnapshot) -> TabContentSnapshot {
        let union = left.frameInWindow.union(right.frameInWindow)
        let top = max(left.frameInWindow.minY, right.frameInWindow.minY)
        let bottom = min(left.frameInWindow.maxY, right.frameInWindow.maxY)
        let frame = CGRect(x: union.minX, y: top, width: union.width, height: bottom - top)
        guard frame.width > 1, frame.height > 1 else { return left }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(left.image.scale, 1)
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: frame.size, format: format).image { _ in
            for part in [left, right] {
                part.image.draw(in: CGRect(
                    x: part.frameInWindow.minX - frame.minX,
                    y: part.frameInWindow.minY - frame.minY,
                    width: part.frameInWindow.width,
                    height: part.frameInWindow.height
                ))
            }
        }
        return TabContentSnapshot(image: image, frameInWindow: frame, isDark: left.isDark)
    }

    /// 裁成内容区那一块（窗口坐标）。iPad 的页面铺到浮动边栏底下，那一截是空的；编辑区和预览顶上的留白差几点，也在这里对齐。
    /// 顶上有横幅时页面整个往下让了一截，那一截用 `background`（页面的底色）补上：不补的话图往上错一截，进出总览时字会跳。
    static func thumbnail(of snapshot: TabContentSnapshot, page: TabPage, in region: CGRect, background: UIColor) -> TabThumbnail {
        let style: UIUserInterfaceStyle = snapshot.isDark ? .dark : .light
        let color = background.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        return TabThumbnail(image: image(of: snapshot, in: region, background: color), page: page, isDark: snapshot.isDark)
    }

    private static func image(of snapshot: TabContentSnapshot, in region: CGRect, background: UIColor) -> UIImage {
        let image = snapshot.image, frame = snapshot.frameInWindow
        let part = frame.intersection(region)
        guard part.width > 40, part.height > 40 else { return image }
        // 往里取整：按半倍率拍，边上那一行像素可能只画了一半，留着就是一条灰线
        func pixels(_ points: CGFloat, _ rule: FloatingPointRoundingRule) -> CGFloat { (points * image.scale).rounded(rule) }
        let left = pixels(part.minX - frame.minX, .up), top = pixels(part.minY - frame.minY, .up)
        let right = pixels(part.maxX - frame.minX, .down), bottom = pixels(part.maxY - frame.minY, .down)
        guard let cropped = image.cgImage?.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)) else { return image }
        let result = UIImage(cgImage: cropped, scale: image.scale, orientation: .up), gap = part.minY - region.minY
        guard gap > 1 else { return result }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width: result.size.width, height: result.size.height + gap)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            background.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            result.draw(at: CGPoint(x: 0, y: gap))
        }
    }
}

// MARK: - 磁盘上的那一份

/// 主窗口的缩略图存一份在缓存文件夹里：重开 App 以后，还没去看过的标签页也有画面（照 Safari）。
/// 编码、读写都在后台，按交代的先后一件件做。
nonisolated final class TabThumbnailDisk: Sendable {
    private let files: TabThumbnailFiles
    private let queue = DispatchQueue(label: "TabThumbnailDisk", qos: .utility)

    init(folder: URL) { files = TabThumbnailFiles(folder: folder) }

    /// 起始页的不存：它的内容老在变，照现状画的替身更准。
    func save(_ thumbnail: TabThumbnail, tab: UUID) {
        guard let document = thumbnail.page.documentPath else { return remove(tab) }
        let image = thumbnail.image, isDark = thumbnail.isDark
        queue.async {
            guard let data = Self.heic(image) else { return }
            self.files.save(data, tab: tab, document: document, isDark: isDark)
        }
    }

    func remove(_ tab: UUID) {
        queue.async { self.files.remove(tab: tab) }
    }

    func rename(_ tab: UUID, from old: String, to new: String) {
        queue.async { self.files.rename(tab: tab, from: old, to: new) }
    }

    /// 取这些标签页停在这一篇时的画面，解好码再交回来，画的时候不占主线程。
    func load(_ tabs: [UUID: String]) async -> [UUID: TabThumbnail] {
        await withCheckedContinuation { done in
            queue.async(qos: .userInitiated, flags: .enforceQoS) {
                var found: [UUID: TabThumbnail] = [:]
                for (tab, item) in self.files.items(for: tabs) {
                    guard let document = tabs[tab], let image = UIImage(contentsOfFile: item.url.path)?.preparingForDisplay() else { continue }
                    found[tab] = TabThumbnail(image: image, page: .document(document), isDark: item.isDark)
                }
                done.resume(returning: found)
            }
        }
    }

    /// 只留这些标签页此刻停的那一页，上次没删干净的、换了账号的都清掉。
    func keepOnly(_ tabs: [UUID: String]) {
        queue.async { self.files.keepOnly(tabs) }
    }

    private static func heic(_ image: UIImage) -> Data? {
        let data = NSMutableData()
        guard let picture = image.cgImage,
              let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
