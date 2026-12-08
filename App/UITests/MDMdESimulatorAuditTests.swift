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
        continueAfterFailure = true
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    }

    @MainActor
    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let url = URL(fileURLWithPath: "\(outDir)/\(name).png")
        try? shot.pngRepresentation.write(to: url)
    }

    @MainActor
    func testComprehensiveAuditV012() throws {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        // 确保从起始页开始（若上次测试遗留了打开的文稿，点总览关闭所有标签页回到起始页）
        var openFolderCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '打开文件夹'")).firstMatch
        if !openFolderCard.waitForExistence(timeout: 2) {
            let overviewBtnInit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '切换标签页'")).firstMatch
            if overviewBtnInit.waitForExistence(timeout: 3) {
                overviewBtnInit.tap()
                sleep(1)
                let moreTabsBtn = app.buttons["更多标签页操作"]
                if moreTabsBtn.waitForExistence(timeout: 2) {
                    moreTabsBtn.tap()
                    sleep(1)
                    let closeAll = app.buttons["关闭所有标签页"]
                    if closeAll.waitForExistence(timeout: 2) {
                        closeAll.tap()
                        sleep(1)
                    }
                }
            }
            openFolderCard = app.buttons.matching(NSPredicate(format: "label CONTAINS '打开文件夹'")).firstMatch
        }

        // 1. 起始页（检查版本号 0.1.2 (3)）
        snap("01_start_page")

        // 2. 从起始页点「打开文件夹」测试 UIKit FolderPickerPresenter
        XCTAssertTrue(openFolderCard.waitForExistence(timeout: 4), "起始页应有打开文件夹入口")
        openFolderCard.tap()
        sleep(4)
        snap("02_folder_picker_from_startpage")

        // 如果系统选择器已记住上次目录（直接停在「外部测试笔记」内），直接点「打开」；否则切到「浏览 -> 我的 iPhone -> 外部测试笔记」
        let alreadyInsideExt = app.cells.matching(NSPredicate(format: "label CONTAINS '复杂公式与图表'")).firstMatch.waitForExistence(timeout: 2)
        if !alreadyInsideExt {
            var extItem = app.cells.matching(NSPredicate(format: "label CONTAINS '外部测试笔记'")).firstMatch
            if !extItem.waitForExistence(timeout: 2) {
                let browseTab = app.buttons["浏览"].firstMatch
                if browseTab.waitForExistence(timeout: 2) {
                    browseTab.tap()
                    sleep(1)
                }
                let onMyPhone = app.cells.matching(NSPredicate(format: "label CONTAINS '我的 iPhone'")).firstMatch
                if !extItem.exists && onMyPhone.waitForExistence(timeout: 2) {
                    onMyPhone.tap()
                    sleep(2)
                }
                extItem = app.cells.matching(NSPredicate(format: "label CONTAINS '外部测试笔记'")).firstMatch
            }
            if extItem.waitForExistence(timeout: 3) {
                extItem.tap()
                sleep(2)
            }
        }
        snap("02b_inside_ext_folder")
        let enabledOpen = app.buttons.matching(NSPredicate(format: "label == '打开' AND isEnabled == true")).firstMatch
        XCTAssertTrue(enabledOpen.waitForExistence(timeout: 3), "进入外部文件夹后右上角应有可点击的打开按钮")
        if enabledOpen.exists {
            enabledOpen.tap()
            sleep(2)
        }
        snap("03_folder_imported_in_tree")

        // 3. 文件树内点「+ 新建 -> 新建文件」，验证命名弹窗与创建
        let newMenu = app.buttons["新建"]
        if !newMenu.waitForExistence(timeout: 3) {
            let fileTreeBtn = app.buttons["显示文件树"]
            if fileTreeBtn.waitForExistence(timeout: 2) {
                fileTreeBtn.tap()
                sleep(1)
            }
        }
        XCTAssertTrue(newMenu.waitForExistence(timeout: 3), "文件树底部应有新建按钮")
        newMenu.tap()
        sleep(1)
        let newFileBtn = app.buttons["新建文件"]
        XCTAssertTrue(newFileBtn.waitForExistence(timeout: 3))
        newFileBtn.tap()
        sleep(1)
        snap("04_new_file_alert")

        let alertField = app.alerts.textFields.firstMatch
        if alertField.waitForExistence(timeout: 2) {
            alertField.typeText("测试笔记")
            app.alerts.buttons["创建"].tap()
            sleep(1)
        }
        snap("05_created_file_opened")

        // 4. 左滑删除刚刚创建的「测试笔记.md」
        let fileTreeBtn = app.buttons["显示文件树"]
        XCTAssertTrue(fileTreeBtn.waitForExistence(timeout: 3))
        fileTreeBtn.tap()
        sleep(2)
        // 只匹配文件树 List 内的单元格，避免误匹配顶部地址栏里的同名按钮
        let createdCell = app.cells.containing(NSPredicate(format: "label CONTAINS '测试笔记.md'")).firstMatch
        XCTAssertTrue(createdCell.waitForExistence(timeout: 4), "新建的测试笔记应出现在文件树中")
        createdCell.swipeLeft()
        sleep(1)
        snap("06_swipe_delete_revealed")
        let deleteSwipeBtn = app.buttons["删除"].firstMatch
        XCTAssertTrue(deleteSwipeBtn.waitForExistence(timeout: 3), "左滑应出现删除按钮")
        deleteSwipeBtn.tap()
        sleep(1)
        XCTAssertFalse(createdCell.exists, "删除后测试笔记不应再存在")
        snap("07_after_swipe_delete")

        // 5. 打开「全特性样例.md」测试编辑器公式变灰、打字不跳首行与拷贝菜单
        let sampleRow = app.cells.containing(NSPredicate(format: "label CONTAINS '全特性样例.md'")).firstMatch
        XCTAssertTrue(sampleRow.waitForExistence(timeout: 4))
        sampleRow.tap()
        sleep(1)

        let textView = app.textViews.firstMatch
        XCTAssertTrue(textView.waitForExistence(timeout: 4))
        // 向下滚动两屏到「数学公式」一节，检查 $ 与 $$ 变灰效果
        textView.swipeUp()
        sleep(1)
        textView.swipeUp()
        sleep(1)
        snap("08_editor_math_gray")

        // 点击文本中段打字，确认绝不跳回首行
        textView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap()
        sleep(1)
        textView.typeText("TEST_OK")
        sleep(1)
        snap("09_editor_typing_in_place")

        // 双击选词检查系统编辑菜单（仅保留标准拷贝，无额外「拷贝为富文本」）
        textView.doubleTap()
        sleep(1)
        snap("10_edit_menu_copy")
        XCTAssertFalse(app.menuItems["拷贝为富文本"].exists, "编辑菜单不应再单独显示拷贝为富文本")

        // 撤销测试输入并收起键盘
        let dismissKb = app.buttons["收起键盘"]
        if dismissKb.exists {
            dismissKb.tap()
            sleep(1)
        }

        // 6. 切换 GFM 预览：验证 MathJax 公式与 Mermaid 自然样式
        let previewBtn = app.buttons["预览"]
        XCTAssertTrue(previewBtn.waitForExistence(timeout: 3))
        previewBtn.tap()
        sleep(4)
        snap("11_preview_mathjax")

        let webView = app.webViews.firstMatch
        if webView.waitForExistence(timeout: 3) {
            webView.swipeUp()
            sleep(2)
            snap("12_preview_mermaid")
        }

        // 退出预览回到编辑（先点顶部小胶囊展开已收起的底栏）
        let expandAfterPreview = app.buttons["展开地址栏与工具栏"]
        if expandAfterPreview.waitForExistence(timeout: 2) {
            expandAfterPreview.tap()
            sleep(1)
        }
        let exitPreviewBtn = app.buttons["退出预览"]
        if exitPreviewBtn.waitForExistence(timeout: 3) {
            exitPreviewBtn.tap()
            sleep(1)
        }

        // 打开外部挂载目录里的「复杂公式与图表.md」测 MathJax 复杂语法 + Mermaid
        if fileTreeBtn.waitForExistence(timeout: 3) {
            fileTreeBtn.tap()
            sleep(1)
            let complexRow = app.cells.containing(NSPredicate(format: "label CONTAINS '复杂公式与图表.md'")).firstMatch
            if !complexRow.waitForExistence(timeout: 2) {
                let extFolder = app.staticTexts["外部测试笔记"].firstMatch
                if extFolder.exists { extFolder.tap(); sleep(1) }
            }
            if complexRow.waitForExistence(timeout: 3) {
                complexRow.tap()
                sleep(1)
                snap("13a_complex_math_editor")
                if previewBtn.waitForExistence(timeout: 3) {
                    previewBtn.tap()
                    sleep(4)
                    snap("13b_complex_math_preview_top")
                    if webView.exists {
                        webView.swipeUp()
                        sleep(2)
                        snap("13c_complex_math_preview_bottom")
                    }
                    if expandAfterPreview.waitForExistence(timeout: 2) {
                        expandAfterPreview.tap()
                        sleep(1)
                    }
                    if exitPreviewBtn.waitForExistence(timeout: 3) {
                        exitPreviewBtn.tap()
                        sleep(1)
                    }
                }
            } else {
                let closeTree = app.buttons["关闭文件树"]
                if closeTree.exists { closeTree.tap(); sleep(1) }
            }
        }

        // 7. 多标签页与原生总览（验证无套娃截图）
        let overviewBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '切换标签页'")).firstMatch
        XCTAssertTrue(overviewBtn.waitForExistence(timeout: 3))
        overviewBtn.tap()
        sleep(1)
        let newTabBtn = app.buttons["新建标签页"]
        XCTAssertTrue(newTabBtn.waitForExistence(timeout: 3))
        newTabBtn.tap()
        sleep(1)

        // 标签页 2 打开「CJK强调测试.md」
        if fileTreeBtn.waitForExistence(timeout: 3) {
            fileTreeBtn.tap()
            sleep(1)
            let cjkRow = app.cells.containing(NSPredicate(format: "label CONTAINS 'CJK强调测试.md'")).firstMatch
            if cjkRow.waitForExistence(timeout: 3) {
                cjkRow.tap()
                sleep(1)
            }
        }

        // 标签页 3 打开「10万字长文.md」
        if overviewBtn.waitForExistence(timeout: 3) {
            overviewBtn.tap()
            sleep(1)
            if newTabBtn.waitForExistence(timeout: 3) {
                newTabBtn.tap()
                sleep(1)
            }
        }
        if fileTreeBtn.waitForExistence(timeout: 3) {
            fileTreeBtn.tap()
            sleep(1)
            let longRow = app.cells.containing(NSPredicate(format: "label CONTAINS '10万字长文.md'")).firstMatch
            if longRow.waitForExistence(timeout: 3) {
                longRow.tap()
                sleep(1)
            }
        }

        // 竖屏进入标签页总览，确认 3 张卡片均为纯内容截图、无顶栏/底栏套娃
        if overviewBtn.waitForExistence(timeout: 3) {
            overviewBtn.tap()
            sleep(1)
            snap("14_portrait_overview_3tabs")
            // 点第 1 张卡片返回
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.26, dy: 0.28)).tap()
            sleep(1)
            snap("15_after_select_tab1_portrait")
        }

        // 8. 横屏：顶部栏 + 液态玻璃标签条 + 切换标签页 + 向下滚动及时收起 + 横屏总览
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        snap("16_landscape_expanded")

        // 点标签条切到「CJK强调测试.md」
        let cjkTab = app.staticTexts["CJK强调测试.md"].firstMatch
        if cjkTab.waitForExistence(timeout: 3) {
            cjkTab.tap()
            sleep(1)
            snap("17_landscape_switched_tab2")
        }

        // 切到「10万字长文.md」并轻滚，验证横屏顶栏与标签条及时收起且无文字透映
        let longTab = app.staticTexts["10万字长文.md"].firstMatch
        if longTab.waitForExistence(timeout: 3) {
            longTab.tap()
            sleep(1)
        }
        let landscapeTV = app.textViews.firstMatch
        if landscapeTV.waitForExistence(timeout: 3) {
            landscapeTV.swipeUp()
            sleep(1)
            snap("18_landscape_collapsed_on_scroll")
            let expandPill = app.buttons["展开地址栏与工具栏"]
            XCTAssertTrue(expandPill.waitForExistence(timeout: 3), "横屏向下滚动后顶栏与标签条应及时收起")
            expandPill.tap()
            sleep(1)
        }

        // 横屏打开总览（验证 3 列 1.65 宽卡）
        if overviewBtn.waitForExistence(timeout: 3) {
            overviewBtn.tap()
            sleep(1)
            snap("19_landscape_overview_3tabs")
        }

        // 9. 竖屏逐个删完所有标签页：验证最后一个删完自动退出总览回到起始页
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        let close1 = app.buttons["关闭标签页"].firstMatch
        if close1.waitForExistence(timeout: 2) { close1.tap(); sleep(1); snap("20_after_close_1") }
        let close2 = app.buttons["关闭标签页"].firstMatch
        if close2.waitForExistence(timeout: 2) { close2.tap(); sleep(1); snap("21_after_close_2") }
        let close3 = app.buttons["关闭标签页"].firstMatch
        if close3.waitForExistence(timeout: 2) { close3.tap(); sleep(1); snap("22_after_close_last_auto_dismiss") }

        // 确认总览已自动关闭并回到起始页
        XCTAssertFalse(app.buttons["完成"].exists, "关闭最后一个标签页后总览应自动退出")
        XCTAssertTrue(app.staticTexts["斟酌"].waitForExistence(timeout: 3), "所有标签页删完后应回到干净起始页")
    }

    @MainActor
    func testComplexMathJaxDocument() throws {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        // 若上次运行已停在「复杂公式与图表.md」预览态，直接退回编辑态；否则从文件树打开
        let exitPrev = app.buttons["退出预览"]
        if exitPrev.waitForExistence(timeout: 2) && exitPrev.isHittable {
            exitPrev.tap()
            sleep(1)
        }
        if !app.buttons.matching(NSPredicate(format: "label CONTAINS '复杂公式与图表.md'")).firstMatch.exists {
            let fileTreeBtn = app.buttons["显示文件树"]
            XCTAssertTrue(fileTreeBtn.waitForExistence(timeout: 3))
            fileTreeBtn.tap()
            sleep(1)

            app.collectionViews.firstMatch.swipeUp()
            sleep(1)
            var complexCell = app.cells.containing(NSPredicate(format: "label CONTAINS '复杂公式与图表.md'")).firstMatch
            if !complexCell.exists {
                let extFolderLabel = app.staticTexts["外部测试笔记"].firstMatch
                if extFolderLabel.waitForExistence(timeout: 3) {
                    extFolderLabel.tap()
                    sleep(1)
                }
                app.collectionViews.firstMatch.swipeUp()
                sleep(1)
                complexCell = app.cells.containing(NSPredicate(format: "label CONTAINS '复杂公式与图表.md'")).firstMatch
            }
            snap("23a_filetree_ext_expanded")
            XCTAssertTrue(complexCell.waitForExistence(timeout: 4), "外部挂载文件夹里的复杂公式样例应可点击打开")
            complexCell.tap()
            sleep(1)
        }
        snap("23_complex_math_editor")

        // 切到预览验证 MathJax 渲染矩阵、化学式 \ce、\(...\)、\[...\]、裸 align、中文与价格不误判
        let previewBtn = app.buttons["预览"]
        XCTAssertTrue(previewBtn.waitForExistence(timeout: 3))
        previewBtn.tap()
        sleep(4)
        snap("24_complex_math_preview_top")

        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 3))
        webView.swipeUp()
        sleep(2)
        snap("25_complex_math_preview_mid")

        webView.swipeUp()
        sleep(2)
        snap("26_complex_math_preview_mermaid")
    }
}
