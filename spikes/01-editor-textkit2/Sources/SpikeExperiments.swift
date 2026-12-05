// 实验 01 的临时试验代码，回答 README「要回答的问题」第 11、14、15、16 题（以及选做的第 6、10 题）。
// 只为观察系统行为，不是正式实现的写法；结论写在 docs/decisions.md 和本实验的 README。
//
// 用法：工具栏的「实验」菜单切换各项设置；也可以用启动参数预设（模拟器上用 xcrun simctl launch 传）：
//   -spikeSample experiments           打开「实验用例」
//   -spikeLinkMode none|display|storage 第 14 题：链接属性加在哪里
//   -spikeReadOnly YES                 第 14 题：对照组，文本视图不可编辑
//   -spikeLinkPrimaryNil YES           第 14 题：点按链接时代理返回 nil（不执行默认动作）
//   -spikeSelect "“重点”"              第 6 题：打开样例后选中第一处这段文字
//   -spikeCJKFallback system|pingFangSC|language  第 11 题：汉字的回退方式
//   -spikeLineNumbers YES              打开行号
//   -AppleLanguages "(en)"             第 11 题：只改本 App 的语言（不动模拟器的系统语言）
// 记录打印到控制台，同时追加到 App 文稿目录里的 spike-log.txt：
//   cat "$(xcrun simctl get_app_container booted io.github.mr-drinking.mdmde.spike.EditorSpike data)/Documents/spike-log.txt"

import UIKit
import CoreText

// MARK: 记录

enum SpikeLog {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("spike-log.txt")

    static func write(_ message: String) {
        print(message)
        let line = Data((message + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }
}

// MARK: 设置

/// 第 14 题：链接属性（.link）加在哪里。
enum LinkAttributeMode: String, CaseIterable {
    /// 不加，原型原来的样子
    case none
    /// 只加在显示副本上（内容存储代理返回的段落），文本存储仍是纯文本。这是 ADR-002 允许的位置。
    case display
    /// 加在文本存储上。违反 ADR-002，只作对照：看系统的链接交互是不是只认文本存储里的属性。
    case storage

    var title: String {
        switch self {
        case .none: "不加链接属性"
        case .display: "加在显示副本上"
        case .storage: "加在文本存储上（对照）"
        }
    }
}

/// 第 11 题：汉字用哪个回退字体。
enum CJKFallback: String, CaseIterable {
    /// 不指定，用系统按语言给的默认回退顺序
    case system
    /// 每个字体的回退列表（cascadeList）里放苹方简体（粗细 CoreText 会按原字体配）
    case pingFangSC
    /// 字体不变，只给显示副本标上语言 zh-Hans（.languageIdentifier）
    case language

    var title: String {
        switch self {
        case .system: "系统默认回退"
        case .pingFangSC: "回退列表首位放苹方简体"
        case .language: "标注语言 zh-Hans"
        }
    }
}

struct SpikeOptions: Equatable {
    /// 默认不加：加在显示副本上对系统的链接交互没有作用（第 14 题的结论），只在对照时打开
    var linkMode: LinkAttributeMode = .none
    var cjkFallback: CJKFallback = .system

    /// 启动参数（-spikeLinkMode 等）给的初值
    static var launchDefaults: SpikeOptions {
        let defaults = UserDefaults.standard
        var options = SpikeOptions()
        if let raw = defaults.string(forKey: "spikeLinkMode"), let mode = LinkAttributeMode(rawValue: raw) { options.linkMode = mode }
        if let raw = defaults.string(forKey: "spikeCJKFallback"), let mode = CJKFallback(rawValue: raw) { options.cjkFallback = mode }
        return options
    }
}

// 第 11 题的第三种做法用 Foundation 的 .languageIdentifier（iOS 15 起，BCP-47 语言代码）。
// 它的原始值是 "NSLanguage"，与 CoreText 的 kCTLanguageAttributeName 是同一个属性（2026-12-06 在 Mac 上打印确认，App 启动时也记一次）。

// MARK: 第 11、15、10 题：字形落在哪个字体上

enum GlyphProbe {
    /// 简体、繁体、日文字形不同的字
    static let regionalSample = "直骨角这令今户刃写次化将关"

    /// 用 CoreText 排一行字，列出每一段实际用到的字体（回退之后的）、字体矩阵的倾斜量和宽度。
    /// TextKit 2 内部也用 CoreText 排版，同样的属性应当得到同样的回退结果；是否完全一致没有验证，所以另外截图对照。
    static func describeRuns(_ string: String, attributes: [NSAttributedString.Key: Any]) -> String {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        let ns = string as NSString
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        let parts = runs.map { run -> String in
            let range = CTRunGetStringRange(run)
            let text = ns.substring(with: NSRange(location: range.location, length: range.length))
            let runAttributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
            guard let value = runAttributes[.font] else { return "「\(text)」→ ?" }
            let font = unsafeBitCast(value as AnyObject, to: CTFont.self)
            let name = CTFontCopyPostScriptName(font) as String
            let skew = CTFontGetMatrix(font).c + CTRunGetTextMatrix(run).c
            let width = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
            return "「\(text)」→ \(name)" + (skew != 0 ? "（倾斜 \(String(format: "%.3f", skew))）" : "")
                + String(format: " 宽 %.2f", width)
        }
        let total = CTLineGetTypographicBounds(line, nil, nil, nil)
        return parts.joined(separator: "；") + String(format: "　整行宽 %.2f", total)
    }

    /// 系统给这个字体的默认回退列表（按本进程的首选语言），列出前几项的名字。
    static func defaultCascade(of font: UIFont, limit: Int = 6) -> String {
        let ctFont = unsafeBitCast(font, to: CTFont.self)
        let list = CTFontCopyDefaultCascadeListForLanguages(ctFont, nil) as? [CTFontDescriptor] ?? []
        return list.prefix(limit).map { descriptor in
            (CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String) ?? "?"
        }.joined(separator: ", ")
    }
}

// MARK: 第 16 题：剪贴板里有什么

enum PasteboardProbe {
    static func dump(reason: String) {
        let pasteboard = UIPasteboard.general
        SpikeLog.write("第 16 题：剪贴板（\(reason)）changeCount=\(pasteboard.changeCount) types=\(pasteboard.types)")
        for (index, item) in pasteboard.items.enumerated() {
            for (type, value) in item.sorted(by: { $0.key < $1.key }) {
                SpikeLog.write("  [\(index)] \(type)：\(describe(value))")
            }
        }
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case let string as String:
            return "字符串，\((string as NSString).length) 个 UTF-16 单元：\(String(string.prefix(600)).debugDescription)"
        case let data as Data:
            return "数据，\(data.count) 字节：\(String(decoding: data.prefix(800), as: UTF8.self).debugDescription)"
        case let attributed as NSAttributedString:
            var keys = Set<String>()
            attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attributes, _, _ in
                keys.formUnion(attributes.keys.map(\.rawValue))
            }
            return "属性字符串，长 \(attributed.length)，属性：\(keys.sorted())"
        default:
            return "\(type(of: value))：\(String(describing: value).prefix(300))"
        }
    }
}

// MARK: 实验用例

/// 每节对应 README「要回答的问题」的一题。在 App 里现场生成，不改 samples 文件夹（别的实验也用那些样例）。
enum ExperimentSample {
    static let name = "experiments"

    static let text = #"""
    # 实验用例

    这份文字由 App 现场生成。每节对应实验 01 的一题。

    ## 第 14 题：链接

    点按、长按这个链接：[苹果的文本视图文档](https://developer.apple.com/documentation/uikit/uitextview)。

    行首的链接：[Example](https://example.com/) 后面还有字。

    ## 第 11 题：字形

    直骨角这令今户刃写次化将关

    **直骨角这令今户**

    ## 第 15 题：斜体

    *中文 English 混排*

    *English only*

    *纯中文的强调*

    <em>标签里的中文 English</em>

    ## 第 16 题：剪贴板

    这是**加粗**、*斜体*、~~删除线~~、`行内代码`和[链接](https://example.com/)。

    ```swift
    let code = "代码块"
    ```

    ## 第 6 题：格式栏

    选中“重点”点加粗，再选中普通词语点加粗。

    ## 第 8 题：列表

    - 第一项
    - 第二项

    1. 有序第一项

    - [ ] 任务

    ## 第 10 题：间距与表格

    中文English混排123数字

    | 名称 | 说明 |
    | --- | --- |
    | 中文 | English |
    | 混排mixed | 对齐 |

    """#
}
