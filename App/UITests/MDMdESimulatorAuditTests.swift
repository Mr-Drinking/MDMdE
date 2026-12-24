// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest

final class MDMdESimulatorAuditTests: XCTestCase {
    private var outDir: String {
        if let custom = ProcessInfo.processInfo.environment["MDMDE_UITEST_SHOT_DIR"], !custom.isEmpty {
            return custom
        }
        return (NSTemporaryDirectory() as NSString).appendingPathComponent("MDMdEUITests")
    }

    override func setUpWithError() throws {
        // 第一处不过就停：接着跑出来的多半是连带的失败，会盖住真正的原因
        continueAfterFailure = false
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    }

    @MainActor
    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let url = URL(fileURLWithPath: "\(outDir)/\(name).png")
        try? shot.pngRepresentation.write(to: url)
    }

    /// 从只有一个起始页的状态开始，不受上一条用例留下的标签页影响。
    @MainActor
    private func launchOnStartPage() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        MDMdEUITestSupport.resetToStartPage(app)
        return app
    }

    @MainActor
    func testComprehensiveAuditV012() throws {
        let app = launchOnStartPage()

        // 1. 起始页
        snap("01_start_page")

        // 2. 起始页的「打开文件夹…」弹得出系统的文件夹选择器，取消后回到原处。
        //    选好以后怎么挂载由模型测试管（ExternalFolderMountTests），模拟器上没有现成的外部文件夹可选
        let openFolderCard = app.buttons["打开文件夹…"].firstMatch
        XCTAssertTrue(openFolderCard.waitForExistence(timeout: 4), "起始页应有打开文件夹入口")
        openFolderCard.tap()
        let pickerOpen = app.buttons["DOCPicker.actionButton"].firstMatch
        XCTAssertTrue(pickerOpen.waitForExistence(timeout: 10), "应弹出文件夹选择器")
        snap("02_folder_picker_from_startpage")
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(pickerOpen.waitForNonExistence(timeout: 5), "取消后选择器应收起")
        XCTAssertTrue(openFolderCard.wait(for: \.isHittable, toEqual: true, timeout: 5), "取消后应回到起始页")

        // 3. 文件树里长按「斟酌笔记」→「在此处…」→「新建文稿」，验证命名弹窗与创建
        MDMdEUITestSupport.showFileList(app)
        let notesFolder = app.staticTexts["斟酌笔记"].firstMatch
        XCTAssertTrue(notesFolder.waitForExistence(timeout: 3), "文件面板里应有「斟酌笔记」")
        notesFolder.press(forDuration: 0.8)
        let addHere = app.buttons["在此处…"].firstMatch
        XCTAssertTrue(addHere.waitForExistence(timeout: 3), "文件夹长按菜单应有「在此处…」")
        addHere.tap()
        let newFileBtn = app.buttons["新建文稿"].firstMatch
        XCTAssertTrue(newFileBtn.wait(for: \.isHittable, toEqual: true, timeout: 3))
        newFileBtn.tap()
        let alertField = app.alerts.textFields.firstMatch
        XCTAssertTrue(alertField.waitForExistence(timeout: 3), "应弹出命名框")
        snap("04_new_file_alert")
        // 名字带上时间，不和上次没跑完留下的重名。连同回车一次输完，原因见 testRenameRightAfterCreateKeepsLatestText
        let created = "测试笔记\(Int(Date().timeIntervalSince1970) % 100_000)"
        alertField.typeText(created + "\n")
        let createButton = app.alerts.buttons["创建"].firstMatch
        if createButton.waitForExistence(timeout: 1.5) { createButton.tap() }
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5), "新建的文稿应直接打开")
        snap("05_created_file_opened")

        // 4. 左滑删除刚刚创建的文稿。只匹配文件列表里的单元格，避免误匹配顶部地址栏里的同名按钮
        MDMdEUITestSupport.showFileList(app)
        let createdCell = app.cells.containing(NSPredicate(format: "label == %@", "\(created).md")).firstMatch
        scrollUntilVisible(createdCell, in: app)
        XCTAssertTrue(createdCell.exists, "新建的文稿应出现在文件树中")
        createdCell.swipeLeft()
        let deleteSwipeBtn = app.buttons["删除"].firstMatch
        XCTAssertTrue(deleteSwipeBtn.waitForExistence(timeout: 3), "左滑应出现删除按钮")
        snap("06_swipe_delete_revealed")
        deleteSwipeBtn.tap()
        let confirmDelete = app.alerts.buttons["删除"].firstMatch
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 3), "点「删除」后应弹出确认框")
        confirmDelete.tap()
        XCTAssertTrue(createdCell.waitForNonExistence(timeout: 6), "删除后文稿不应再存在")
        snap("07_after_swipe_delete")

        // 5. 打开「全特性样例.md」测试编辑器公式变灰、打字不跳首行与拷贝菜单
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))
        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 4))
        // 向下滚动两屏到「数学公式」一节，检查 $ 与 $$ 变灰效果
        textView.swipeUp()
        sleep(1)
        textView.swipeUp()
        sleep(1)
        snap("08_editor_math_gray")

        // 点击文本中段打字，确认绝不跳回首行，再撤销掉，样例保持原样
        let original = textView.value as? String
        textView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap()
        sleep(1)
        textView.typeText("TEST_OK")
        sleep(1)
        snap("09_editor_typing_in_place")
        let typed = textView.value as? String ?? ""
        XCTAssertTrue(typed.contains("TEST_OK"), "应打进了字")
        XCTAssertFalse(typed.hasPrefix("TEST_OK"), "打字不应跳回首行")
        undo(app, until: original)

        // 双击选词检查系统编辑菜单（仅保留标准拷贝，无额外「拷贝为富文本」）
        textView.doubleTap()
        sleep(1)
        snap("10_edit_menu_copy")
        XCTAssertFalse(app.menuItems["拷贝为富文本"].exists, "编辑菜单不应再单独显示拷贝为富文本")

        endEditing(app)

        // 6. 切换 GFM 预览：验证 MathJax 公式与 Mermaid 自然样式
        capturePreview(app, name: "11_preview_mathjax", scrolledName: "12_preview_mermaid")

        // 「复杂公式与图表.md」测 MathJax 复杂语法 + Mermaid
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "复杂公式与图表.md", in: app))
        snap("13a_complex_math_editor")
        capturePreview(app, name: "13b_complex_math_preview_top", scrolledName: "13c_complex_math_preview_bottom")

        // 7. 多标签页与原生总览（验证无套娃截图）：再开两个标签页，各打开一篇
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overviewTab.'"))
        let countBefore = tabCount(app)
        for name in ["CJK强调测试.md", "10万字长文.md"] {
            openOverview(app)
            let newTab = MDMdEUITestSupport.overviewButton("新建标签页", in: app)
            XCTAssertTrue(newTab.wait(for: \.isHittable, toEqual: true, timeout: 3))
            newTab.tap()
            XCTAssertTrue(cards.firstMatch.waitForNonExistence(timeout: 5), "新建标签页后总览应收起")
            XCTAssertTrue(MDMdEUITestSupport.openDocument(named: name, in: app))
        }
        let count = tabCount(app)
        XCTAssertEqual(count, countBefore + 2, "新标签页里打开文稿应就地打开，不再多开一个")

        // 竖屏进入标签页总览，确认卡片均为纯内容截图、无顶栏/底栏套娃
        openOverview(app)
        snap("14_portrait_overview")
        // 点第 1 张卡片返回
        cards.element(boundBy: 0).tap()
        XCTAssertTrue(cards.firstMatch.waitForNonExistence(timeout: 5), "点卡片后总览应收起")
        snap("15_after_select_tab1_portrait")

        // 8. 横屏：顶部栏 + 液态玻璃标签条 + 切换标签页 + 向下滚动及时收起 + 横屏总览
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        snap("16_landscape_expanded")

        // 点标签条切到「CJK强调测试.md」，再切到「10万字长文.md」
        for (name, shot) in [("CJK强调测试.md", "17_landscape_switched_tab2"), ("10万字长文.md", "17b_landscape_switched_tab3")] {
            let tab = app.buttons.matching(NSPredicate(format: "label == %@ AND value == '编辑'", name)).firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 3), "标签条上应有“\(name)”")
            tab.tap()
            XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 3), "应切到“\(name)”")
            sleep(1)
            snap(shot)
        }

        // 轻滚，验证横屏顶栏与标签条及时收起且无文字透映
        let landscapeTV = app.textViews.firstMatch
        XCTAssertTrue(landscapeTV.waitForExistence(timeout: 3))
        landscapeTV.swipeUp()
        let expandPill = app.buttons["展开地址栏与工具栏"].firstMatch
        XCTAssertTrue(expandPill.wait(for: \.isHittable, toEqual: true, timeout: 4), "横屏向下滚动后顶栏与标签条应及时收起")
        snap("18_landscape_collapsed_on_scroll")
        expandPill.tap()

        // 横屏打开总览（验证 3 列，卡片和内容区一个比例）
        openOverview(app)
        snap("19_landscape_overview")

        // 9. 竖屏逐个删完所有标签页：验证最后一个删完自动退出总览回到起始页
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        for remaining in (1..<count).reversed() {
            let close = MDMdEUITestSupport.hittableButton("关闭", in: app)
            XCTAssertNotNil(close, "卡片上应有关闭按钮")
            close?.tap()
            // 手机开着总览时读不到底栏的「标签页」按钮，看总览自己的标题
            let title = app.staticTexts["\(remaining)个标签页"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 4), "关掉一张卡片应还剩\(remaining)个标签页")
            sleep(1)
            snap("20_after_close_\(remaining)_left")
        }
        MDMdEUITestSupport.hittableButton("关闭", in: app)?.tap()
        XCTAssertTrue(cards.firstMatch.waitForNonExistence(timeout: 5), "关闭最后一个标签页后总览应自动退出")
        XCTAssertTrue(openFolderCard.waitForExistence(timeout: 3), "所有标签页删完后应回到干净起始页")
        XCTAssertEqual(tabCount(app), 1)
        snap("21_after_close_last")
    }

    @MainActor
    func testComplexMathJaxDocument() throws {
        let app = launchOnStartPage()
        XCTAssertTrue(
            MDMdEUITestSupport.openDocument(named: "复杂公式与图表.md", in: app),
            "应有「复杂公式与图表.md」。样例只在首次启动时拷进去，装过旧版测试包的要先卸掉"
        )
        snap("23_complex_math_editor")

        // 切到预览验证 MathJax 渲染矩阵、化学式 \ce、\(...\)、\[...\]、裸 align、中文与价格不误判
        let previewBtn = app.buttons["预览"].firstMatch
        XCTAssertTrue(previewBtn.wait(for: \.isHittable, toEqual: true, timeout: 4))
        previewBtn.tap()
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 5))
        let price = webView.staticTexts.matching(NSPredicate(format: "label CONTAINS '这支笔卖$5，那支卖$10，两支一起$12'")).firstMatch
        XCTAssertTrue(price.waitForExistence(timeout: 30), "价格不应被当成公式")
        sleep(2)
        snap("24_complex_math_preview_top")

        webView.swipeUp()
        sleep(2)
        snap("25_complex_math_preview_mid")

        webView.swipeUp()
        sleep(2)
        snap("26_complex_math_preview_mermaid")
    }

    @MainActor
    func testDarkModeDiagnostic() throws {
        let app = launchOnStartPage()

        // 1. 起始页（顶部满宽搜索栏、无版本号、底部带拉手 5 键栏）
        snap("v_01_startpage")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '斟酌 0.'")).firstMatch.exists, "起始页底部不应再显示版本号")

        // 起始页上没有文稿，「更多」里不给行号开关
        openMoreMenu(app)
        XCTAssertTrue(app.buttons["设置"].firstMatch.waitForExistence(timeout: 3), "「更多」菜单应弹出")
        snap("v_02_startpage_more_menu")
        XCTAssertFalse(app.buttons["显示行号"].exists || app.buttons["隐藏行号"].exists, "起始页上不应有行号开关")
        // 点击空白处收起菜单
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        sleep(1)

        // 2. 调出文件列表
        MDMdEUITestSupport.showFileList(app)
        snap("v_03_filetree_dragged_up")

        // 验证顶栏右侧的「+」菜单含「新建文稿」「新建文件夹」「导入文件…」「打开文件夹…」，且无多选按钮
        XCTAssertFalse(app.buttons["选择文件"].exists, "文件树不再有多选按钮")
        let plusBtn = app.buttons["添加"].firstMatch
        XCTAssertTrue(plusBtn.wait(for: \.isHittable, toEqual: true, timeout: 3), "文件树顶栏应有加号按钮")
        plusBtn.tap()
        XCTAssertTrue(app.buttons["新建文件夹"].waitForExistence(timeout: 3), "加号菜单应包含新建文件夹")
        snap("v_04_filetree_plus_menu")
        XCTAssertTrue(app.buttons["新建文稿"].exists, "加号菜单应包含新建文稿")
        XCTAssertTrue(app.buttons["导入文件…"].exists, "加号菜单应包含导入文件")
        XCTAssertTrue(app.buttons["打开文件夹…"].exists, "加号菜单应包含打开文件夹")
        // 关闭加号菜单
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.52)).tap()
        sleep(1)

        // 3–5. 长按根文件夹、子文件夹 assets、文稿的菜单
        let welcomeCell = app.cells.containing(NSPredicate(format: "label CONTAINS '欢迎使用斟酌.md'")).firstMatch
        for (row, item, shot) in [
            (app.staticTexts["斟酌笔记"].firstMatch, "打开Git", "v_05_root_folder_context_menu"),
            (app.staticTexts["assets"].firstMatch, "打开时间线", "v_06_subfolder_context_menu"),
            (welcomeCell, "打开时间线", "v_07_file_context_menu"),
        ] {
            XCTAssertTrue(row.waitForExistence(timeout: 3))
            row.press(forDuration: 0.8)
            XCTAssertTrue(app.buttons[item].firstMatch.waitForExistence(timeout: 3), "长按菜单应有「\(item)」")
            snap(shot)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.25)).tap()
            sleep(1)
        }

        // 6. 起始页还空着，第一篇就地打开；再从文件列表点开第二篇，默认新建标签页
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "欢迎使用斟酌.md", in: app))
        XCTAssertEqual(tabCount(app), 1, "空的起始页应就地换成文稿")
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))
        XCTAssertEqual(tabCount(app), 2, "文件栏点击文件默认应新建标签页")

        // 7. 打开行号检查行号与编辑区对齐。上次已经打开的话菜单里是「隐藏行号」
        openMoreMenu(app)
        let toggleLineNums = app.buttons.matching(NSPredicate(format: "label IN {'显示行号', '隐藏行号'}")).firstMatch
        XCTAssertTrue(toggleLineNums.waitForExistence(timeout: 3), "打开文稿后「更多」里应有行号开关")
        if toggleLineNums.label == "显示行号" {
            toggleLineNums.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        sleep(1)
        snap("v_08_editor_linenums_aligned")

        // 8. 唤出键盘：检查独立撤销/前进胶囊 + 点击表格按钮弹出行列选择器，真正插入再撤销
        startEditing(app)
        snap("v_09_formatbar_split_undo_redo")
        insertTableAndUndo(app, pickerShot: "v_10_table_picker_popover", insertedShot: "v_10b_table_inserted")
        endEditing(app)
        snap("v_11_after_keyboard_dismiss")

        // 9. 向下滚动收起顶栏，再展开
        app.textViews.firstMatch.swipeUp()
        let expandPill = app.buttons["展开地址栏与工具栏"].firstMatch
        XCTAssertTrue(expandPill.wait(for: \.isHittable, toEqual: true, timeout: 4), "向下滚动后顶栏应收起")
        snap("v_12_collapsed_chrome_long_scrollbar")
        expandPill.tap()
        sleep(1)

        // 10. 检查文件和标签页设置
        openSettings(app)
        app.collectionViews.firstMatch.swipeUp()
        sleep(1)
        snap("v_13_settings_filetree_open_mode")
        closeSettings(app)

        // 11. 切到预览截图
        capturePreview(app, name: "v_14_preview")

        // 12. 新建一个起始页标签，等起始页截图完成，再进标签页总览验证：
        //     起始页有真实截图 + 总览顶部无遮罩 + 卡片顶部无模糊雾带
        openOverview(app)
        MDMdEUITestSupport.overviewButton("新建标签页", in: app).tap()
        sleep(2) // 等待起始页截图刷新
        openOverview(app)
        snap("v_15_overview_startpage_shot_no_mask")
        MDMdEUITestSupport.overviewButton("完成", in: app).tap()
        sleep(1)

        // 13. 横屏（iPhone 13 mini compact × compact）：
        //     验证上方控制栏不再偏上 + 左上角强制切为侧边栏按钮并可滑出原生浮层侧边栏
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        snap("v_16_landscape_top_bar_spacing")
        let sidebarBtn = app.buttons.matching(NSPredicate(format: "label IN {'显示边栏', '隐藏边栏'}")).firstMatch
        XCTAssertTrue(sidebarBtn.waitForExistence(timeout: 3), "小屏手机横屏也应强制启用侧边栏按钮")
        sidebarBtn.tap()
        sleep(1)
        snap("v_17_landscape_forced_sidebar_open")

        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testInAppSettingsThemeSwitch() throws {
        let app = launchOnStartPage()
        XCTAssertTrue(MDMdEUITestSupport.openDocument(named: "全特性样例.md", in: app))
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 3), "应已进入编辑器")

        func selectTheme(_ theme: String, snapshot: String? = nil) {
            openSettings(app)
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '外观'")).firstMatch
            scrollUntilVisible(picker, in: app)
            picker.tap()
            let option = app.buttons[theme].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 3), "外观里应有「\(theme)」")
            option.tap()
            sleep(1)
            if let snapshot { snap(snapshot) }
            closeSettings(app)
        }
        // 半路失败也要把外观改回去，不然后面的用例都是深色
        addTeardownBlock { @MainActor in
            guard self.testRun?.hasSucceeded == false else { return }
            app.launch()
            selectTheme("跟随系统")
        }

        selectTheme("深色", snapshot: "ts2_01_settings_inapp_dark")

        // 检查编辑器、行号、YAML 代码块底色
        snap("ts2_02_editor_inapp_dark")

        // 唤出键盘与格式栏检查深色 + 点表格看修复高度后的表格弹窗
        startEditing(app)
        snap("ts2_03_keyboard_formatbar_inapp_dark")
        insertTableAndUndo(app, pickerShot: "ts2_03b_table_picker_fixed_height")
        endEditing(app)
        capturePreview(app, name: "ts2_04_preview_inapp_dark")

        selectTheme("浅色", snapshot: "ts2_05_settings_inapp_light")
        snap("ts2_06_editor_inapp_light")

        startEditing(app)
        snap("ts2_07_keyboard_formatbar_inapp_light")
        endEditing(app)
        capturePreview(app, name: "ts2_08_preview_inapp_light")

        selectTheme("跟随系统")
    }

    /// 设置 → 关于 → 法律信息：GPL 声明、许可证全文、第三方组件的许可证都能打开（GPLv3 第 5(d) 条，ADR-009）
    @MainActor
    func testLegalInformationPage() throws {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        openSampleDocumentIfNeeded(app)

        openSettings(app)

        // 「关于」在设置页最下面
        let legal = app.buttons["法律信息"]
        scrollUntilVisible(legal, in: app)
        XCTAssertTrue(legal.exists, "设置页里应有「法律信息」")
        legal.tap()
        XCTAssertTrue(app.staticTexts["© 2026 Mr. Drinking"].waitForExistence(timeout: 3), "应显示版权声明")
        snap("legal_01_info")

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'GNU通用公共许可证第3版'")).firstMatch.tap()
        let gplTitle = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'GNU GENERAL PUBLIC LICENSE'")).firstMatch
        XCTAssertTrue(gplTitle.waitForExistence(timeout: 3), "应显示 GPL 全文")
        snap("legal_02_gpl")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)

        let thirdParty = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '第三方组件'")).firstMatch
        scrollUntilVisible(thirdParty, in: app)
        thirdParty.tap()
        // 清单按名称排序，第一个是 @braintree/sanitize-url（MIT）
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '@braintree/sanitize-url'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 3), "第三方清单应能打开")
        snap("legal_03_third_party_list")
        first.tap()
        let mit = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Permission is hereby granted'")).firstMatch
        XCTAssertTrue(mit.waitForExistence(timeout: 3), "应显示组件自带的许可证全文")
        snap("legal_04_third_party_license")
    }

    /// 回到文首，点「全特性样例.md」开头的普通正文，唤出键盘。文稿记得上次翻到哪里，直接点的话光标可能落进代码块，
    /// 格式栏的按钮在那里都是灰的。
    @MainActor
    private func startEditing(_ app: XCUIApplication) {
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        for _ in 0..<4 { editor.swipeDown(velocity: .fast) }
        sleep(1)
        // 开头 6 行是 YAML，这个高度在三种屏幕上都落在它下面的正文里
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap()
        XCTAssertTrue(app.buttons["表格"].firstMatch.waitForExistence(timeout: 4), "应弹出格式栏")
        XCTAssertTrue(app.buttons["表格"].firstMatch.isEnabled, "光标在普通正文里，「表格」应可用")
        sleep(1)
    }

    /// 接着实体键盘时，格式栏的「隐藏键盘」会换成「完成」。
    @MainActor
    private func endEditing(_ app: XCUIApplication) {
        // iPad 用屏幕键盘时两个都没有（键盘自己有隐藏键）；手机上没点到的话，下面这句过不了
        MDMdEUITestSupport.hittableButton("隐藏键盘", "完成", in: app)?.tap()
        let more = app.buttons["更多"].firstMatch
        // iPad 的「更多」在顶栏里，往下翻过以后收成了小胶囊，要先展开
        if !more.wait(for: \.isHittable, toEqual: true, timeout: 3) {
            MDMdEUITestSupport.hittableButton("展开地址栏与工具栏", in: app, timeout: 1)?.tap()
        }
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 5), "结束编辑后工具栏应恢复")
    }

    /// 一路撤销，直到正文回到 original。
    /// 屏幕上不一定有「撤销」：iPad 用屏幕键盘时格式栏不给，键盘快捷栏里的那个在选中文字时又换成剪切、拷贝，这时用 ⌘Z。
    @MainActor
    private func undo(_ app: XCUIApplication, until original: String?) {
        let editor = app.textViews.firstMatch
        for _ in 0..<20 {
            if editor.value as? String == original { return }
            if let undo = MDMdEUITestSupport.hittableButton("撤销", in: app, timeout: 1), undo.isEnabled {
                undo.tap()
                dismissKeyboardTutorial(app)
            } else {
                app.typeKey("z", modifierFlags: .command)
            }
        }
        XCTAssertEqual(editor.value as? String, original, "撤销后正文应回到原样")
    }

    /// 一台设备第一次点快捷栏的「撤销」时，系统在键盘上盖一张三指撤销的教学卡片，分几页，点完「继续」才收起。
    /// 不收的话键盘上的按钮都点不到。系统语言不是中文时按钮是英文的。
    @MainActor
    private func dismissKeyboardTutorial(_ app: XCUIApplication) {
        for _ in 0..<5 {
            guard let next = MDMdEUITestSupport.hittableButton("继续", "Continue", in: app, timeout: 0.6) else { return }
            next.tap()
        }
    }

    /// 从格式栏插入一张表格，再撤销，正文要回到原样。
    @MainActor
    private func insertTableAndUndo(_ app: XCUIApplication, pickerShot: String, insertedShot: String? = nil) {
        let editor = app.textViews.firstMatch
        let before = editor.value as? String
        let table = app.buttons["表格"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 3), "格式栏里应有「表格」")
        // 窄屏的格式栏要横着滚才看得到「表格」
        for _ in 0..<4 where !table.isHittable {
            guard let start = MDMdEUITestSupport.hittableButton("项目符号列表", "核对清单", "添加链接", "引用", "删除线", in: app) else { break }
            let from = start.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -140, dy: 0)))
            sleep(1)
        }
        table.tap()
        let insert = app.buttons["插入表格"].firstMatch
        XCTAssertTrue(insert.waitForExistence(timeout: 3), "表格弹窗应有「插入表格」")
        sleep(1)
        snap(pickerShot)
        insert.tap()
        XCTAssertTrue(insert.waitForNonExistence(timeout: 3), "插入后弹窗应自动关闭")
        XCTAssertNotEqual(editor.value as? String, before, "应插入了表格")
        if let insertedShot { snap(insertedShot) }
        undo(app, until: before)
    }

    /// 「标签页」按钮上报的个数，读作「3个」
    @MainActor
    private func tabCount(_ app: XCUIApplication) -> Int {
        let value = app.buttons["标签页"].firstMatch.value as? String ?? ""
        return Int(value.prefix { $0.isNumber }) ?? 0
    }

    @MainActor
    private func openOverview(_ app: XCUIApplication) {
        let button = app.buttons["标签页"].firstMatch
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 4))
        button.tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overviewTab.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "应打开标签页总览")
        sleep(1)
    }

    /// 进预览截一张，给了 scrolledName 就往下翻一屏再截一张，然后退回编辑。
    @MainActor
    private func capturePreview(_ app: XCUIApplication, name: String, scrolledName: String? = nil) {
        let preview = app.buttons["预览"].firstMatch
        XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 4))
        preview.tap()
        let webView = app.webViews.firstMatch
        // 机器忙的时候，光是网页进程起来、载入页面就要十几秒。画出来就往下走，不会白等
        XCTAssertTrue(webView.staticTexts.firstMatch.waitForExistence(timeout: 30), "预览应画出正文")
        sleep(1)
        snap(name)
        if let scrolledName {
            webView.swipeUp()
            sleep(2)
            snap(scrolledName)
            // 往下翻时顶栏收成小胶囊，宽屏的「退出预览」也在里面
            if let pill = MDMdEUITestSupport.hittableButton("展开地址栏与工具栏", in: app, timeout: 1) {
                pill.tap()
                sleep(1)
            }
        }
        let exit = MDMdEUITestSupport.hittableButton("退出预览", in: app)
        XCTAssertNotNil(exit, "应有「退出预览」")
        exit?.tap()
        XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 4), "应退回编辑")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 4))
    }

    /// 常驻面板和底栏可能同时暴露「更多」按钮。
    @MainActor
    private func openMoreMenu(_ app: XCUIApplication) {
        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        more.tap()
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        openMoreMenu(app)
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 2))
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
    }

    @MainActor
    private func closeSettings(_ app: XCUIApplication) {
        let bar = app.navigationBars["设置"]
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 4), "设置应收起")
    }

    /// 从起始页进入「全特性样例.md」。
    @MainActor
    private func openSampleDocumentIfNeeded(_ app: XCUIApplication) {
        guard !app.textViews.firstMatch.waitForExistence(timeout: 2) else { return }
        let recentSample = app.buttons.matching(NSPredicate(format: "label CONTAINS '全特性样例.md'")).firstMatch
        if recentSample.waitForExistence(timeout: 2) {
            recentSample.tap()
            sleep(2)
            return
        }
        let bottomStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.93))
        let bottomUp = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        bottomStart.press(forDuration: 0.05, thenDragTo: bottomUp)
        sleep(1)
        let sampleCell = app.cells.containing(NSPredicate(format: "label CONTAINS '全特性样例.md'")).firstMatch
        if sampleCell.waitForExistence(timeout: 3) {
            sampleCell.tap()
            sleep(2)
        }
    }

    /// 列表里不在屏幕上的行可能还没进无障碍树：往上滑，直到它出现并且点得到
    @MainActor
    private func scrollUntilVisible(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
        var swipes = 0
        while !(element.exists && element.isHittable) && swipes < maxSwipes {
            app.swipeUp()
            swipes += 1
        }
    }
}
