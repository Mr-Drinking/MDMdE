// 原型里的假工作区：三个工作区，几篇带相对链接的文稿。

enum SampleData {
    static let workspaces = [
        Workspace(name: "我的小说", kind: "本机"),
        Workspace(name: "MDMdE", kind: "Git"),
        Workspace(name: "随笔", kind: "iCloud"),
    ]

    static let recent = [
        "我的小说/第一章.md",
        "MDMdE/docs/scope.md",
    ]

    static let files: [String: String] = [
        "我的小说/README.md": """
        # 我的小说

        长篇写作的工作区。正文在根目录，资料放在「资料」文件夹里。

        - [写作计划](写作计划.md)
        - [第一章](第一章.md)
        """,
        "我的小说/写作计划.md": """
        # 写作计划

        ## 进度

        - [x] 人物小传
        - [ ] 第一章初稿
        - [ ] 第二章初稿

        ## 备忘

        每章控制在**一万字**以内。
        """,
        "我的小说/第一章.md": """
        # 第一章　初到北平

        民国二十四年的秋天，**沈先生**第一次走进胡同口的茶馆。

        他想起[人物小传](资料/人物小传.md)里写过的那位掌柜，又翻了翻[访谈记录](资料/访谈记录.md)。

        ## 一

        茶馆里坐满了人，*说书先生*刚刚开场。

        ## 二

        天黑以后，他沿着前门大街往南走。
        """,
        "我的小说/第二章.md": """
        # 第二章

        （待写）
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
        """,
        "我的小说/资料/地图/北平.md": """
        # 北平地图笔记

        - 前门
        - 大栅栏
        - 琉璃厂
        """,
        "MDMdE/README.md": """
        # MDMdE

        iOS 与 iPadOS 上的 Markdown 写作编辑器。范围见 [scope](docs/scope.md)。
        """,
        "MDMdE/docs/scope.md": """
        # 范围

        逐项列出需求、做法和目前的状态。技术决策见 [decisions](decisions.md)。
        """,
        "MDMdE/docs/decisions.md": """
        # 技术决策记录

        ## ADR-006 主界面与标签页

        照着 Safari 的行为自己画。
        """,
        "MDMdE/docs/research/apple_platform.md": """
        # Apple platform notes

        Safari tab UI and document-tab APIs.
        """,
        "MDMdE/docs/research/preview_and_language_service.md": """
        # Preview and language service

        markdown-it, KaTeX, Mermaid.
        """,
        "随笔/2026-12-01.md": """
        # 十二月一日

        下雪了。
        """,
        "随笔/读书笔记.md": """
        # 读书笔记

        ## 《城南旧事》

        *冬阳，童年，骆驼队。*
        """,
    ]
}
