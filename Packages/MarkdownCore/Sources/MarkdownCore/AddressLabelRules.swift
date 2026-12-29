// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 地址胶囊里一行（图标、目录、文件名）怎么分宽（`AddressBarView.swift` 的 `AddressLabelLayout`）。
///
/// 文件名先排，剩下的给目录。放不下时省略开头，先省目录的；目录截完连「…」和两个字都不剩的，整个不写。
///
/// SwiftUI 会拿算出的总宽再排一遍，两遍要分得一样。第二遍少了目录的话，整行仍按带目录的宽度居中，看得见的字就偏左。
public enum AddressLabelRules {
    /// 图标和文字之间的间距。
    static let iconSpacing = 6.0
    /// 比较放不放得下时的容差：3x 屏上的宽度带 1/3 点的小数，相加再减回去会差 `1e-14`。
    /// 只用在比较上。量文字时照实给，系统文字自己容得下这点误差，多给了会多排出字来（docs/pitfalls/layout-and-sizing.md）。
    static let roundingTolerance = 1e-3
    /// 文件名差不到半点的算放得下：收起时给的宽度乘过缩放比又除回来。
    static let nameFitTolerance = 0.5
    /// 截短的目录至少要有行高的几倍宽：行高约是字号的一又三分之一倍，两倍多一点正好是「…」、两个字和斜杠。
    static let minimumTruncatedFolderHeightRatio = 2.4

    /// 从左到右是图标、目录、文件名。
    public struct Layout: Equatable, Sendable {
        public let folderWidth: Double
        public let nameWidth: Double
        /// 文件名从哪里开始，目录的右边缘也在这里。
        public let nameX: Double
        public var totalWidth: Double { nameX + nameWidth }
    }

    /// - Parameters:
    ///   - availableWidth: 此刻最多排多宽，不限就给 `.infinity`。
    ///   - expandedWidth: 顶栏收着、正在收时，展开的话最多排多宽。目录写不写、截到哪个字都照它定；不给就照 `availableWidth`。
    ///   - nameWidth: 文件名完整排开的宽度。
    ///   - folderWidth: 目录完整排开、再乘过 `folderFraction` 的宽度，没有目录就不给。
    ///   - folderFraction: 目录留几成宽，1 是展开，0 是收起。
    ///   - fitFolder: 目录最多给这么宽（乘过 `folderFraction`）时，实际排出来多宽。
    ///   - fitName: 文件名最多给这么宽时，实际排出来多宽。
    public static func layout(
        availableWidth: Double,
        expandedWidth: Double? = nil,
        iconWidth: Double,
        nameWidth: Double,
        nameHeight: Double,
        folderWidth: Double?,
        folderFraction: Double,
        fitFolder: (Double) -> Double,
        fitName: (Double) -> Double
    ) -> Layout {
        let textX = iconWidth + iconSpacing
        var folder = 0.0
        if let folderWidth, folderFraction > 0 {
            let room = (expandedWidth ?? availableWidth) - textX - nameWidth
            let minimum = nameHeight * minimumTruncatedFolderHeightRatio
            if room + roundingTolerance >= folderWidth / folderFraction {
                folder = folderWidth
            } else if room + roundingTolerance >= minimum {
                // 一个字一个字地截，截完可能就不够宽了。第二遍照截完的宽度算，会判成不写，所以这一遍就不写
                let truncated = fitFolder(room * folderFraction)
                if truncated / folderFraction + roundingTolerance >= minimum { folder = truncated }
            }
        }
        let nameX = textX + folder, left = max(0, availableWidth - nameX)
        return Layout(folderWidth: folder, nameWidth: left < nameWidth - nameFitTolerance ? fitName(left) : nameWidth, nameX: nameX)
    }
}
