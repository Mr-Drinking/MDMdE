// 原型里的样例数据：四个工作区（含本机、两个 Git 仓库、iCloud），用于验证多工作区文件树、
// 相对链接引用、输入路径直达与多仓库 Git 工作台。

import Foundation

enum SampleData {
    static let workspaces: [Workspace] = [
        Workspace(name: "我的小说", kind: .local),
        Workspace(name: "MDMdE", kind: .git),
        Workspace(name: "技术博客", kind: .git),
        Workspace(name: "随笔", kind: .iCloud),
    ]

    static let initialFavorites: [String] = [
        "我的小说/第一章.md",
        "MDMdE/docs/scope.md",
        "技术博客/posts/swiftui-liquid-glass.md",
    ]

    static let initialRecent: [String] = [
        "我的小说/第一章.md",
        "MDMdE/docs/safari-tabs.md",
        "我的小说/资料/人物小传.md",
        "技术博客/posts/swiftui-liquid-glass.md",
    ]

    static let files: [String: String] = [
        "我的小说/README.md": """
        # 我的小说

        长篇写作的工作区。正文在根目录，资料放在「资料」文件夹里。

        - [写作计划](写作计划.md)
        - [第一章](第一章.md)
        - [第二章](第二章.md)
        """,
        "我的小说/写作计划.md": """
        # 写作计划

        ## 进度

        - [x] [人物小传](资料/人物小传.md)
        - [x] [访谈记录](资料/访谈记录.md)
        - [ ] [第一章初稿](第一章.md)
        - [ ] [第二章初稿](第二章.md)

        ## 备忘

        每章控制在**一万字**以内，尽量保持节奏紧凑。
        """,
        "我的小说/第一章.md": """
        # 第一章　初到北平

        民国二十四年的秋天，**沈先生**第一次走进胡同口的茶馆。

        他想起[人物小传](资料/人物小传.md)里写过的那位掌柜，又翻了翻[访谈记录](资料/访谈记录.md)与[北平地图](资料/地图/北平.md)。

        ## 一　茶馆

        茶馆里坐满了人，*说书先生*刚刚开场。窗外落着细雨，炭炉上的铜壶微微作响。

        ## 二　前门大街

        天黑以后，他沿着前门大街往南走，准备在[写作计划](写作计划.md)里补上这一段伏笔。
        """,
        "我的小说/第二章.md": """
        # 第二章　旧书摊

        琉璃厂的书摊收得早，[第一章](第一章.md)里提到的那本线装书仍压在木箱底。

        > 参看 [北平地图笔记](资料/地图/北平.md)。
        """,
        "我的小说/资料/人物小传.md": """
        # 人物小传

        ## 沈先生

        三十出头，留过洋，说话慢。出场见[第一章](../第一章.md)。

        ## 王掌柜

        茶馆的掌柜，记性好，认得胡同里每一户人家。
        """,
        "我的小说/资料/访谈记录.md": """
        # 访谈记录

        2026 年 11 月，与胡同里的老住户聊了一下午。

        > 那时候的茶馆，一天到晚都有人。

        相关章节：[第一章](../第一章.md)。
        """,
        "我的小说/资料/地图/北平.md": """
        # 北平地图笔记

        - 前门
        - 大栅栏
        - 琉璃厂

        引用：[第一章](../../第一章.md) · [第二章](../../第二章.md)
        """,
        "MDMdE/README.md": """
        # MDMdE（斟酌）

        iOS / iPadOS 27 上的原生 Markdown 写作编辑器。

        - [功能范围](docs/scope.md)
        - [主界面与标签页设计](docs/safari-tabs.md)
        - [技术决策记录](docs/decisions.md)
        """,
        "MDMdE/docs/scope.md": """
        # 范围

        逐项列出需求、做法和目前的状态。

        技术决策见 [decisions](decisions.md)，主界面设计见 [safari-tabs](safari-tabs.md)。
        """,
        "MDMdE/docs/safari-tabs.md": """
        # 主界面与标签页设计

        ## 起始页

        始终处于标签页体系。没有打开文稿或新建标签页时显示「斟酌」欢迎页，包含启动、收藏与最近。

        ## 导航与搜索

        - 顶部搜索/地址栏支持输入完整或相对路径直达文档。
        - 底栏 `<` `>` 支持路径上一级、历史文稿与相邻标签页三种模式。

        ## Git 工作台

        以独立标签页承载，参考 VS Code 与 Xed-Editor。详情见 [decisions](decisions.md)。
        """,
        "MDMdE/docs/decisions.md": """
        # 技术决策记录

        ## ADR-005 Git 集成

        使用 libgit2（HTTPS + SSH 签名），交互界面以独立标签页形式提供。

        ## ADR-006 主界面与标签页

        纯 SwiftUI 优先，标签条采用原生 Liquid Glass 组合，标签页总览照抄 Safari（不含分组）。
        """,
        "MDMdE/docs/research/apple_platform.md": """
        # Apple platform notes

        Safari tab UI, Liquid Glass toolbars, and iOS 27.2 SwiftUI capabilities.
        """,
        "MDMdE/docs/research/preview_and_language_service.md": """
        # Preview and language service

        markdown-it, KaTeX, Mermaid, and vscode-markdown-languageservice in JSContext.
        """,
        "技术博客/README.md": """
        # 技术博客

        个人技术写作仓库，由 Git 管理发布。

        - [iOS 27 SwiftUI Liquid Glass 实战](posts/swiftui-liquid-glass.md)
        - [TextKit 2 中文排版笔记](posts/textkit2-cjk.md)
        """,
        "技术博客/posts/swiftui-liquid-glass.md": """
        # iOS 27 SwiftUI Liquid Glass 实战

        使用 `GlassEffectContainer` 与 `matchedGeometryEffect` 可以用很少的代码做出流畅的原生玻璃态切换。

        ## 核心原则

        1. 优先使用系统工具栏与原生分栏。
        2. 避免在 UIKit 导航栏外层叠写定宽自定义视图。
        """,
        "技术博客/posts/textkit2-cjk.md": """
        # TextKit 2 中文排版笔记

        正文与代码块使用同一固定行高，中文不做伪斜体，并只对受影响段落重新着色。
        """,
        "随笔/2026-12-01.md": """
        # 十二月一日

        今年冬天第一场雪落得很安静。
        """,
        "随笔/读书笔记.md": """
        # 读书笔记

        ## 《城南旧事》

        *冬阳，童年，骆驼队。*
        """,
    ]
}
