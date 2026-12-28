// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// v0.1.3 审计第一节三条 P0 的界面回归测试。按中文无障碍标签找控件：改文案要同步改这里。
//   · iPad 横屏：弹键盘、开查找、再进并排预览不闪退；
//   · 同一篇文稿反复开关并排、预览标签页不闪退，不多出标签页；
//   · iPad 竖屏轻点正文后正文还在；
//   · 新建文稿后立刻改名：新名字的文稿里有刚输入的字，旧名字不会复活；收尾左滑删除，确认框开着时列表不少行，确认后不闪退；
//   · 滑动按钮只归滑的那一行：子文件夹、根文件夹的按钮都不渗到下面的行上。
// iPad 用例在 iPhone 上运行时跳过；改名、滑动按钮的用例两种设备都跑。

import XCTest

/// UI 测试共用的小工具。
enum MDMdEUITestSupport {
    /// 窄屏把常驻文件面板拉到中等高度；宽屏打开边栏。
    @MainActor
    static func showFileList(_ app: XCUIApplication) {
        let showSidebar = app.buttons["显示边栏"]
        if showSidebar.exists && showSidebar.isHittable {
            showSidebar.tap()
            sleep(1)
            return
        }
        if app.buttons["隐藏边栏"].exists {
            return
        }
        // 从常驻文件面板的拖动条往上拖。刚装好第一次启动时，拖一下可能没反应，按「＋」点不点得到判断拉起来没有
        let grabber = app.buttons["表单控制柄"].firstMatch
        let add = app.buttons["添加"].firstMatch
        for _ in 0..<3 {
            let startY = grabber.waitForExistence(timeout: 2) ? grabber.frame.midY : app.frame.height - 60
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: startY))
            // 拉到全高：中等高度时列表下半截在屏幕外，靠下的文稿滑不到
            let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.08))
            start.press(forDuration: 0.1, thenDragTo: end)
            sleep(1)
            if add.exists && add.isHittable { return }
        }
        XCTFail("文件面板没有拉起来")
    }

    /// 回到只有一个起始页标签的状态。
    /// 按结果判断清没清成：模拟器忙的时候，长按偶尔被当成轻点，菜单没弹，直接进了总览。没清成就收起总览再来，
    /// 几次都不成当场报错，不带着上一条用例的标签页往下跑。
    @MainActor
    static func resetToStartPage(_ app: XCUIApplication) {
        let tabs = app.buttons["标签页"].firstMatch
        guard tabs.waitForExistence(timeout: 3) else {
            XCTFail("找不到「标签页」按钮，没法回到起始页")
            return
        }
        // 刚启动时起始页可能还没画出来，先等一下；停在文稿上时白等 1 秒
        let startPage = app.buttons["打开文件夹…"].firstMatch
        func isReset() -> Bool { tabs.value as? String == "1个" && startPage.waitForExistence(timeout: 1) }
        for _ in 0..<3 {
            if isReset() { return }
            tabs.press(forDuration: 1.0)
            // 只有一个标签页时菜单里没有「关闭所有N个标签页」
            let close = app.buttons.matching(NSPredicate(format: "label MATCHES '关闭(所有[0-9]+个)?标签页'"))
            if close.firstMatch.waitForExistence(timeout: 2) {
                let closeAll = close.matching(NSPredicate(format: "label BEGINSWITH '关闭所有'")).firstMatch
                (closeAll.exists ? closeAll : close.firstMatch).tap()
                sleep(1)
            } else if let done = hittableButton("完成", in: app, timeout: 1) {
                done.tap()
                sleep(1)
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            }
        }
        XCTAssertTrue(isReset(), "没能回到只有一个起始页的状态，还有\(tabs.value as? String ?? "？")标签页")
    }

    /// 同名按钮里点得到的那一个。iPad 用屏幕键盘时，格式条把和键盘快捷栏重复的「撤销」「隐藏键盘」藏了起来（`FormatAccessoryBar`），
    /// 藏起来的仍在界面树里：按名字直接找会报「不止一个」，取第一个又正好是藏起来的那个。
    @MainActor
    static func hittableButton(_ labels: String..., in app: XCUIApplication, timeout: TimeInterval = 3) -> XCUIElement? {
        let buttons = app.buttons.matching(NSPredicate(format: "label IN %@", labels))
        let deadline = Date(timeIntervalSinceNow: timeout)
        repeat {
            if let found = buttons.allElementsBoundByIndex.first(where: { $0.isHittable }) { return found }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        return nil
    }

    /// 从「更多」打开设置，返回那一页的列表。它是一页，不是表单：边栏、文件面板的列表也在界面树里，要按标识找。
    @MainActor
    @discardableResult
    static func openSettings(_ app: XCUIApplication) -> XCUIElement {
        let page = app.collectionViews["settingsPage"].firstMatch
        // 上次停在设置上的，重开还在
        if page.exists { return page }
        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        more.tap()
        guard let settings = hittableButton("设置", in: app) else {
            XCTFail("「更多」里应有「设置」")
            return page
        }
        settings.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 4), "应打开设置页")
        return page
    }

    /// 在设置里点开头写着 `row` 的一行进下一级，等它出来。`title`：那一级在地址栏里的名字，和行上写的一样就不用给。
    @MainActor
    static func enterSettings(_ row: String, titled title: String? = nil, in app: XCUIApplication) {
        let page = app.collectionViews["settingsPage"].firstMatch, bar = app.otherElements["sheetControlBar"].firstMatch
        let button = page.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", row)).firstMatch
        // 列表铺到底栏后面，刚露头的那一行还压在底栏下面
        let bottom = bar.exists ? bar.frame.minY : app.frame.maxY
        for _ in 0..<12 where !(button.exists && button.isHittable && button.frame.maxY < bottom) {
            // 慢慢拖，不带惯性：小屏幕上一甩就滑过头，那一行又从上面出去了
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                .press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        button.tap()
        let name = title ?? row
        let address = app.buttons.matching(
            NSPredicate(format: "label == %@ OR (label BEGINSWITH '设置，' AND label ENDSWITH %@)", "设置，\(name)", "/\(name)")
        ).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 4), "应进到「\(name)」")
    }

    /// 在设置页从第一行卡片往下 380pt 处慢慢右滑到头。列表铺到 iPad 的边栏底下，按它的宽度算，起手点会落在边栏上。
    @MainActor
    static func swipeBackInSettings(in app: XCUIApplication) {
        let anchor = app.collectionViews["settingsPage"].firstMatch.cells.firstMatch
        let start = anchor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 380))
        let distance = app.frame.maxX - anchor.frame.minX - 40
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: distance, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 1)
    }

    /// 用「<」离开设置：一级一级退出来，最后回到打开它的那一页，设置跟着关掉。
    @MainActor
    static func closeSettings(_ app: XCUIApplication) {
        let page = app.collectionViews["settingsPage"].firstMatch
        for _ in 0..<6 where page.exists {
            guard let back = hittableButton("返回", in: app) else { return XCTFail("设置页上「返回」应该点得到") }
            back.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(page.waitForNonExistence(timeout: 4), "设置应关掉")
    }

    /// 总览的「新建标签页」「完成」里在屏幕上的那一个。竖屏手机把横屏用的顶栏停在屏幕上沿外面（`TabOverviewView`），
    /// 旁白读不到它，这里按名字找却会先找到它。
    @MainActor
    static func overviewButton(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate { element, _ in
            guard let element = element as? XCUIElementAttributes else { return false }
            return element.label == label && element.frame.minY >= 0
        }).firstMatch
    }

    /// 在文件列表里打开名字包含 name 的文稿。
    @MainActor
    @discardableResult
    static func openDocument(named name: String, in app: XCUIApplication) -> Bool {
        showFileList(app)
        var cell = app.cells.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        if !cell.waitForExistence(timeout: 2) {
            let workspace = app.staticTexts["斟酌笔记"].firstMatch
            if workspace.waitForExistence(timeout: 2) {
                workspace.tap()
                sleep(1)
            }
            cell = app.cells.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        }
        guard cell.waitForExistence(timeout: 3) else { return false }
        cell.tap()
        sleep(2)
        return true
    }
}

final class MDMdERegressionTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launchApp(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        sleep(2)
        return app
    }

    @MainActor
    private func requireRegularWidth(_ app: XCUIApplication) throws {
        // 这几条是审计里 iPad 的 P0。手机横屏也有边栏按钮，但只有 375pt 高，列表靠下的文稿加载不出来，不在这里测
        if UIDevice.current.userInterfaceIdiom != .pad {
            throw XCTSkip("这条用例只在 iPad 上有意义")
        }
        // 宽屏才有边栏按钮；iPad 窗口被缩窄时没有
        let sidebarToggle = app.buttons.matching(NSPredicate(format: "label == '显示边栏' OR label == '隐藏边栏'")).firstMatch
        if !sidebarToggle.waitForExistence(timeout: 3) {
            throw XCTSkip("这条用例只在 iPad 宽屏上有意义")
        }
    }

    /// 审计第一节第 1 条：iPad 横屏，弹键盘、开查找、收键盘、滚动，再点预览进并排，不能闪退。
    @MainActor
    func testIPadLandscapeSplitPreviewAfterKeyboardAndFindDoesNotCrash() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp()
        try requireRegularWidth(app)
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))

        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 4))
        textView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        sleep(1)

        app.buttons["更多"].firstMatch.tap()
        // iPad 上菜单栏「编辑」里也有一个「查找和替换」，取「更多」菜单弹出的那个（第一个）
        let find = app.buttons["查找和替换"].firstMatch
        if find.waitForExistence(timeout: 2) {
            find.tap()
            sleep(1)
        }
        MDMdEUITestSupport.hittableButton("隐藏键盘", in: app, timeout: 1)?.tap()
        textView.swipeUp()
        sleep(1)

        // 向上滑动会收起顶栏。此时「预览」还在无障碍树里，但点不到。
        let pill = app.buttons["展开地址栏与工具栏"].firstMatch
        if pill.exists && pill.isHittable { pill.tap() }
        let preview = app.buttons["预览"].firstMatch
        XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 3))
        preview.tap()
        sleep(3)

        XCTAssertEqual(app.state, .runningForeground, "进入并排预览后 App 不应退出")
        XCTAssertTrue(app.textViews.firstMatch.exists, "并排时编辑区应仍在")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 4), "并排时预览应出现")
    }

    /// 四张同名起始页按标签页 ID 区分。长按出菜单后跨行拖到末尾，再从末尾拖回首位。
    @MainActor
    func testOverviewReordersAcrossRowsAndKeepsSelection() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        let overview = app.buttons["标签页"].firstMatch
        let add = MDMdEUITestSupport.overviewButton("新建标签页", in: app)
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overviewTab.'"))

        func openOverview() {
            XCTAssertTrue(overview.waitForExistence(timeout: 5))
            // 按坐标点，不问 `isHittable`：iPad 上从总览回来以后，它常说「标签页」点不到，其实手指、旁白都点得到（docs/pitfalls/tabs-and-overview.md）
            overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 5))
        }

        for _ in 1..<4 {
            openOverview()
            add.tap()
            XCTAssertTrue(add.waitForNonExistence(timeout: 5))
        }
        openOverview()
        let ids = cards.allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(ids.count, 4)
        XCTAssertEqual(Set(ids).count, 4)
        XCTAssertTrue(app.buttons[ids[3]].isSelected)

        func drag(from source: Int, to destination: Int) {
            let start = cards.element(boundBy: source).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            let end = cards.element(boundBy: destination).coordinate(
                withNormalizedOffset: CGVector(dx: source < destination ? 0.7 : 0.25, dy: 0.45)
            )
            start.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }

        drag(from: 0, to: 3)
        XCTAssertEqual(cards.allElementsBoundByIndex.map(\.identifier), [ids[1], ids[2], ids[3], ids[0]])
        XCTAssertTrue(app.buttons[ids[3]].isSelected)
        drag(from: 3, to: 0)
        XCTAssertEqual(cards.allElementsBoundByIndex.map(\.identifier), ids)
        XCTAssertTrue(app.buttons[ids[3]].isSelected)

        app.buttons[ids[0]].tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 5))
        openOverview()
        XCTAssertTrue(app.buttons[ids[0]].isSelected)
    }

    /// 竖屏手机开着总览时，常驻面板是它的底栏：从胶囊中间、从「完成」上往上拖都不动，文件列表出不来。收起总览以后照常拉得起来。
    @MainActor
    func testOverviewBarCannotBeDraggedUp() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let overview = app.buttons["标签页"].firstMatch, files = app.buttons["本地工作区"].firstMatch
        let done = MDMdEUITestSupport.overviewButton("完成", in: app)
        XCTAssertTrue(overview.wait(for: \.isHittable, toEqual: true, timeout: 5))
        try XCTSkipUnless(app.otherElements["sheetControlBar"].exists, "这条用例只在窄屏上有意义")
        func dragUp(from start: XCUICoordinate) {
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -400)), withVelocity: .fast, thenHoldForDuration: 0.3)
        }
        overview.tap()
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let resting = done.frame, center = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: resting.midY))
        for start in [center, done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))] {
            dragUp(from: start)
            sleep(1)
            XCTAssertTrue(done.isHittable, "总览还开着")
            XCTAssertEqual(done.frame.midY, resting.midY, accuracy: 1, "底栏被拖上去了")
            XCTAssertFalse(files.isHittable, "露出了文件列表")
        }
        done.tap()
        XCTAssertTrue(overview.wait(for: \.isHittable, toEqual: true, timeout: 5))
        dragUp(from: center)
        XCTAssertTrue(files.wait(for: \.isHittable, toEqual: true, timeout: 5), "收起总览以后面板拉不起来了")
    }

    /// 动画没走完再点切换按钮，当场掉头：连点两下「标签页」回到页面，连点两下「完成」总览还开着。
    /// 两下只隔几毫秒，第二下还送到同一个按钮上，所以两个按钮做的都得是「开着就收、收着就开」。
    @MainActor
    func testTappingTheToggleTwiceTurnsBack() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        let overview = app.buttons["标签页"].firstMatch, page = app.buttons["打开文件夹…"].firstMatch
        let done = MDMdEUITestSupport.overviewButton("完成", in: app)
        func center(of button: XCUIElement) -> XCUICoordinate { button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }
        center(of: overview).doubleTap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "连点两下「标签页」，停在了总览里")
        XCTAssertTrue(page.isHittable)
        center(of: overview).tap()
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5))
        center(of: done).doubleTap()
        sleep(1)
        XCTAssertTrue(done.isHittable, "连点两下「完成」，总览收起来了")
    }

    /// 总览的两个按钮长按出菜单（照 Safari）：「＋」列出最近关闭的标签页，点一个就重新打开、回到那一页；「完成」关掉全部，写明有几个。
    @MainActor
    func testOverviewButtonsHaveMenus() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "欢迎使用斟酌", in: app))
        let overview = app.buttons["标签页"].firstMatch
        let add = MDMdEUITestSupport.overviewButton("新建标签页", in: app), done = MDMdEUITestSupport.overviewButton("完成", in: app)
        func openOverview() {
            XCTAssertTrue(overview.waitForExistence(timeout: 5))
            overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5))
        }
        openOverview()
        add.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        openOverview()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overviewTab.' AND label BEGINSWITH '欢迎使用斟酌'")).firstMatch
        card.press(forDuration: 1)
        let close = app.buttons["关闭标签页"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        close.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 4))
        sleep(1)

        add.press(forDuration: 1)
        XCTAssertTrue(app.staticTexts["最近关闭的标签页"].waitForExistence(timeout: 3))
        snap("overview-add-menu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '欢迎使用斟酌'")).firstMatch.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "重新打开以后应到那一页")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 4))

        // 上一条用例留下的起始页还能后退的话，前面打开文稿会另开一页，数目不写死
        let count = try XCTUnwrap(overview.value as? String)
        openOverview()
        done.press(forDuration: 1)
        let closeAll = app.buttons["关闭所有\(count)标签页"].firstMatch
        XCTAssertTrue(closeAll.waitForExistence(timeout: 3), app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: "|"))
        snap("overview-done-menu")
        closeAll.tap()
        XCTAssertTrue(app.buttons["打开文件夹…"].firstMatch.waitForExistence(timeout: 5), "全关掉以后回到起始页")
        XCTAssertEqual(overview.value as? String, "1个")
    }

    /// 旁白用手指点得到总览里的东西。总览垫在页面那一层下面，那一层光是看不见不够，还要不接触摸、对旁白隐藏，
    /// 不然点「完成」念的是底下的「标签页」（iPad；手机的「完成」在面板里，不会挡住）。
    @MainActor
    func testVoiceOverReachesTheOverviewByTouch() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "欢迎使用斟酌", in: app))
        // 先进总览再开旁白：旁白开着时连点两下，「标签页」时常只闪一下，总览没打开（iPhone 17e 模拟器，8 遍里有 3 遍）
        app.buttons["标签页"].firstMatch.tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overviewTab.' AND isSelected == true")).firstMatch
        XCTAssertTrue(card.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let title = card.label, done = MDMdEUITestSupport.overviewButton("完成", in: app)
        // 断言失败时用例当场中断，`defer` 不会执行，旁白就一直开着，后面的用例全都点不准
        let voiceOver = XCUIDevice.shared.voiceOverService
        addTeardownBlock { @MainActor in try? voiceOver.disable() }
        try voiceOver.enable()
        // 按坐标点：对着 iPad 总览的「完成」直接 `tap()`，焦点不动（iOS 27.3 模拟器）。
        // iPhone 13 mini 的画面是缩小了显示的（按 1125 点阵画，屏幕只有 1080），模拟器里的旁白没把这一层换算回来，
        // 越靠下偏得越多，点「完成」会落到它上面 30pt 处。这里先反着乘回去，别的机型是 1
        let env = ProcessInfo.processInfo.environment
        let pixels = env["SIMULATOR_MAINSCREEN_WIDTH"].flatMap(Double.init), scale = env["SIMULATOR_MAINSCREEN_SCALE"].flatMap(Double.init)
        let shrink = if let pixels, let scale { pixels / scale / app.frame.width } else { 1.0 }
        // 卡片点两回：旁白一打开自己就会念一样东西，念过「完成」又念回卡片，才说明焦点是跟着手指走的
        for (element, name) in [(card, title), (done, "完成"), (card, title)] {
            let center = CGPoint(x: element.frame.midX / shrink, y: element.frame.midY / shrink)
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: center.x, dy: center.y)).tap()
            var spoken = ""
            let deadline = Date(timeIntervalSinceNow: 5)
            repeat {
                Thread.sleep(forTimeInterval: 0.3)
                spoken = (try? voiceOver.currentSpeech().utterance) ?? ""
            } while !spoken.contains(name) && Date() < deadline
            XCTAssertTrue(spoken.contains(name), "点了“\(name)”，念的是“\(spoken)”")
        }
    }

    /// 审计第十节第 3 部分：同一篇文稿反复开关并排，不能闪退。
    /// 「在新标签页预览」关掉回到原来那一页；并排就在这个标签页里，从头到尾不多出标签页（作者报的）。
    @MainActor
    func testTogglingPreviewsOfTheSameDocument() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp(arguments: ["-mdmde_previewMode_v1", "auto"])
        try requireRegularWidth(app)
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "CJK强调测试.md", in: app))

        let preview = app.buttons["预览"].firstMatch, exitPreview = app.buttons["退出预览"].firstMatch
        let web = app.webViews.firstMatch, editor = app.textViews.firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        let before = tabCount(app)
        for round in 1...3 {
            preview.press(forDuration: 1.0)
            let newTabPreview = app.buttons["在新标签页预览"].firstMatch
            XCTAssertTrue(newTabPreview.waitForExistence(timeout: 2))
            newTabPreview.tap()
            XCTAssertTrue(exitPreview.waitForExistence(timeout: 3))
            XCTAssertEqual(tabCount(app), before + 1, "第\(round)次")
            exitPreview.tap()
            XCTAssertTrue(preview.waitForExistence(timeout: 3))
            XCTAssertEqual(tabCount(app), before, "第\(round)次")
        }
        for round in 1...4 {
            preview.tap()
            XCTAssertTrue(web.waitForExistence(timeout: 4))
            XCTAssertTrue(editor.exists, "并排时编辑区还在")
            XCTAssertEqual(tabCount(app), before, "并排第\(round)次")
            exitPreview.tap()
            XCTAssertTrue(web.waitForNonExistence(timeout: 3), "只剩编辑区")
            XCTAssertEqual(tabCount(app), before, "并排第\(round)次")
        }
        XCTAssertEqual(app.state, .runningForeground, "来回切换后 App 不应退出")
        XCTAssertTrue(editor.exists)
    }

    @MainActor
    private func tabCount(_ app: XCUIApplication) -> Int {
        (app.buttons["标签页"].firstMatch.value as? String).flatMap { Int($0.dropLast()) } ?? 0
    }

    /// 往下滚只收顶栏、底栏不动；转屏、回前台后顶栏展开；小胶囊上下的空白也能点开（竖屏、横屏）。
    @MainActor
    func testScrollChromeRestoresAfterRotationAndForeground() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp()
        let bar = app.otherElements["sheetControlBar"].firstMatch
        guard bar.waitForExistence(timeout: 3) else {
            throw XCTSkip("这条用例需要手机的竖屏底栏")
        }
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "10万字长文.md", in: app))
        let editor = app.textViews.firstMatch
        let pill = app.buttons["展开地址栏与工具栏"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))

        dragPage(in: app, x: 0.5, towardEnd: true)
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(bar.exists, "往下滚时底栏不收")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["预览"].firstMatch.waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: false, timeout: 4))

        dragPage(in: app, x: 0.5, towardEnd: true)
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: false, timeout: 4))

        // 小胶囊的点按区（读到的 frame）有 44pt 高，看得见的胶囊只有 30pt：点胶囊上下的空白也能展开
        for dy in [0.95, 0.05] as [CGFloat] {
            dragPage(in: app, x: 0.5, towardEnd: true)
            XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: true, timeout: 4))
            XCTAssertGreaterThanOrEqual(pill.frame.height, 44)
            pill.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
            XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: false, timeout: 4), "竖屏点小胶囊的点按区（dy = \(dy)）应展开顶栏")
        }

        // 横屏（修复重构计划 2B）：顶栏第一行中线在 y = 30，收起后的顶栏 49pt 高。44pt 点按区要整个落在顶栏里，
        // 按胶囊居中会伸出顶栏下沿 3pt，点那一截穿到正文
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["预览"].firstMatch.waitForExistence(timeout: 5))
        for dy in [0.95, 0.05] as [CGFloat] {
            dragPage(in: app, x: 0.75, towardEnd: true)
            XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: true, timeout: 4))
            XCTAssertGreaterThanOrEqual(pill.frame.height, 44)
            pill.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)).tap()
            XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: false, timeout: 4), "横屏点小胶囊的点按区（dy = \(dy)）应展开顶栏")
        }
    }

    @MainActor
    func testPreviewDefaultIsOmittedFromNarrowMenu() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(arguments: ["-mdmde_previewMode_v1", "auto"])
        guard app.otherElements["sheetControlBar"].firstMatch.waitForExistence(timeout: 3) else {
            throw XCTSkip("这条用例需要手机的竖屏底栏")
        }
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertFalse(app.buttons["预览"].firstMatch.isEnabled)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))
        let preview = app.buttons["预览"].firstMatch
        preview.press(forDuration: 1)
        let newTab = app.buttons["在新标签页预览"].firstMatch
        XCTAssertTrue(newTab.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["在当前标签页预览"].exists)

        // 停在预览标签页上，长按没有可选的，轻点照样退出，回到原来那一页（菜单是空的，按钮不能跟着失灵）
        let exitPreview = app.buttons["退出预览"].firstMatch, before = tabCount(app)
        for round in 1...2 {
            if round > 1 { preview.press(forDuration: 1) }
            XCTAssertTrue(newTab.waitForExistence(timeout: 3))
            newTab.tap()
            XCTAssertTrue(exitPreview.waitForExistence(timeout: 3))
            XCTAssertEqual(tabCount(app), before + 1, "第\(round)次")
            exitPreview.tap()
            XCTAssertTrue(preview.waitForExistence(timeout: 3))
            XCTAssertEqual(tabCount(app), before, "第\(round)次")
        }
    }

    /// 打字时底栏收起，收起键盘后回到原位；往下滚时底栏留在原位，只收顶栏。
    @MainActor
    func testBottomBarHidesWhileTypingAndStaysWhenScrolling() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let bar = app.otherElements["sheetControlBar"].firstMatch
        guard bar.waitForExistence(timeout: 3) else {
            throw XCTSkip("这条用例需要手机的竖屏底栏")
        }
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "10万字长文.md", in: app))
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let grabber = app.buttons["表单控制柄"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 4))
        let restingY = grabber.frame.midY

        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.2)).tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 4), "开始打字时底栏应收起")
        let endEditing = app.buttons.matching(
            NSPredicate(format: "label == '隐藏键盘' OR label == '完成'")
        ).firstMatch
        XCTAssertTrue(endEditing.waitForExistence(timeout: 5))
        endEditing.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "收起键盘后底栏应回来")
        XCTAssertTrue(grabber.waitForExistence(timeout: 3))
        sleep(1)
        XCTAssertEqual(grabber.frame.midY, restingY, accuracy: 1)

        dragPage(in: app, x: 0.55, towardEnd: true)
        XCTAssertTrue(app.buttons["展开地址栏与工具栏"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(bar.exists, "往下滚时底栏不收")
        XCTAssertEqual(grabber.frame.midY, restingY, accuracy: 1)
    }

    @MainActor
    func testBothPanesDriveChromeAndSplitIsOmittedFromWideMenu() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launchApp(arguments: ["-mdmde_previewMode_v1", "auto"])
        try requireRegularWidth(app)
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))
        let preview = app.buttons["预览"].firstMatch
        preview.press(forDuration: 1)
        XCTAssertTrue(app.buttons["在当前标签页预览"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["并排预览（宽屏）"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.9)).tap()
        preview.tap()
        let webView = app.webViews.firstMatch
        let editor = app.textViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 5))
        XCTAssertTrue(editor.exists)

        let pill = app.buttons["展开地址栏与工具栏"].firstMatch
        for pane in [editor, webView] {
            dragPage(in: pane, x: 0.66, towardEnd: true)
            XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: true, timeout: 4), "往下滚应收起顶栏")
            dragPage(in: pane, x: 0.66, towardEnd: false)
            XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: false, timeout: 4), "往回滚应展开顶栏")
        }
    }

    @MainActor
    private func dragPage(in element: XCUIElement, x: CGFloat, towardEnd: Bool) {
        let upper = element.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.33))
        let lower = element.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.70))
        let start = towardEnd ? lower : upper
        let end = towardEnd ? upper : lower
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 300, thenHoldForDuration: 0.1)
    }

    /// 在页面上横着滑，比例坐标。从屏幕边缘起手时 x 取 0 或 1。
    /// 先按住 0.02 秒：这里发的触摸不带系统的屏幕边缘标记，落下就滑的话，边缘手势根本不识别。
    /// 要滑得慢、滑得远：这里发的拖动松手前会急刹，快了、短了都会弹回来，系统导航也一样（`MarkdownCore.PageSwipeRules.turnsPage`）。
    @MainActor
    private func swipePage(in app: XCUIApplication, fromX: CGFloat, toX: CGFloat, y: CGFloat = 0.5) {
        let edge: CGFloat = fromX == 0 ? 1 : fromX == 1 ? -1 : 0
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: fromX, dy: y)).withOffset(CGVector(dx: edge, dy: 0))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: toX, dy: y))
        start.press(forDuration: 0.02, thenDragTo: end, withVelocity: 300, thenHoldForDuration: 0)
        sleep(1)
    }

    /// 在正文上往右滑一整下。iPad 的边栏开着时左半边不是正文，从右半边起手。
    @MainActor
    private func swipeBack(in app: XCUIApplication, y: CGFloat = 0.5) {
        swipePage(in: app, fromX: app.buttons["隐藏边栏"].exists ? 0.55 : 0.12, toX: 0.97, y: y)
    }

    /// 整页右滑返回，照系统导航的做法：从正文中间往右滑回到上一页，上下滚不受影响；左右屏幕边缘照旧返回、前进。
    /// 横屏再来一遍，左缘滑出来的不能是边栏。横屏时手指刚落到边缘、速度还是 0 系统就来问，这种触摸这里发不出来，
    /// 由 `PageSwipeRulesTests` 守着。
    @MainActor
    func testSwipingRightAnywhereOnThePageGoesBack() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        let editor = app.textViews.firstMatch, startPage = app.buttons["打开文件夹…"].firstMatch
        XCTAssertTrue(startPage.waitForExistence(timeout: 3), "要从起始页开始，上一页才是起始页")
        // 前进要落在起始页的说明文字上滑：在「最近项目」的一行上横着划，抬手算点了那一行，也会打开文稿
        let slogan = app.staticTexts["字斟句酌，纯Markdown写作。"].firstMatch
        func swipeForward() { swipePage(in: app, fromX: 1, toX: 0.1, y: slogan.frame.midY / app.frame.height) }
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "10万字长文.md", in: app))
        XCTAssertTrue(editor.waitForExistence(timeout: 5))

        // 上下滚照常，不被当成返回
        dragPage(in: app, x: 0.6, towardEnd: true)
        XCTAssertTrue(app.buttons["展开地址栏与工具栏"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 4), "正文应能往下滚")
        XCTAssertTrue(editor.exists)
        // 往左滑不前进也不返回
        swipePage(in: app, fromX: 0.9, toX: 0.1)
        XCTAssertTrue(editor.exists)

        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            let name = orientation == .portrait ? "竖屏" : "横屏"
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            swipeBack(in: app)
            XCTAssertTrue(startPage.waitForExistence(timeout: 3), "\(name)从正文中间右滑应返回起始页")
            swipeForward()
            XCTAssertTrue(editor.waitForExistence(timeout: 3), "\(name)从右边缘左滑应前进回文稿")
            // iPad 的边栏开着时，屏幕左边缘是边栏的，不归页面
            guard !app.buttons["隐藏边栏"].exists else { continue }
            swipePage(in: app, fromX: 0, toX: 0.9)
            XCTAssertTrue(startPage.waitForExistence(timeout: 3), "\(name)从左边缘右滑应返回起始页")
            XCTAssertFalse(app.buttons["隐藏边栏"].exists, "\(name)有上一页时，左边缘滑不该拉出边栏")
            swipeForward()
            XCTAssertTrue(editor.waitForExistence(timeout: 3))
        }
    }

    /// 新开的标签页没有可退的（作者定）：从正文、从左边缘往右滑，页面都不动，不关自己。竖屏手机从左边缘也拉不出边栏，那里没有文件列表，
    /// 拉出来是一块盖住页面的白板。
    @MainActor
    func testANewTabStaysPutWhenSwipedBack() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(arguments: ["-mdmde_previewMode_v1", "inPlace"])
        let editor = app.textViews.firstMatch, web = app.webViews.firstMatch
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "欢迎使用斟酌.md", in: app))
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        // 只看多了、少了几个：起始页前面要是还有别的页，打开的文稿会另开一个标签页（`BrowserTab.isEmptyStartPage`）
        let before = tabCount(app)
        app.buttons["预览"].firstMatch.press(forDuration: 1)
        let newTab = app.buttons["在新标签页预览"].firstMatch
        XCTAssertTrue(newTab.waitForExistence(timeout: 3))
        newTab.tap()
        XCTAssertTrue(web.waitForExistence(timeout: 8))
        sleep(1)
        XCTAssertEqual(tabCount(app), before + 1)

        let address = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "欢迎使用斟酌.md")).firstMatch
        let isPhone = app.otherElements["sheetControlBar"].firstMatch.exists
        for fromX in isPhone ? [CGFloat(0.12), 0, 0] : [0.55] {
            swipePage(in: app, fromX: fromX, toX: 0.97)
            XCTAssertTrue(web.exists, "从\(fromX)处")
            XCTAssertEqual(tabCount(app), before + 1, "从\(fromX)处")
            XCTAssertTrue(address.isHittable, "从\(fromX)处：页面上不该盖着东西")
        }
    }

    /// 「打开文稿和设置时」改成替换当前标签页：打开的文稿、设置都在这一页里，右滑退得回来；改回新建标签页，设置另开一个。
    @MainActor
    func testOpeningReplacesTheCurrentTabWhenAsked() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "欢迎使用斟酌.md", in: app))
        let editor = app.textViews.firstMatch, page = app.collectionViews["settingsPage"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let before = tabCount(app)
        func choose(_ title: String) {
            MDMdEUITestSupport.openSettings(app)
            MDMdEUITestSupport.enterSettings("标签页", in: app)
            let row = page.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 3), title)
            row.tap()
            snap("tab-settings")
            MDMdEUITestSupport.closeSettings(app)
        }
        choose("替换当前标签页")
        XCTAssertEqual(tabCount(app), before, "设置关掉了")
        MDMdEUITestSupport.openSettings(app)
        XCTAssertEqual(tabCount(app), before, "设置也替换")
        MDMdEUITestSupport.swipeBackInSettings(in: app)
        XCTAssertTrue(page.waitForNonExistence(timeout: 4), "右滑退得回来")
        XCTAssertTrue(editor.exists)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "CJK强调测试.md", in: app))
        XCTAssertEqual(tabCount(app), before)
        swipeBack(in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "欢迎使用斟酌.md")).firstMatch.waitForExistence(timeout: 4))

        choose("新建标签页")
        MDMdEUITestSupport.openSettings(app)
        XCTAssertEqual(tabCount(app), before + 1)
        MDMdEUITestSupport.closeSettings(app)
        XCTAssertEqual(tabCount(app), before)
    }

    /// 设置往下翻也收起顶栏（作者定），往回翻展开；点小胶囊也展开，不离开这一级。
    @MainActor
    func testSettingsCollapseTheTopChrome() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let page = MDMdEUITestSupport.openSettings(app)
        for row in ["关于斟酌", "法律信息", "第三方组件"] { MDMdEUITestSupport.enterSettings(row, in: app) }
        let pill = app.buttons["展开地址栏与工具栏"].firstMatch
        // iPad 上列表铺到边栏底下，从右半边拖
        dragPage(in: page, x: 0.66, towardEnd: true)
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: true, timeout: 4), "往下翻应收起顶栏")
        dragPage(in: page, x: 0.66, towardEnd: false)
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: false, timeout: 4), "往回翻应展开顶栏")
        dragPage(in: page, x: 0.66, towardEnd: true)
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: true, timeout: 4))
        pill.tap()
        XCTAssertTrue(pill.wait(for: \.isHittable, toEqual: false, timeout: 4), "点小胶囊应展开")
        XCTAssertTrue(app.buttons["设置，关于斟酌/法律信息/第三方组件"].firstMatch.exists)
        MDMdEUITestSupport.closeSettings(app)
    }

    /// 预览里长代码能横着滚：在上面往右滑归它自己，滚到最左边也不返回；旁边的正文上滑才返回。
    /// 样例里没有这么宽的代码，自己建一篇，最后删掉：留着的话文件列表越来越长，别的用例在小屏幕上会找不到要点的那一行。
    @MainActor
    func testWideCodeInPreviewKeepsTheSwipe() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(arguments: ["-mdmde_previewMode_v1", "inPlace"])
        MDMdEUITestSupport.resetToStartPage(app)
        let create = app.buttons["新建文稿"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 4))
        create.tap()
        let nameField = app.alerts.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        let name = "横滑回归\(Int(Date().timeIntervalSince1970) % 100_000)"
        nameField.typeText(name + "\n")
        let alert = app.alerts["新建文稿"]
        if alert.waitForExistence(timeout: 1.5) { alert.buttons["创建"].tap() }
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        sleep(1)
        // 缩进四格也是代码块，不用打围栏（围栏会触发自动补全）
        editor.typeText("PLAIN\n\n    " + String(repeating: "wide code ", count: 24) + "\n")
        MDMdEUITestSupport.hittableButton("隐藏键盘", "完成", in: app)?.tap()
        sleep(1)
        app.buttons["预览"].firstMatch.tap()
        let web = app.webViews.firstMatch
        let code = web.staticTexts.matching(NSPredicate(format: "label CONTAINS 'wide code'")).firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 8), "预览里应有那段长代码")

        let y = code.frame.midY / app.frame.height
        swipeBack(in: app, y: y)
        XCTAssertTrue(web.exists, "代码在最左边时往右滑，也不该离开这一页")
        let before = code.frame.minX
        swipePage(in: app, fromX: 0.9, toX: 0.4, y: y)
        XCTAssertLessThan(code.frame.minX, before - 20, "代码应能横着滚")
        swipeBack(in: app, y: y)
        XCTAssertTrue(web.exists, "代码滚开以后往右滑，是往回滚")

        swipeBack(in: app, y: 0.7)
        XCTAssertTrue(app.buttons["打开文件夹…"].firstMatch.waitForExistence(timeout: 3), "在正文上右滑应返回")

        MDMdEUITestSupport.showFileList(app)
        let row = fileListRow("\(name).md", in: app)
        if !row.waitForExistence(timeout: 2) { app.staticTexts["斟酌笔记"].firstMatch.tap() }
        XCTAssertTrue(row.waitForExistence(timeout: 3), "文件列表里应有刚建的文稿")
        deleteBySwipe("\(name).md", in: app)
    }

    /// 审计第一节第 2 条：iPad 竖屏轻点正文，正文不能整页消失。
    @MainActor
    func testIPadPortraitTapKeepsEditorVisible() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        try requireRegularWidth(app)
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))

        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 4))
        textView.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).tap()
        sleep(2)
        XCTAssertTrue(app.textViews.firstMatch.exists, "轻点正文后编辑区应仍在")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3) || app.buttons["粗体"].exists, "应弹出键盘或格式栏")
    }

    /// 审计第一节第 3 条：新建文稿后立刻改名，新名字的文稿保留刚输入的字，旧名字不会复活。
    @MainActor
    func testRenameRightAfterCreateKeepsLatestText() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)

        let stamp = String(Int(Date().timeIntervalSince1970) % 100_000)
        let originalName = "改名回归\(stamp)"
        let renamed = "改名回归\(stamp)新"

        let create = app.buttons["新建文稿"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 4))
        create.tap()
        let nameField = app.alerts.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        // iPad 上软键盘弹起后提示框上移，此后再操作提示框里的元素（点按钮、再输入），XCTest 都会判成被提示框挡住，
        // 自动点「取消」（iOS 27.3 模拟器连续复现）。名字和回车一次输完，在键盘弹起前提交；没关掉再点按钮。
        // 名字对不对由后面按名字找文件列表里的单元格来核对。
        nameField.typeText(originalName + "\n")
        let alert = app.alerts["新建文稿"]
        if alert.waitForExistence(timeout: 1.5) {
            alert.buttons["创建"].tap()
        }
        sleep(2)

        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 4))
        textView.tap()
        sleep(1)
        textView.typeText("RENAME_OK")
        // 格式条右端：屏幕键盘时是「隐藏键盘」，接着实体键盘（模拟器默认）时是「完成」。iPad 接着实体键盘时两个都没有
        MDMdEUITestSupport.hittableButton("隐藏键盘", "完成", in: app)?.tap()
        sleep(1)

        // 立刻在文件列表里改名（左滑「重新命名」）。找单元格一律按名字「等于」：用「包含」的话，
        // 改成「….mdmd」这样的错名字也对得上，用例自己发现不了
        MDMdEUITestSupport.showFileList(app)
        let cell = app.cells.containing(NSPredicate(format: "label == %@", "\(originalName).md")).firstMatch
        // 新建的文稿放在最近打开的文件夹里（targetFolderForNewItem），可能在列表靠下、还没载入的地方：往上滑着找
        var found = cell.waitForExistence(timeout: 3)
        var swipes = 0
        while !found && swipes < 6 {
            app.swipeUp()
            found = cell.waitForExistence(timeout: 1)
            swipes += 1
        }
        if !found {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "rename_list_missing"
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(found, "新建的文稿应在文件列表里")
        cell.swipeLeft()
        let renameButton = app.buttons["重新命名"].firstMatch
        XCTAssertTrue(renameButton.waitForExistence(timeout: 2))
        renameButton.tap()
        let renameField = app.alerts["重新命名"].textFields.firstMatch
        XCTAssertTrue(renameField.waitForExistence(timeout: 3))
        // 和新建时一样：键盘弹起后再点「重新命名」会被 XCTest 判成被提示框挡住而点「取消」。新名字连同回车一次输完，
        // 没关掉再点「重新命名」。名字是不是正好是新名字，由下面按完整名字找单元格核对。
        renameField.replaceText(with: "\(renamed).md\n")
        let renameAlert = app.alerts["重新命名"]
        if renameAlert.waitForExistence(timeout: 1.5) {
            sleep(1)
            renameAlert.buttons["重新命名"].tap()
        }
        sleep(3)

        let renamedCell = app.cells.containing(NSPredicate(format: "label == %@", "\(renamed).md")).firstMatch
        XCTAssertTrue(renamedCell.waitForExistence(timeout: 4), "改名后的文稿应在列表里，名字正好是新名字")
        let oldCell = app.cells.containing(NSPredicate(format: "label == %@", "\(originalName).md")).firstMatch
        XCTAssertFalse(oldCell.exists, "旧名字的文稿不应复活")

        renamedCell.tap()
        sleep(2)
        let value = app.textViews.firstMatch.value as? String ?? ""
        XCTAssertTrue(value.contains("RENAME_OK"), "改名后的文稿应保留刚输入的文字")

        // 收尾：左滑删掉测试文稿，在弹框里确认。这一段也是回归的一部分（iPad 边栏曾在确认删除后崩溃），
        // 所以每一步都断言，不许悄悄跳过
        MDMdEUITestSupport.showFileList(app)
        let cleanup = app.cells.containing(NSPredicate(format: "label == %@", "\(renamed).md")).firstMatch
        var cleanupSwipes = 0
        while !(cleanup.exists && cleanup.isHittable) && cleanupSwipes < 6 {
            app.swipeUp()
            cleanupSwipes += 1
        }
        if !(cleanup.exists && cleanup.isHittable) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "cleanup_cell_unreachable"
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(cleanup.exists && cleanup.isHittable, "改名后的文稿应在文件列表里点得到，才能左滑删除")
        let rowsBeforeSwipe = app.cells.count
        cleanup.swipeLeft()
        let delete = app.buttons["删除"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 2), "左滑后应出现「删除」")
        snap("rename_swipe_open")
        delete.tap()
        let confirmDelete = app.alerts.buttons["删除"].firstMatch
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 3), "点「删除」后应弹出确认框")
        snap("rename_delete_confirm")
        // 还没确认，列表不能先少一行。左滑按钮带 .destructive 角色时，SwiftUI 在调用按钮动作之前就把这一行从集合视图里删掉，
        // 数据却没变：屏幕上末尾那一行不见了，确认后真的删掉这一行就崩（docs/pitfalls.md「导航栏、列表、菜单与玻璃」）
        XCTAssertEqual(app.cells.count, rowsBeforeSwipe, "确认框还开着的时候，文件列表不应少一行")
        confirmDelete.tap()
        XCTAssertTrue(cleanup.waitForNonExistence(timeout: 6), "确认删除后这一行应从列表里消失")
        XCTAssertEqual(app.state, .runningForeground, "删除后 App 应仍在前台运行")
    }

    /// 滑动按钮只归滑的那一行。文件夹行的`.swipeActions`原先挂在`DisclosureGroup`上，会原样加给它展开出来的每一行：
    /// 左滑一篇文稿露出两份「删除」，靠里的那份删的是上一级文件夹（docs/pitfalls/navigation-lists-menus-glass.md）。
    /// 按钮要数个数，不能只取第一个：多出来的那份排在后面，取第一个发现不了。
    @MainActor
    func testSwipeButtonsBelongToTheSwipedRow() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let folder = showSampleAssetsFolder(app)
        let file = fileListRow("sample.svg", in: app)
        if !file.exists { folder.tap() }
        XCTAssertTrue(file.waitForExistence(timeout: 3), "展开assets应看到sample.svg")
        snap("swipe_list")

        assertOwnSwipeButtons("sample.svg", in: app)
        // 文件夹自己的按钮还在，对着它自己
        assertOwnSwipeButtons("assets", in: app)
    }

    /// 同上，根文件夹的「删除」「移除」也不能渗到下面的行。「斟酌笔记」不能左滑删除，另造一个能删的：
    /// 复制assets，移到根目录，最后左滑删掉它。
    @MainActor
    func testRootFolderSwipeButtonStaysOnItsOwnRow() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let folder = showSampleAssetsFolder(app)
        let copy = fileListRow("assets副本", in: app)

        folder.press(forDuration: 0.8)
        app.buttons["复制"].firstMatch.tap()
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "复制后应出现assets副本")
        copy.press(forDuration: 0.8)
        app.buttons["移动到…"].firstMatch.tap()
        let root = app.buttons.matching(NSPredicate(format: "label CONTAINS '本地工作区（根目录）'")).firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 3), "移动表单里应能选根目录")
        root.tap()
        XCTAssertTrue(root.waitForNonExistence(timeout: 3))

        // 收起「斟酌笔记」以后还看得到，才是真的移到了根目录；sample.svg也只剩副本里的那一行
        app.staticTexts["斟酌笔记"].firstMatch.tap()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 3))
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "assets副本应移到根目录")
        let file = fileListRow("sample.svg", in: app)
        if !file.waitForExistence(timeout: 1) { copy.tap() }
        XCTAssertTrue(file.waitForExistence(timeout: 3), "展开assets副本应看到sample.svg")
        snap("swipe_root_list")

        assertOwnSwipeButtons("sample.svg", in: app)
        // 根文件夹自己的「删除」还在，删的是它自己
        deleteBySwipe("assets副本", in: app)
        XCTAssertEqual(app.state, .runningForeground, "删除后App应仍在前台运行")
    }

    /// 打开文件列表，展开「斟酌笔记」，返回样例文件夹assets那一行（调试版首次启动时复制进来）
    @MainActor
    private func showSampleAssetsFolder(_ app: XCUIApplication) -> XCUIElement {
        MDMdEUITestSupport.showFileList(app)
        let folder = fileListRow("assets", in: app)
        if !folder.waitForExistence(timeout: 2) {
            app.staticTexts["斟酌笔记"].firstMatch.tap()
        }
        XCTAssertTrue(folder.waitForExistence(timeout: 3), "「斟酌笔记」里应有样例文件夹assets")
        // 上一次没跑完留下的副本先删掉：它下面也有sample.svg，会滑错行
        if fileListRow("assets副本", in: app).exists { deleteBySwipe("assets副本", in: app) }
        return folder
    }

    /// 文件列表里名字正好是它的那一行
    @MainActor
    private func fileListRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.cells.containing(NSPredicate(format: "label == %@", name)).firstMatch
    }

    /// 横着拖一行露出滑动按钮。只拖四成宽：右滑的「收藏」允许一滑到底，拖远了会直接收藏
    @MainActor
    private func dragRow(_ frame: CGRect, toRight: Bool, in app: XCUIApplication) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let left = origin.withOffset(CGVector(dx: frame.minX + frame.width * 0.3, dy: frame.midY))
        let right = origin.withOffset(CGVector(dx: frame.minX + frame.width * 0.7, dy: frame.midY))
        (toRight ? left : right).press(
            forDuration: 0.02, thenDragTo: toRight ? right : left, withVelocity: 900, thenHoldForDuration: 0.05
        )
    }

    /// 这一行左右滑都只露出自己的一份按钮，「删除」问的是它自己
    @MainActor
    private func assertOwnSwipeButtons(_ name: String, in app: XCUIApplication) {
        let frame = fileListRow(name, in: app).frame  // 滑开以后这一行会挪走，先记下原来的位置
        let favorite = app.buttons.matching(NSPredicate(format: "label IN {'收藏', '取消收藏'}"))
        let delete = app.buttons.matching(NSPredicate(format: "label == '删除'"))
        let rename = app.buttons.matching(NSPredicate(format: "label == '重新命名'"))

        dragRow(frame, toRight: true, in: app)
        XCTAssertTrue(favorite.firstMatch.waitForExistence(timeout: 2), "右滑“\(name)”应露出「收藏」")
        snap("swipe_right_\(name)")
        XCTAssertEqual(favorite.count, 1, "右滑“\(name)”只应有它自己的「收藏」")

        // 第一下可能只把右滑的按钮收回去
        dragRow(frame, toRight: false, in: app)
        if !delete.firstMatch.waitForExistence(timeout: 1) { dragRow(frame, toRight: false, in: app) }
        XCTAssertTrue(delete.firstMatch.waitForExistence(timeout: 2), "左滑“\(name)”应露出「删除」")
        snap("swipe_left_\(name)")
        XCTAssertEqual(delete.count, 1, "左滑“\(name)”只应有它自己的「删除」")
        XCTAssertEqual(rename.count, 1, "左滑“\(name)”只应有它自己的「重新命名」")

        delete.firstMatch.tap()
        let alert = app.alerts["删除“\(name)”？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "点「删除」应问要不要删除“\(name)”")
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
    }

    /// 左滑删除一个文件夹，在确认框里确认
    @MainActor
    private func deleteBySwipe(_ name: String, in app: XCUIApplication) {
        let row = fileListRow(name, in: app)
        dragRow(row.frame, toRight: false, in: app)
        let delete = app.buttons.matching(NSPredicate(format: "label == '删除'"))
        XCTAssertTrue(delete.firstMatch.waitForExistence(timeout: 2), "左滑“\(name)”应露出「删除」")
        snap("swipe_left_\(name)")
        XCTAssertEqual(delete.count, 1, "左滑“\(name)”只应有它自己的「删除」")
        delete.firstMatch.tap()
        let alert = app.alerts.matching(NSPredicate(format: "label CONTAINS %@", "“\(name)”")).firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "点「删除」应问要不要删除“\(name)”")
        alert.buttons["删除"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 6), "确认删除后“\(name)”应从列表里消失")
    }

    /// 0.1.4 真机反馈：窄屏常驻文件面板收在最低一档时，5 个按钮要在面板里看得见、点得到。
    /// 0.1.5起按钮在面板底部的 Safari 式控制栏里（实验 08）：等分一整行、间距相等，拖动条在按钮上方；
    /// 收起时面板本身就是一块胶囊，按钮在里面上下居中（作者指出原先偏下）；面板拉到全高后控制栏贴近底边、让开主屏指示条，
    /// 标题「文件」与节标题的字左边对齐（0.1.6 作者要求）。
    @MainActor
    func testCollapsedFileSheetShowsFiveButtons() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        if app.buttons.matching(NSPredicate(format: "label == '显示边栏' OR label == '隐藏边栏'")).firstMatch.exists {
            throw XCTSkip("这条用例只在窄屏上有意义")
        }
        snap("sheet_0_collapsed")
        let grabber = app.buttons["表单控制柄"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 3), "常驻面板应在")
        let bar = app.otherElements["sheetControlBar"].firstMatch
        XCTAssertTrue(bar.exists, "缺少底部控制栏")
        let barFrame = bar.frame
        print("拖动条 \(grabber.frame)，控制栏 \(barFrame)，窗口 \(app.frame)")

        var centers: [CGFloat] = []
        for label in ["返回", "前进", "更多", "预览", "标签页"] {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.exists, "缺少「\(label)」")
            XCTAssertTrue(button.isHittable, "「\(label)」点不到")
            let frame = button.frame
            print("「\(label)」\(frame)")
            XCTAssertTrue(barFrame.insetBy(dx: -1, dy: -1).contains(frame), "「\(label)」不在控制栏里：\(frame)")
            XCTAssertLessThanOrEqual(abs(frame.midY - barFrame.midY), 2, "「\(label)」没有上下居中：按钮 \(frame)，控制栏 \(barFrame)")
            centers.append(frame.midX)
        }
        // 撑满整行、间距相等
        let gaps = zip(centers.dropFirst(), centers).map { $0 - $1 }
        if let first = gaps.first {
            for gap in gaps {
                XCTAssertLessThanOrEqual(abs(gap - first), 1, "按钮间距不等：\(gaps)")
            }
        }
        // 拖动条在按钮上方，不压住按钮（最低一档 66pt 时会压住，实验 08）
        XCTAssertLessThanOrEqual(grabber.frame.midY, barFrame.minY, "拖动条压住了控制栏：拖动条 \(grabber.frame)，控制栏 \(barFrame)")
        // 按钮在面板那一整块胶囊里上下居中。面板取包住「返回」中心、比按钮高、比一行按钮宽的最小容器（控制栏自己除外）
        let back = app.buttons["返回"].firstMatch.frame
        let sheet = app.otherElements.allElementsBoundByIndex
            .filter { $0.identifier != "sheetControlBar" }
            .map(\.frame)
            .filter { $0.contains(CGPoint(x: back.midX, y: back.midY)) && $0.height > back.height + 10 && $0.height < 100 && $0.width > back.width * 3 }
            .min { $0.height < $1.height }
        print("收起的面板 \(String(describing: sheet))")
        XCTAssertNotNil(sheet, "找不到收起的面板")
        if let sheet {
            XCTAssertLessThanOrEqual(abs(sheet.midY - back.midY), 1.5, "按钮没有在面板里上下居中：面板 \(sheet)，按钮 \(back)")
        }

        // 拉到全高：控制栏仍贴着面板底部，按钮仍可点
        MDMdEUITestSupport.showFileList(app)
        snap("sheet_1_expanded")
        let expandedBar = app.otherElements["sheetControlBar"].firstMatch
        XCTAssertTrue(expandedBar.exists, "上拉后控制栏不见了")
        print("上拉后控制栏 \(expandedBar.frame)")
        XCTAssertGreaterThan(expandedBar.frame.minY, app.frame.height * 0.8, "上拉后控制栏不在底部：\(expandedBar.frame)")
        // ADR-006：全高底边至少 20pt；大圆角时随侧边一起内收（18 Pro Max 为 30pt）。
        let bottomGap = app.frame.maxY - expandedBar.frame.maxY
        let sideGap = expandedBar.frame.minX - app.frame.minX
        XCTAssertEqual(bottomGap, max(20, sideGap), accuracy: 2, "全高底栏边距没有适配面板圆角")
        // 系统导航栏的行内大标题靠左（13 mini 为 16pt，18 Pro Max 为 20pt），不能缩进到节标题的位置。
        let title = app.staticTexts["文件"].firstMatch
        XCTAssertTrue(title.exists, "找不到标题")
        let leading = title.frame.minX - app.frame.minX
        XCTAssertLessThanOrEqual(min(abs(leading - 16), abs(leading - 20)), 1.5, "标题不在导航栏边距处：\(title.frame)")
        XCTAssertTrue(app.buttons["标签页"].firstMatch.isHittable, "上拉后「标签页」点不到")
    }

    /// 0.1.4 真机反馈：iPhone 竖屏打字时转到横屏整屏变黑。转屏后正文和顶栏都要在，转回来也一样。
    /// 只有深色模式加软键盘时才复现：模拟器接着硬件键盘时，设环境变量 MDMDE_UITEST_HOLD_SECONDS（例如 30），
    /// 测试点开正文后会停一会儿，趁这时在 Device Hub 的「设备 › 键盘 › 切换软键盘」打开软键盘。
    @MainActor
    func testRotateWhileTypingKeepsContent() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        if app.buttons.matching(NSPredicate(format: "label == '显示边栏' OR label == '隐藏边栏'")).firstMatch.exists {
            throw XCTSkip("这条用例只在窄屏上有意义")
        }
        if !app.textViews.firstMatch.waitForExistence(timeout: 2) {
            XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))
        }
        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 4))
        textView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "应弹出键盘")
        if let hold = ProcessInfo.processInfo.environment["MDMDE_UITEST_HOLD_SECONDS"], let seconds = UInt32(hold) {
            sleep(seconds)
        }
        textView.typeText("a")
        textView.typeText(XCUIKeyboardKey.delete.rawValue)
        snap("rot_1_typing")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        snap("rot_2_landscape")
        XCTAssertTrue(app.textViews.firstMatch.exists && app.textViews.firstMatch.isHittable, "转到横屏后正文不见了")

        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        snap("rot_3_portrait_again")
        XCTAssertTrue(app.textViews.firstMatch.exists && app.textViews.firstMatch.isHittable, "转回竖屏后正文不见了")
    }

    /// 文件面板回归：长按文件/文件夹「共享」应弹出系统共享表单；「＋」含新建文稿与新建文件夹，弹窗提示长按可用「在此处…」。
    @MainActor
    func testFilePanelContextShareAndPlusMenuCreatePrompt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.showFileList(app)

        // 1. 长按文件「共享」应弹出系统共享表单（原 ShareLink 在 contextMenu 的 ControlGroup 里失灵）
        var welcomeCell = app.cells.containing(NSPredicate(format: "label CONTAINS '欢迎使用斟酌.md'")).firstMatch
        if !welcomeCell.waitForExistence(timeout: 2) {
            let notesCell = app.cells.containing(NSPredicate(format: "label CONTAINS '斟酌笔记'")).firstMatch
            if notesCell.waitForExistence(timeout: 3) {
                notesCell.tap()
                sleep(1)
            }
            welcomeCell = app.cells.containing(NSPredicate(format: "label CONTAINS '欢迎使用斟酌.md'")).firstMatch
        }
        XCTAssertTrue(welcomeCell.waitForExistence(timeout: 4), "文件列表里应有欢迎文稿")
        welcomeCell.press(forDuration: 0.8)
        let shareButton = app.buttons["共享"].firstMatch
        XCTAssertTrue(shareButton.waitForExistence(timeout: 3), "长按菜单应有共享按钮")
        shareButton.tap()
        verifyAndDismissShareSheet(app)

        // 2. 「＋」菜单恢复新建文稿与新建文件夹，弹窗提示长按文件夹可用「在此处…」
        let plusBtn = app.buttons["添加"].firstMatch
        XCTAssertTrue(plusBtn.waitForExistence(timeout: 3), "文件面板应有加号菜单")
        plusBtn.tap()
        let newDoc = app.buttons["新建文稿"].firstMatch
        XCTAssertTrue(newDoc.waitForExistence(timeout: 3), "加号菜单应有新建文稿")
        XCTAssertTrue(app.buttons["新建文件夹"].exists, "加号菜单应有新建文件夹")
        XCTAssertTrue(app.buttons["导入文件…"].exists, "加号菜单应有导入文件")
        XCTAssertTrue(app.buttons["打开文件夹…"].exists, "加号菜单应有打开文件夹")
        newDoc.tap()

        let alert = app.alerts["新建文稿"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "应弹出新建文稿命名弹窗")
        let hintText = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS '在此处…'")).firstMatch
        XCTAssertTrue(hintText.exists, "命名弹窗应提示长按文件夹选择“在此处…”")
        XCTAssertTrue(hintText.label.contains("；"), "命名弹窗提示应以分号连接")
        XCTAssertFalse(hintText.label.contains("\n"), "命名弹窗提示不应换行")
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
    }

    /// 首次加载时系统共享服务可能在表单出现数秒后才返回操作。原菜单里也有「拷贝」，不能用它判断。
    @MainActor
    private func verifyAndDismissShareSheet(_ app: XCUIApplication, anchor: CGRect? = nil) {
        let save = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS '保存到“文件”' OR label CONTAINS '存储到“文件”'")
        ).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), "系统共享表单没有加载出保存操作")
        if let anchor {
            let popover = app.popovers.firstMatch
            XCTAssertTrue(popover.waitForExistence(timeout: 3))
            XCTAssertTrue(popover.frame.insetBy(dx: -40, dy: -40).intersects(anchor),
                          "共享表单没有贴近来源控件：\(popover.frame)，来源：\(anchor)")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.1)).tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testFolderShareCanBeReopenedAfterDismissal() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.showFileList(app)
        let folder = app.cells.containing(NSPredicate(format: "label CONTAINS '斟酌笔记'")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 4))
        for _ in 0..<2 {
            folder.press(forDuration: 0.8)
            let share = app.buttons["共享"].firstMatch
            XCTAssertTrue(share.waitForExistence(timeout: 3))
            share.tap()
            verifyAndDismissShareSheet(app)
        }
    }

    @MainActor
    func testWideDocumentShareAnchorsToAddressAndMore() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        try requireRegularWidth(app)
        let name = "欢迎使用斟酌.md"
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: name, in: app))
        let more = app.buttons["更多"].firstMatch
        let address = app.buttons[name].firstMatch
        for button in [more, address] {
            XCTAssertTrue(button.waitForExistence(timeout: 4) && button.isHittable)
            let anchor = button.frame
            if button === more { button.tap() } else { button.press(forDuration: 0.8) }
            let share = app.buttons["共享…"].firstMatch
            XCTAssertTrue(share.waitForExistence(timeout: 3))
            share.tap()
            verifyAndDismissShareSheet(app, anchor: anchor)
        }
    }

    @MainActor
    func testNamingAlertWithSoftwareKeyboardAtMediumHeight() throws {
        try verifyNamingAlert(large: false, title: "新建文件夹")
    }

    @MainActor
    func testNamingAlertWithSoftwareKeyboardAtFullHeight() throws {
        try verifyNamingAlert(large: true, title: "新建文稿")
    }

    @MainActor
    private func verifyNamingAlert(large: Bool, title: String) throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        if app.buttons["隐藏边栏"].exists || app.buttons["显示边栏"].exists {
            throw XCTSkip("只测窄屏常驻面板")
        }
        let handle = app.buttons["表单控制柄"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 4))
        if large {
            MDMdEUITestSupport.showFileList(app)
        } else {
            let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        }
        let add = app.buttons["添加"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 4) && add.isHittable)
        let fraction = handle.frame.midY / app.frame.height
        XCTAssertTrue(large ? fraction < 0.2 : (0.35...0.65).contains(fraction), "面板档位不对：\(fraction)")
        let bar = app.otherElements["sheetControlBar"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 3))
        let beforeY = bar.frame.minY
        add.tap()
        app.buttons[title].firstMatch.tap()
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        defer { alert.buttons["取消"].tap() }
        let keyboard = app.keyboards.firstMatch
        try XCTSkipUnless(keyboard.waitForExistence(timeout: 4) && keyboard.frame.height > 100,
                          "未显示软键盘，请断开模拟器硬件键盘后重跑")
        XCTAssertTrue(bar.exists, "命名弹窗出现后找不到控制栏")
        XCTAssertEqual(bar.frame.minY, beforeY, accuracy: 2, "唤起软键盘不应改变底栏位置")
        XCTAssertTrue(add.exists, "键盘弹出后列表顶栏消失")
    }

    /// 弹窗在自己的窗口里，转屏时跟着居中，写了一半的名字还在，按钮照样点得到；收起以后下面的界面照常能操作。
    @MainActor
    func testDialogFollowsRotation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        defer { XCUIDevice.shared.orientation = .portrait }
        MDMdEUITestSupport.showFileList(app)
        app.buttons["添加"].firstMatch.tap()
        let new = app.buttons["新建文稿"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 3))
        new.tap()
        let alert = app.alerts["新建文稿"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        let name = alert.textFields.firstMatch
        name.typeText("abc")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight] {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            XCTAssertEqual(alert.frame.midX, app.frame.midX, accuracy: 3)
            XCTAssertTrue(app.frame.contains(alert.frame), "弹窗出了屏幕：\(alert.frame)，屏幕\(app.frame)")
            XCTAssertEqual(name.value as? String, "abc")
        }
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        let tabs = app.buttons["标签页"].firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 3) && tabs.isHittable)
    }

    /// 设置一级一级进去，转屏（竖屏 ↔ 横屏）还停在那一级；地址栏写着路径，「<」一级一级退出来，最后回到打开它的那一页。
    @MainActor
    func testSettingsPreservesNavigationAcrossRotation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        guard app.otherElements["sheetControlBar"].firstMatch.waitForExistence(timeout: 3) else {
            throw XCTSkip("这条用例需要手机的竖屏常驻底栏")
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        let page = MDMdEUITestSupport.openSettings(app)
        func back(to address: String) {
            MDMdEUITestSupport.hittableButton("返回", in: app)?.tap()
            XCTAssertTrue(app.buttons[address].firstMatch.waitForExistence(timeout: 4), "应退回「\(address)」")
        }

        MDMdEUITestSupport.enterSettings("文件", in: app)
        let location = page.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "默认新建位置")).firstMatch
        XCTAssertTrue(location.waitForExistence(timeout: 3))
        XCTAssertFalse(location.isEnabled, "没有 iCloud 时「默认新建位置」应处于禁用状态")
        snap("settings-files")
        back(to: "设置")

        MDMdEUITestSupport.enterSettings("关于斟酌", in: app)
        MDMdEUITestSupport.enterSettings("法律信息", in: app)
        MDMdEUITestSupport.enterSettings("GNU通用公共许可证第3版", titled: "GPL-3.0", in: app)
        let address = app.buttons["设置，关于斟酌/法律信息/GPL-3.0"].firstMatch
        let gpl = page.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'GNU GENERAL PUBLIC LICENSE'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 3) && gpl.waitForExistence(timeout: 3), "地址栏写着路径，页面显示许可证全文")
        for (orientation, name) in [(UIDeviceOrientation.landscapeLeft, "settings-landscape"), (.portrait, "settings-portrait-back")] {
            XCUIDevice.shared.orientation = orientation
            sleep(1)
            snap(name)
            XCTAssertTrue(gpl.exists && address.exists, "转屏后应停在许可证全文")
        }
        for label in ["设置，关于斟酌/法律信息", "设置，关于斟酌", "设置"] { back(to: label) }
        MDMdEUITestSupport.closeSettings(app)
    }

    /// 设置里手指落在开关上往右拨，拨的是开关，页面不跟着走；别处右滑照样退回上一级。
    @MainActor
    func testSwitchesInSettingsCanBeDragged() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        let page = MDMdEUITestSupport.openSettings(app)
        MDMdEUITestSupport.enterSettings("标签页", in: app)
        // 一行里套着两层，里面那个才是开关本身
        let knob = page.switches["总是显示标签栏"].firstMatch.switches.firstMatch
        let address = app.buttons["设置，标签页"].firstMatch
        if knob.value as? String == "1" { knob.tap() }
        knob.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: knob.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)), withVelocity: 200, thenHoldForDuration: 0.15)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(knob.value as? String, "1", "往右拨应打开")
        XCTAssertTrue(address.exists, "页面不该跟着走")
        knob.tap()

        MDMdEUITestSupport.swipeBackInSettings(in: app)
        XCTAssertTrue(address.waitForNonExistence(timeout: 4), "空白处右滑应退回上一级")
        XCTAssertTrue(app.buttons["设置"].firstMatch.exists)
        MDMdEUITestSupport.closeSettings(app)
    }

    /// 地址栏里写全的路径直接打开那一级设置、那一篇文稿，点开又是写全的。设置里「<」回上一级，右滑回到来时的那一页。
    @MainActor
    func testAddressBarOpensFullPaths() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        let field = app.textFields.firstMatch
        func open(_ path: String, from address: String) {
            app.buttons[address].firstMatch.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            app.typeText(path)
            snap("address-\(path.prefix { $0 != ":" })")
            app.typeText("\n")
        }
        open("settings://关于斟酌/法律信息", from: "搜索或输入路径")
        XCTAssertTrue(app.buttons["设置，关于斟酌/法律信息"].firstMatch.waitForExistence(timeout: 4))
        MDMdEUITestSupport.hittableButton("返回", in: app)?.tap()
        XCTAssertTrue(app.buttons["设置，关于斟酌"].firstMatch.waitForExistence(timeout: 4), "没从上一级进来，也回上一级")
        MDMdEUITestSupport.hittableButton("前进", in: app)?.tap()
        XCTAssertTrue(app.buttons["设置，关于斟酌/法律信息"].firstMatch.waitForExistence(timeout: 4))
        for label in ["设置，关于斟酌/法律信息", "设置，关于斟酌"] where app.buttons[label].firstMatch.exists {
            MDMdEUITestSupport.swipeBackInSettings(in: app)
        }
        XCTAssertTrue(app.collectionViews["startPage"].firstMatch.waitForExistence(timeout: 4), "右滑回到来时的起始页")

        open("local://斟酌笔记/全特性样例", from: "搜索或输入路径")
        let address = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "全特性样例.md")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 4))
        address.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "Local://斟酌笔记/全特性样例.md")
    }

    /// 大纲打开时标着正看着的那一节，而且只标这一行；长文里那一行也已经滚到看得见的地方。
    /// 从大纲跳到哪一章，再打开标的就是哪一章；往下翻过几屏再打开，标的是后面的章。
    @MainActor
    func testOutlineMarksTheSectionOnScreen() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "10万字长文.md", in: app))
        let rows = app.buttons.matching(NSPredicate(format: "label MATCHES '第 [0-9]+ 章' AND value ENDSWITH '级标题'"))
        func chapter(_ row: XCUIElement) -> Int { Int(row.label.split(separator: " ")[1]) ?? -1 }

        func openOutline() {
            self.openOutline(app)
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 4))
        }
        func markedChapter(_ step: String) throws -> Int {
            snap("outline-\(step)")
            let marked = rows.allElementsBoundByIndex.filter(\.isSelected)
            XCTAssertEqual(marked.count, 1, "\(step)：应该正好标着一行")
            let row = try XCTUnwrap(marked.first)
            XCTAssertTrue(row.isHittable, "\(step)：标着的那一行应该看得见")
            return chapter(row)
        }

        // 把大纲拉到全高再往下翻，跳到靠后的一章
        openOutline()
        app.swipeUp()
        app.swipeUp()
        let later = try XCTUnwrap(rows.allElementsBoundByIndex.last { $0.isHittable })
        let target = chapter(later)
        XCTAssertGreaterThan(target, 8)
        later.tap()
        sleep(1)
        openOutline()
        XCTAssertEqual(try markedChapter("跳过去以后"), target)
        app.navigationBars["大纲"].buttons.firstMatch.tap()
        sleep(1)

        for _ in 0..<4 { app.swipeUp() }
        openOutline()
        XCTAssertGreaterThan(try markedChapter("往下翻以后"), target)
        app.navigationBars["大纲"].buttons.firstMatch.tap()
    }

    /// 「链接与引用」从「更多」和文件列表的长按菜单里打开的是同一个面板：列出断链，点一行就回到正文；列出引用它的文稿，点一行打开那一篇。
    /// 分节标题不带数量（作者定）。
    @MainActor
    func testLinksAndReferencesPanel() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        let name = "链接回归\(Int(Date().timeIntervalSince1970) % 100_000)"
        let editor = createDocument(named: name, in: app)
        editor.typeText("[坏](没有.md)和[好](欢迎使用斟酌.md)")
        MDMdEUITestSupport.hittableButton("隐藏键盘", "完成", in: app)?.tap()

        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 4))
        more.tap()
        let links = app.buttons["链接与引用"].firstMatch
        XCTAssertTrue(links.waitForExistence(timeout: 3))
        links.tap()
        let panel = app.navigationBars["链接与引用"]
        XCTAssertTrue(panel.waitForExistence(timeout: 4))
        let broken = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "[坏](没有.md)、找不到“没有.md”、第")).firstMatch
        XCTAssertTrue(broken.waitForExistence(timeout: 4), "刚写下、还没存盘的断链也要列出来")
        for title in ["断链", "引用此文件的文稿", "\(name).md"] { XCTAssertTrue(app.staticTexts[title].exists, title) }
        snap("links-panel")
        broken.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 4), "点一行就收起面板")

        MDMdEUITestSupport.showFileList(app)
        fileListRow("欢迎使用斟酌.md", in: app).press(forDuration: 1.2)
        XCTAssertTrue(links.waitForExistence(timeout: 3))
        links.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 4))
        for title in ["断链", "引用此文件的文稿"] { XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 4), title) }
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "、\(name).md、第")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        snap("references-panel")
        row.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 4))
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        XCTAssertTrue((editor.value as? String)?.contains("[坏](没有.md)") == true, "打开的是引用它的那一篇")

        MDMdEUITestSupport.showFileList(app)
        deleteBySwipe("\(name).md", in: app)
    }

    /// 大纲里有下级的标题：点箭头收起、展开，点标题（字的上下空白也算）还是跳过去。收起了哪几个，再打开还记着；
    /// 正看着的那一节收起来了，标的是收着它的那一行。
    @MainActor
    func testOutlineSectionsCollapse() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "欢迎使用斟酌.md", in: app))
        let nav = app.navigationBars["大纲"]
        func row(_ title: String) -> XCUIElement {
            app.cells.containing(NSPredicate(format: "label == %@ AND value ENDSWITH '级标题'", title)).firstMatch
        }
        func toggle(_ title: String) {
            row(title).coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -24, dy: 0)).tap()
        }
        func assertMarked(_ title: String, _ step: String) {
            snap("outline-collapse-\(step)")
            // 有下级的行里外各有一个按钮，按行数
            let marked = app.cells.allElementsBoundByIndex.map(\.buttons.firstMatch)
                .filter { ($0.value as? String)?.hasSuffix("级标题") == true && $0.isSelected }.map(\.label)
            XCTAssertEqual(marked, [title], step)
        }
        let parent = "Markdown常用写法", child = "强调"

        openOutline(app)
        XCTAssertTrue(row(child).waitForExistence(timeout: 3), "一开始应全部展开")
        toggle(parent)
        XCTAssertTrue(row(child).waitForNonExistence(timeout: 3), "点箭头应收起下级")
        XCTAssertTrue(nav.exists && row("认识斟酌").exists, "点箭头不跳走，后面同级的标题还在")

        // 点在字的上面一点，不在字上
        row(parent).coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0)).withOffset(CGVector(dx: 0, dy: 6)).tap()
        XCTAssertTrue(nav.waitForNonExistence(timeout: 4), "点标题应跳过去、关掉大纲")
        openOutline(app)
        XCTAssertFalse(row(child).exists, "收起了哪几个，再打开应还记着")
        assertMarked(parent, "reopened")

        toggle(parent)
        XCTAssertTrue(row(child).waitForExistence(timeout: 3), "再点箭头应展开")
        row(child).tap()
        XCTAssertTrue(nav.waitForNonExistence(timeout: 4))
        openOutline(app)
        assertMarked(child, "child")
        toggle(parent)
        XCTAssertTrue(row(child).waitForNonExistence(timeout: 3))
        assertMarked(parent, "hidden-child")
        nav.buttons.firstMatch.tap()
    }

    /// 长按大纲里的一行：写着在第几行，有子章节的多出连同子章节的两项，各写着有几行；删掉一章，列表当场跟着变，回到正文能撤销。
    @MainActor
    func testOutlineRowMenuDeletesASection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        let name = "大纲回归\(Int(Date().timeIntervalSince1970) % 100_000)"
        let editor = createDocument(named: name, in: app)
        editor.typeText("# 甲\n一\n## 乙\n二\n三\n# 丙\n四")
        let text = try XCTUnwrap(editor.value as? String)
        MDMdEUITestSupport.hittableButton("隐藏键盘", "完成", in: app)?.tap()

        func row(_ title: String) -> XCUIElement {
            app.cells.containing(NSPredicate(format: "label == %@ AND value ENDSWITH '级标题'", title)).firstMatch
        }
        func item(_ title: String, _ lines: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label MATCHES %@", "\(title)[、, ]+\(lines)行")).firstMatch
        }
        openOutline(app)
        row("甲").press(forDuration: 0.8)
        XCTAssertTrue(
            item("删除章节及其子章节", 5).waitForExistence(timeout: 3), app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: "|")
        )
        for (title, lines) in [("拷贝章节", 2), ("拷贝章节及其子章节", 5), ("删除章节", 2)] { XCTAssertTrue(item(title, lines).exists, title) }
        let line = try XCTUnwrap(text.components(separatedBy: "\n").firstIndex(of: "# 甲")) + 1
        XCTAssertTrue(app.staticTexts["第\(line)行"].exists, "在第几行写在菜单顶上")
        snap("outline-menu")
        item("删除章节", 2).tap()
        let alert = app.alerts["删除“甲”？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4), "删之前应先问")
        XCTAssertTrue(alert.staticTexts["共2行。删除后可以在编辑区撤销。"].exists)
        snap("outline-menu-confirm")
        alert.buttons["删除"].tap()
        XCTAssertTrue(row("甲").waitForNonExistence(timeout: 4), "删掉的那一行应从大纲里消失")
        XCTAssertTrue(row("乙").exists && row("丙").exists, "只删这一章，子章节还在")
        snap("outline-menu-deleted")

        row("丙").press(forDuration: 0.8)
        XCTAssertTrue(item("删除章节", 2).waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '子章节'")).firstMatch.exists, "没有子章节的不列")
        item("拷贝章节", 2).tap()
        app.navigationBars["大纲"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["大纲"].waitForNonExistence(timeout: 4))
        XCTAssertEqual(editor.value as? String, text.replacingOccurrences(of: "# 甲\n一\n", with: ""))

        editor.tap()
        // 等键盘停稳：还在往上弹的时候，问快捷栏的按钮点不点得到会直接报错
        sleep(1)
        // iPad 上格式栏的「撤销」藏着，用键盘自带的快捷栏
        let undo = MDMdEUITestSupport.hittableButton("撤销", "还原", in: app, timeout: 4)
        XCTAssertNotNil(undo, app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: "|"))
        undo?.tap()
        XCTAssertEqual(editor.value as? String, text, "撤销以后整节都回来")
        MDMdEUITestSupport.hittableButton("隐藏键盘", "完成", in: app)?.tap()

        MDMdEUITestSupport.showFileList(app)
        deleteBySwipe("\(name).md", in: app)
    }

    /// 从起始页新建一篇，返回点进去了的编辑区
    @MainActor
    private func createDocument(named name: String, in app: XCUIApplication) -> XCUIElement {
        let create = app.buttons["新建文稿"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 4))
        create.tap()
        let nameField = app.alerts.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.typeText(name + "\n")
        let alert = app.alerts["新建文稿"]
        if alert.waitForExistence(timeout: 1.5) { alert.buttons["创建"].tap() }
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        sleep(1)
        editor.tap()
        return editor
    }

    /// 从「更多」打开大纲，等它停下
    @MainActor
    private func openOutline(_ app: XCUIApplication) {
        // iPad 往下滚以后顶栏收起，「更多」点不到
        let pill = app.buttons["展开地址栏与工具栏"].firstMatch
        if pill.exists && pill.isHittable { pill.tap() }
        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 4))
        more.tap()
        let item = app.buttons["大纲"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.tap()
        XCTAssertTrue(app.navigationBars["大纲"].waitForExistence(timeout: 4))
        sleep(1)
    }

    /// 点顶栏进搜索，结果卡片和起始页的卡片左右对齐：不顶到屏幕边，也不伸到刘海、iPad 的边栏底下。
    @MainActor
    func testSearchResultsLineUpWithTheStartPage() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp()
        openThenReturnToStartPage("全特性样例.md", in: app)

        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            // 搜索时底下的起始页还在界面树里，要按列表分开找，不然两次量的是同一行
            let onStartPage = documentRow("全特性样例.md", in: app.collectionViews["startPage"])
            XCTAssertTrue(onStartPage.waitForExistence(timeout: 4), "起始页上应有「最近项目」")
            snap("start-page-\(name)")
            let expected = onStartPage.frame

            app.buttons["搜索或输入路径"].firstMatch.tap()
            let result = documentRow("全特性样例.md", in: app.collectionViews["searchResults"])
            XCTAssertTrue(result.waitForExistence(timeout: 4), "搜索里应有「最近打开」")
            sleep(1)
            snap("search-\(name)")
            XCTAssertEqual(result.frame.minX, expected.minX, accuracy: 1, "\(name)：左边应和起始页对齐")
            XCTAssertEqual(result.frame.maxX, expected.maxX, accuracy: 1, "\(name)：右边应和起始页对齐")
            app.buttons["取消"].firstMatch.tap()
            XCTAssertTrue(result.waitForNonExistence(timeout: 4))
        }
    }

    /// 搜正文，一篇列一项，默认收着。点箭头只展开、收起，搜索还开着；点文稿到第一处，点展开出来的到那一处。
    @MainActor
    func testTextSearchHitsExpandLikeTheOutline() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        let list = app.collectionViews["searchResults"]
        func search() {
            app.buttons["搜索或输入路径"].firstMatch.tap()
            XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 4))
            app.typeText("%加粗")
            // 「10万字长文」里有几百处，也只占一项，不挡着后面的
            XCTAssertTrue(app.staticTexts["已找到3项"].waitForExistence(timeout: 8))
        }
        search()
        // 搜着的时候也能换一种搜法：换成文件名，`%`跟着去掉；再换回来，结果照旧
        let scope = list.segmentedControls.firstMatch, field = app.textFields.firstMatch
        XCTAssertTrue(scope.buttons["全部正文"].isSelected)
        scope.buttons["文件名或路径"].tap()
        XCTAssertTrue(app.staticTexts["没有匹配的文件"].waitForExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "加粗")
        snap("search-scope-files")
        scope.buttons["全部正文"].tap()
        XCTAssertTrue(app.staticTexts["已找到3项"].waitForExistence(timeout: 8))
        let collapsed = list.cells.count
        snap("search-hits-collapsed")

        let row = list.cells.containing(NSPredicate(format: "label BEGINSWITH %@", "全特性样例.md")).firstMatch
        let second = list.buttons.matching(NSPredicate(format: "label CONTAINS %@", "<kbd>B</kbd>")).firstMatch
        func toggle(_ arrow: String) { row.images[arrow].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertFalse(second.exists)
        toggle("collapsed")
        XCTAssertTrue(second.waitForExistence(timeout: 4), "应展开出第二处")
        XCTAssertEqual(list.cells.count, collapsed + 1)
        snap("search-hits-expanded")
        toggle("expanded")
        XCTAssertTrue(second.waitForNonExistence(timeout: 4), "应收起来")
        toggle("collapsed")
        XCTAssertTrue(second.waitForExistence(timeout: 4))
        // 转屏以后还展开着
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        snap("search-hits-expanded-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertTrue(second.exists, "转屏以后应还展开着")
        second.tap()
        XCTAssertTrue(list.waitForNonExistence(timeout: 6), "点展开出来的一处，应打开文稿")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 6))
        snap("search-hit-second")

        MDMdEUITestSupport.resetToStartPage(app)
        search()
        XCTAssertFalse(second.exists, "重新搜，又是收着的")
        documentRow("全特性样例.md", in: list).staticTexts["全特性样例.md"].firstMatch.tap()
        XCTAssertTrue(list.waitForNonExistence(timeout: 6), "点文稿应打开，不是展开")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 6))
        snap("search-hit-first")
        MDMdEUITestSupport.resetToStartPage(app)
    }

    /// 起始页、搜索结果里的文稿，长按出来的是文件面板的那份菜单，点了管用。在搜索里新建文稿，建好就到那一页，搜索收起来。
    @MainActor
    func testStartPageAndSearchUseTheFilePanelMenu() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        openThenReturnToStartPage("全特性样例.md", in: app)

        func openMenu(in list: String) {
            let row = documentRow("全特性样例.md", in: app.collectionViews[list])
            XCTAssertTrue(row.waitForExistence(timeout: 4))
            row.press(forDuration: 1.2)
            for item in ["拷贝", "剪切", "共享", "链接与引用", "移动到…", "重新命名", "删除"] {
                XCTAssertTrue(app.buttons[item].firstMatch.waitForExistence(timeout: 3), "\(list) 的长按菜单里应有「\(item)」")
            }
            snap("menu-\(list)")
        }

        openMenu(in: "startPage")
        app.buttons["重新命名"].firstMatch.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "应弹出改名的提示框")
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))

        app.buttons["搜索或输入路径"].firstMatch.tap()
        openMenu(in: "searchResults")
        app.buttons["在此目录…"].firstMatch.tap()
        let create = app.buttons["新建文稿"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 3))
        create.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "应弹出命名的提示框")
        let name = "从搜索里新建\(Int(Date().timeIntervalSince1970) % 100_000)"
        let field = alert.textFields.firstMatch
        field.replaceText(with: name)
        snap("create-from-search")
        alert.buttons.element(boundBy: alert.buttons.count - 1).tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 6), "建好以后应到那篇文稿")
        XCTAssertTrue(app.collectionViews["searchResults"].waitForNonExistence(timeout: 4), "搜索应收起来")
        snap("created-from-search")

        // 留着的话文件列表越来越长，别的用例在小屏幕上会找不到要点的那一行
        MDMdEUITestSupport.resetToStartPage(app)
        MDMdEUITestSupport.showFileList(app)
        deleteBySwipe("\(name).md", in: app)
    }

    /// 打开过的才会列在「最近项目」「最近打开」里。
    @MainActor
    private func openThenReturnToStartPage(_ name: String, in app: XCUIApplication) {
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: name, in: app))
        MDMdEUITestSupport.resetToStartPage(app)
    }

    /// 起始页（`startPage`）或搜索结果（`searchResults`）里的一篇文稿，念作「文件名、所在文件夹」。
    @MainActor
    private func documentRow(_ name: String, in list: XCUIElement) -> XCUIElement {
        list.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    /// 验证文件面板分区标题（「本地工作区」）、「＋」菜单不再含「在iCloud新建文件夹」，以及打开文稿后文件树选中状态。
    @MainActor
    func testFileTreeSectionsAndToolbarMenu() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp()
        MDMdEUITestSupport.resetToStartPage(app)
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "欢迎使用斟酌.md", in: app))
        MDMdEUITestSupport.showFileList(app)
        XCTAssertTrue(app.staticTexts["本地工作区"].waitForExistence(timeout: 4), "应显示「本地工作区」分区标题")
        XCTAssertFalse(app.staticTexts["Git仓库"].exists, "不应再单独显示「Git仓库」分区")
        snap("filetree-selected-file")

        let add = app.buttons["添加"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 4) && add.isHittable)
        add.tap()
        XCTAssertTrue(app.buttons["新建文稿"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["新建文件夹"].exists)
        XCTAssertTrue(app.buttons["导入文件…"].exists)
        XCTAssertTrue(app.buttons["打开文件夹…"].exists)
        XCTAssertFalse(app.buttons["在iCloud新建文件夹"].exists, "「＋」菜单不应再含「在iCloud新建文件夹」")
        snap("filetree-plus-menu")
    }

    /// 设了环境变量 MDMDE_UITEST_SHOT_DIR 时把截图写进去，方便人看；没设就不写。
    @MainActor
    private func snap(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["MDMDE_UITEST_SHOT_DIR"], !dir.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
}

private extension XCUIElement {
    /// 把输入框里的字整个换成新的，不靠光标一开始落在哪：每一轮先点输入框最右边（光标到文末）、按现有字数连按删除键，
    /// 读回来还有字就再来一轮，确认清空了才输入。
    /// 原先是轻点输入框中间、连按一遍删除键：删除键只删光标左边的字，iPad 的改名弹框里轻点落在「.」和「md」之间，
    /// 剩下的「md」接在新名字后面，文件被改成「….mdmd」。
    /// 不用 ⌘A 全选：模拟器切到屏幕键盘以后，带修饰键的按键到不了输入框（iPad 上同一次连跑，第 1 轮管用、后 4 轮不管用）。
    @MainActor
    func replaceText(with text: String) {
        for _ in 0..<4 {
            guard let current = value as? String, !current.isEmpty, current != placeholderValue else { break }
            coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        let remaining = value as? String ?? ""
        XCTAssertTrue(remaining.isEmpty || remaining == placeholderValue, "输入框应已清空，还剩「\(remaining)」")
        // 按删除键时软键盘会收起来，过一两秒又弹出来（重启过的 13 mini 模拟器），提示框跟着上下挪。等它停稳再输入，
        // 否则 XCTest 会把提示框本身当成遮挡并点「取消」。
        var place = frame, still = Date()
        let deadline = Date(timeIntervalSinceNow: 10)
        while Date().timeIntervalSince(still) < 2.5, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            if frame != place { (place, still) = (frame, Date()) }
        }
        XCTAssertTrue(isHittable)
        typeText(text)
    }
}
