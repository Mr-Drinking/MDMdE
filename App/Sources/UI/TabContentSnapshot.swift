// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 页面的画面。一处拍（`TabContentSnapshotter.shoot`），两处用：
//   · 标签页总览的缩略图，进出总览时也用它盖在页面上（docs/safari-tabs.md「标签页总览」）。只要顶栏以下的内容区，缩到一半存着；
//   · 侧滑时垫在底下的上一页（`PagePicture`）。整页都要，全倍率。
// 只拍内容视图（起始页、编辑器、预览 WKWebView），不含悬浮的顶栏、标签条、底栏，直接取最近画好的一帧，不为它另外渲染。
// 系统的顶部边缘虚化画在顶栏后面那一截里。缩略图裁掉它，卡片顶部就不会有雾带，不用临时藏起虚化。

import ImageIO
import MarkdownCore
import UIKit
import UniformTypeIdentifiers

/// 页面在窗口里怎么摆，由外壳报给 `WorkspaceScreen.layout`。
struct PageLayout: Equatable {
    /// 整页在窗口里的位置，连同压在浮动边栏底下的部分（iPad）
    var whole = CGRect.null
    /// 其中看得见的部分
    var visible = CGRect.null
    /// 再去掉顶栏后面那一截，就是内容区。缩略图都裁成这一块，和总览的过渡对得上
    var content = CGRect.null
    /// 正文停在最顶时，上面让出多少：顶栏展开时的高度，加上横幅
    var topInset: CGFloat = 0
    var isDark = false
}

/// 拍下来的一页：看得见的那一块，全倍率。
struct PageShot {
    let image: UIImage
    /// 在窗口里的位置
    let frame: CGRect
    var isDark = false
    /// 内容区一个字都没画出来，或者这一页本来就是空的
    var isBlank = false
}

/// 标签页总览卡片上的那一张。
struct TabThumbnail {
    var image: UIImage
    /// 拍的是哪一页。标签页换了页就不拿它用；文稿改名、移走时跟着换（`WindowModel.rewriteWindowReferences`）
    var page: TabPage
    /// 深色还是浅色时拍的。不能一换深浅色就清掉：App 退到后台时系统会临时换一次，各拍一张多任务快照，
    /// 那样每切出去一次，卡片就全没了
    var isDark = false
}

enum TabContentSnapshotter {
    /// `views` 从左到右拼满整页（并排时是编辑区和预览）。返回 nil：有一块不在屏幕上，大小和页面对不上（正在转屏），或者系统说没画全。
    ///
    /// 位置按页面怎么摆来算，不看视图此刻在窗口里的哪儿：侧滑换页那一刻，这一页整个在屏幕外面，照样画得全
    /// （iOS 27.3 模拟器上编辑区、网页都和在屏幕上拍的一样，只有顶栏后面的虚化可能没有；真机**未验证**）。
    /// 半倍率不比全倍率快（iPhone 17e 模拟器都是 25 到 30 毫秒），所以只拍全倍率的，要小的再缩。
    static func shoot(_ views: [UIView], in layout: PageLayout) -> PageShot? {
        let width = views.reduce(0) { $0 + $1.bounds.width }, visible = layout.visible
        guard let scale = views.first?.traitCollection.displayScale, abs(width - layout.whole.width) < 1,
              visible.width > 40, visible.height > 40,
              views.allSatisfy({ $0.window != nil && !$0.isHidden && abs($0.bounds.height - layout.whole.height) < 1 }) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        // 用不着广色域，默认的每像素占 8 字节，大一倍
        format.preferredRange = .standard
        var isComplete = true, isBlank = false
        // 画布只有看得见的那一块：压在边栏底下的照常画进去，落在画布外面
        let image = UIGraphicsImageRenderer(bounds: visible, format: format).image { context in
            var x = layout.whole.minX
            for view in views {
                let place = CGRect(x: x, y: layout.whole.minY, width: view.bounds.width, height: view.bounds.height)
                isComplete = view.drawHierarchy(in: place, afterScreenUpdates: false) && isComplete
                isBlank = Self.isBlank(place.intersection(layout.content), in: context.cgContext, showing: visible) || isBlank
                x = place.maxX
            }
            // 并排时中间那条细线不在这两个视图里（`DocumentTabView.contentBody`）
            x = layout.whole.minX
            UIColor.separator.setFill()
            for view in views.dropLast() {
                x += view.bounds.width
                context.fill(CGRect(x: x, y: layout.whole.minY, width: 1 / scale, height: layout.whole.height), blendMode: .normal)
            }
        }
        // App 退到后台时系统会换一次深浅色，跟着重拍的那一张，网页已经不画了，拍到的是一片黑
        guard isComplete else { return nil }
        return PageShot(image: image, frame: visible, isDark: layout.isDark, isBlank: isBlank)
    }

    /// 留住整页此刻的画面，铺到 `page` 上。条件和 `shoot` 一样：每一块都在屏幕上，拼起来正好是一页。
    static func freeze(_ views: [UIView], onto page: UIView, in layout: PageLayout) -> Bool {
        let width = views.reduce(0) { $0 + $1.bounds.width }
        guard abs(width - layout.whole.width) < 1, views.allSatisfy({ $0.window != nil && !$0.isHidden && abs($0.bounds.height - layout.whole.height) < 1 })
        else { return false }
        var x: CGFloat = 0
        for view in views {
            guard let copy = view.snapshotView(afterScreenUpdates: false) else { return false }
            copy.frame.origin = CGPoint(x: x, y: 0)
            page.addSubview(copy)
            x += view.bounds.width
        }
        return true
    }

    /// `place` 这一块是不是从头到尾一个颜色。有字的页面看几行像素就知道了，整块空白才会看到底。
    private static func isBlank(_ place: CGRect, in context: CGContext, showing visible: CGRect) -> Bool {
        guard let data = context.data, context.bitsPerPixel == 32, !place.isEmpty else { return false }
        let scale = CGFloat(context.width) / visible.width
        let left = Int((place.minX - visible.minX) * scale), right = min(context.width, Int((place.maxX - visible.minX) * scale))
        let top = Int((place.minY - visible.minY) * scale), bottom = min(context.height, Int((place.maxY - visible.minY) * scale))
        guard left >= 0, top >= 0, right > left + 1, bottom > top else { return false }
        let first = data + top * context.bytesPerRow + left * 4, pixel = first.loadUnaligned(as: UInt32.self)
        for y in top..<bottom {
            let row = data + y * context.bytesPerRow + left * 4
            // 每个像素都和它右边那个一样，整行就是一个颜色
            guard row.loadUnaligned(as: UInt32.self) == pixel, memcmp(row, row + 4, (right - left - 1) * 4) == 0 else { return false }
        }
        return true
    }

    /// 只要内容区那一块当缩略图。裁出来的和原图共用一份内存，还是全倍率，留着以前要缩小（`shrunk`）。
    static func thumbnail(of shot: PageShot, page: TabPage, in region: CGRect) -> TabThumbnail {
        var thumbnail = TabThumbnail(image: shot.image, page: page, isDark: shot.isDark)
        let part = shot.frame.intersection(region), scale = shot.image.scale
        guard part.width > 40, part.height > 40 else { return thumbnail }
        // 往里取整：边上那一行像素可能只画了一半，留着就是一条灰线
        func pixels(_ points: CGFloat, _ rule: FloatingPointRoundingRule) -> CGFloat { (points * scale).rounded(rule) }
        let left = pixels(part.minX - shot.frame.minX, .up), top = pixels(part.minY - shot.frame.minY, .up)
        let right = pixels(part.maxX - shot.frame.minX, .down), bottom = pixels(part.maxY - shot.frame.minY, .down)
        if let cropped = shot.image.cgImage?.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)) {
            thumbnail.image = UIImage(cgImage: cropped, scale: scale, orientation: .up)
        }
        return thumbnail
    }

    /// 缩到一半，不低于 1 倍：卡片宽约为屏宽的三到四成，这个精度够用，内存是原来的四分之一。在后台缩，不占主线程。
    @concurrent nonisolated static func shrunk(_ image: UIImage) async -> UIImage? {
        let scale = max(1, image.scale / 2)
        guard scale < image.scale, let source = image.cgImage else { return image }
        let width = Int((image.size.width * scale).rounded()), height = Int((image.size.height * scale).rounded())
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map { UIImage(cgImage: $0, scale: scale, orientation: .up) }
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
        guard thumbnail.page.documentPath != nil else { return remove(tab) }
        let page = thumbnail.page, image = thumbnail.image, isDark = thumbnail.isDark
        queue.async {
            guard let data = Self.heic(image) else { return }
            self.files.save(data, tab: tab, page: page, isDark: isDark)
        }
    }

    func remove(_ tab: UUID) {
        queue.async { self.files.remove(tab: tab) }
    }

    func rename(_ tab: UUID, from old: TabPage, to new: TabPage) {
        queue.async { self.files.rename(tab: tab, from: old, to: new) }
    }

    /// 取这些标签页停在这一页时的画面，解好码再交回来，画的时候不占主线程。
    func load(_ tabs: [UUID: TabPage]) async -> [UUID: TabThumbnail] {
        await withCheckedContinuation { done in
            queue.async(qos: .userInitiated, flags: .enforceQoS) {
                var found: [UUID: TabThumbnail] = [:]
                for (tab, item) in self.files.items(for: tabs) {
                    guard let page = tabs[tab], let image = UIImage(contentsOfFile: item.url.path)?.preparingForDisplay() else { continue }
                    found[tab] = TabThumbnail(image: image, page: page, isDark: item.isDark)
                }
                done.resume(returning: found)
            }
        }
    }

    /// 只留这些标签页此刻停的那一页，上次没删干净的、换了账号的都清掉。
    func keepOnly(_ tabs: [UUID: TabPage]) {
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
