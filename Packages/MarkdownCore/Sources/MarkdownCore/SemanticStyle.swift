// 语义化样式的参数。关键规则：开启行号时标题不放大字号（只加粗、着色），关闭行号时才按级别放大。

public struct SemanticStyle: Equatable, Sendable {

    public var showsLineNumbers: Bool
    /// 关闭行号时各级标题的字号倍数（一到六级）
    public var headingScales: [Double]

    public init(showsLineNumbers: Bool = false,
                headingScales: [Double] = [1.6, 1.4, 1.25, 1.1, 1.0, 1.0]) {
        self.showsLineNumbers = showsLineNumbers
        self.headingScales = headingScales
    }

    /// 某一级标题相对正文的字号倍数。
    public func headingScale(level: Int) -> Double {
        if showsLineNumbers { return 1.0 }
        guard level >= 1 else { return 1.0 }
        return headingScales[min(level, headingScales.count) - 1]
    }

    /// 标题是否加粗：两种模式下都加粗，行号模式靠它与正文区分。
    public var headingIsBold: Bool { true }
}
