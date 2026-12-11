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
            let overviewBtnInit = app.buttons.matching(NSPredicate(format: "label == '标签页'")).firstMatch
            if overviewBtnInit.waitForExistence(timeout: 3) {
                overviewBtnInit.tap()
                sleep(1)
                let moreTabsBtn = app.buttons["更多"]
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

        // 3. 文件树里长按「斟酌笔记」→「在此处…」→「新建文稿」，验证命名弹窗与创建（「＋」只剩打开，2026-12-12）
        let notesFolder = app.staticTexts["斟酌笔记"].firstMatch
        if !notesFolder.waitForExistence(timeout: 3) {
            MDMdEUITestSupport.showFileList(app)
        }
        XCTAssertTrue(notesFolder.waitForExistence(timeout: 3), "文件面板里应有「斟酌笔记」")
        notesFolder.press(forDuration: 0.8)
        let addHere = app.buttons["在此处…"]
        XCTAssertTrue(addHere.waitForExistence(timeout: 3), "文件夹长按菜单应有「在此处…」")
        addHere.tap()
        sleep(1)
        let newFileBtn = app.buttons["新建文稿"]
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
        let fileTreeBtn = FileListOpener(app: app)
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
        let dismissKb = app.buttons["隐藏键盘"]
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
                let closeTree = app.buttons["收起文件"]
                if closeTree.exists { closeTree.tap(); sleep(1) }
            }
        }

        // 7. 多标签页与原生总览（验证无套娃截图）
        let overviewBtn = app.buttons.matching(NSPredicate(format: "label == '标签页'")).firstMatch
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
            let fileTreeBtn = FileListOpener(app: app)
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

    @MainActor
    func testDarkModeDiagnostic() throws {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        // 若已有打开的文稿，先关闭全部标签页回到干净起始页
        if !app.buttons.matching(NSPredicate(format: "label CONTAINS '打开文件夹'")).firstMatch.waitForExistence(timeout: 2) {
            let overviewInit = app.buttons.matching(NSPredicate(format: "label == '标签页'")).firstMatch
            if overviewInit.waitForExistence(timeout: 3) {
                overviewInit.tap()
                sleep(1)
                let moreTabs = app.buttons["更多"]
                if moreTabs.waitForExistence(timeout: 2) {
                    moreTabs.tap()
                    sleep(1)
                    let closeAll = app.buttons["关闭所有标签页"]
                    if closeAll.waitForExistence(timeout: 2) {
                        closeAll.tap()
                        sleep(1)
                    }
                }
            }
        }

        // 1. 起始页（顶部满宽搜索栏、无版本号、底部带拉手 5 键栏）
        snap("v_01_startpage")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '斟酌 0.'")).firstMatch.exists, "起始页底部不应再显示版本号")

        // 验证起始页下「显示行号」禁用
        let moreBtn = app.buttons["更多"]
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 3))
        moreBtn.tap()
        sleep(1)
        snap("v_02_startpage_more_menu")
        let lineNumOnStart = app.buttons["显示行号"]
        if lineNumOnStart.exists {
            XCTAssertFalse(lineNumOnStart.isEnabled, "起始页上不应允许开关行号")
        }
        // 点击空白处收起菜单
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        sleep(1)

        // 2. 向上拖动底栏调出文件树（类地图/查找）
        let bottomStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.93))
        let bottomUp = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        bottomStart.press(forDuration: 0.05, thenDragTo: bottomUp)
        sleep(1)
        snap("v_03_filetree_dragged_up")

        // 验证顶栏右侧的「+」菜单只有「打开文件…」「打开文件夹…」，且无多选按钮（新建、导入在长按菜单里，2026-12-12）
        XCTAssertFalse(app.buttons["选择文件"].exists, "文件树不再有多选按钮")
        let plusBtn = app.buttons["打开"].firstMatch
        XCTAssertTrue(plusBtn.waitForExistence(timeout: 3), "文件树顶栏应有加号按钮")
        plusBtn.tap()
        sleep(1)
        snap("v_04_filetree_plus_menu")
        XCTAssertTrue(app.buttons["打开文件…"].waitForExistence(timeout: 2), "加号菜单应包含打开文件")
        XCTAssertFalse(app.buttons["新建文稿"].exists, "加号菜单不再有新建文稿")
        // 关闭加号菜单
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.52)).tap()
        sleep(1)

        // 3. 长按根文件夹菜单
        let rootFolder = app.staticTexts["斟酌笔记"].firstMatch
        if rootFolder.waitForExistence(timeout: 3) {
            rootFolder.press(forDuration: 0.8)
            sleep(1)
            snap("v_05_root_folder_context_menu")
            XCTAssertFalse(app.buttons["打开 Git"].exists, "未实现的打开 Git 占位项应已去掉")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.25)).tap()
            sleep(1)
        }

        // 4. 长按子文件夹 assets 菜单
        let assetsFolder = app.staticTexts["assets"].firstMatch
        if assetsFolder.waitForExistence(timeout: 3) {
            assetsFolder.press(forDuration: 0.8)
            sleep(1)
            snap("v_06_subfolder_context_menu")
            XCTAssertFalse(app.buttons["打开时间线"].exists, "未实现的打开时间线占位项应已去掉")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.25)).tap()
            sleep(1)
        }

        // 5. 长按文件菜单
        let welcomeCell = app.cells.containing(NSPredicate(format: "label CONTAINS '欢迎使用斟酌.md'")).firstMatch
        if welcomeCell.waitForExistence(timeout: 3) {
            welcomeCell.press(forDuration: 0.8)
            sleep(1)
            snap("v_07_file_context_menu")
            XCTAssertTrue(app.buttons["预览"].exists, "文件菜单应显示打开「预览」")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.25)).tap()
            sleep(1)
            // 点开 欢迎使用斟酌.md
            welcomeCell.tap()
            sleep(2)
        }

        // 6. 再拉出文件树点开 全特性样例.md，验证默认新建标签页（现在应有 2 个标签页）
        bottomStart.press(forDuration: 0.05, thenDragTo: bottomUp)
        sleep(1)
        let sampleCell = app.cells.containing(NSPredicate(format: "label CONTAINS '全特性样例.md'")).firstMatch
        if sampleCell.waitForExistence(timeout: 3) {
            sampleCell.tap()
            sleep(2)
        }
        let overview2 = app.buttons["切换标签页（当前2个）"]
        XCTAssertTrue(overview2.waitForExistence(timeout: 3), "文件栏点击文件默认应新建标签页")

        // 7. 打开行号检查行号与编辑区对齐，并检查设置面板新项
        moreBtn.tap()
        sleep(1)
        let toggleLineNums = app.buttons["显示行号"]
        if toggleLineNums.waitForExistence(timeout: 2) && toggleLineNums.isEnabled {
            toggleLineNums.tap()
            sleep(1)
        }
        snap("v_08_editor_linenums_aligned")

        // 8. 唤出键盘：检查独立撤销/前进胶囊 + 点击表格按钮弹出行列选择器
        let tv = app.textViews.firstMatch
        if tv.waitForExistence(timeout: 3) {
            tv.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            sleep(1)
            snap("v_09_formatbar_split_undo_redo")

            // 在格式栏中滚动找到「表格」按钮并点击
            let tableBtn = app.buttons["表格"]
            if !tableBtn.isHittable {
                let formatBarArea = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.54))
                let formatBarLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.54))
                formatBarArea.press(forDuration: 0.05, thenDragTo: formatBarLeft)
                sleep(1)
            }
            if tableBtn.waitForExistence(timeout: 2) {
                tableBtn.tap()
                sleep(1)
                snap("v_10_table_picker_popover")
                // 真正点击「插入 3×3 表格」验证插入生效并自动关闭弹窗
                let insertTableBtn = app.buttons["插入表格"]
                XCTAssertTrue(insertTableBtn.waitForExistence(timeout: 2), "表格弹窗应有插入 3×3 表格按钮")
                insertTableBtn.tap()
                sleep(1)
                snap("v_10b_table_inserted")
                let undoBtn = app.buttons["撤销"]
                if undoBtn.waitForExistence(timeout: 2) && undoBtn.isEnabled {
                    undoBtn.tap()
                    sleep(1)
                }
            }

            let dismissKb = app.buttons["隐藏键盘"]
            if dismissKb.waitForExistence(timeout: 2) {
                dismissKb.tap()
                sleep(1)
            }
            snap("v_11_after_keyboard_dismiss")
        }

        // 9. 向下滚动：验证上下控制栏收起后滚动条可移动区域拉长
        if tv.exists {
            tv.swipeUp()
            sleep(1)
            snap("v_12_collapsed_chrome_long_scrollbar")
            let expandPill = app.buttons["展开地址栏与工具栏"]
            if expandPill.waitForExistence(timeout: 2) {
                expandPill.tap()
                sleep(1)
            }
        }

        // 10. 设置面板确认「文件栏点击文件」设置项
        moreBtn.tap()
        sleep(1)
        let settingsBtn = app.buttons["设置"]
        if settingsBtn.waitForExistence(timeout: 2) {
            settingsBtn.tap()
            sleep(1)
            app.collectionViews.firstMatch.swipeUp()
            sleep(1)
            snap("v_13_settings_filetree_open_mode")
            let doneBtn = app.buttons["完成"]
            if doneBtn.exists { doneBtn.tap(); sleep(1) }
        }

        // 11. 切到预览截图
        let previewBtn = app.buttons["预览"]
        if previewBtn.waitForExistence(timeout: 3) {
            previewBtn.tap()
            sleep(3)
            snap("v_14_preview")
            let exitPreview = app.buttons["退出预览"]
            if exitPreview.exists { exitPreview.tap(); sleep(1) }
        }

        // 12. 新建一个起始页标签，停 1 秒让起始页截图完成，再进标签页总览验证：
        //     起始页有真实截图 + 总览顶部无遮罩 + 卡片顶部无模糊雾带
        let overviewBtn = app.buttons.matching(NSPredicate(format: "label == '标签页'")).firstMatch
        if overviewBtn.waitForExistence(timeout: 3) {
            overviewBtn.tap()
            sleep(1)
            let newTabBtn = app.buttons["新建标签页"]
            if newTabBtn.waitForExistence(timeout: 2) {
                newTabBtn.tap()
                sleep(2) // 等待起始页截图刷新
                if overviewBtn.waitForExistence(timeout: 2) {
                    overviewBtn.tap()
                    sleep(1)
                    snap("v_15_overview_startpage_shot_no_mask")
                    let doneBtn = app.buttons["完成"]
                    if doneBtn.exists { doneBtn.tap(); sleep(1) }
                }
            }
        }

        // 13. 横屏（iPhone 13 mini compact × compact）：
        //     验证上方控制栏不再偏上 + 左上角强制切为侧边栏按钮并可滑出原生浮层侧边栏
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(1)
        snap("v_16_landscape_top_bar_spacing")
        let sidebarBtn = app.buttons.matching(NSPredicate(format: "label == '显示边栏' OR label == '隐藏边栏'")).firstMatch
        XCTAssertTrue(sidebarBtn.waitForExistence(timeout: 3), "小屏手机横屏也应强制启用侧边栏按钮")
        sidebarBtn.tap()
        sleep(1)
        snap("v_17_landscape_forced_sidebar_open")

        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testInAppSettingsThemeSwitch() throws {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        // 先确保进入「全特性样例.md」编辑区（如果当前在起始页，直接点「最近」里的全特性样例.md 或拉出文件树点开）
        if !app.textViews.firstMatch.waitForExistence(timeout: 2) {
            let recentSample = app.buttons.matching(NSPredicate(format: "label CONTAINS '全特性样例.md'")).firstMatch
            if recentSample.waitForExistence(timeout: 2) {
                recentSample.tap()
                sleep(2)
            } else {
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
        }
        let exitPreviewInit = app.buttons["退出预览"]
        if exitPreviewInit.waitForExistence(timeout: 1) && exitPreviewInit.isHittable {
            exitPreviewInit.tap()
            sleep(1)
        }
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 3), "应已进入编辑器")

        let moreBtn = app.buttons["更多"]
        let settingsBtn = app.buttons["设置"]
        let themePicker = app.buttons.matching(NSPredicate(format: "label CONTAINS '主题'")).firstMatch
        let doneBtn = app.buttons["完成"]

        // 1. 在 App 设置里切到「深色」
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 3))
        moreBtn.tap()
        sleep(1)
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 2))
        settingsBtn.tap()
        sleep(1)
        XCTAssertTrue(themePicker.waitForExistence(timeout: 3))
        themePicker.tap()
        sleep(1)
        app.buttons["深色"].firstMatch.tap()
        sleep(1)
        snap("ts2_01_settings_inapp_dark")
        if doneBtn.exists { doneBtn.tap(); sleep(1) }

        // 检查编辑器、行号、YAML 代码块底色
        snap("ts2_02_editor_inapp_dark")

        // 唤出键盘与格式栏检查深色 + 点表格看修复高度后的表格弹窗
        let tv = app.textViews.firstMatch
        tv.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        sleep(1)
        snap("ts2_03_keyboard_formatbar_inapp_dark")

        let tableBtn = app.buttons["表格"]
        if !tableBtn.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.54))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.54)))
            sleep(1)
        }
        if tableBtn.waitForExistence(timeout: 2) {
            tableBtn.tap()
            sleep(1)
            snap("ts2_03b_table_picker_fixed_height")
            let insertBtn = app.buttons["插入表格"]
            if insertBtn.waitForExistence(timeout: 2) {
                insertBtn.tap()
                sleep(1)
                let undoBtn = app.buttons["撤销"]
                if undoBtn.waitForExistence(timeout: 2) && undoBtn.isEnabled {
                    undoBtn.tap()
                    sleep(1)
                }
            }
        }
        let dismissKb = app.buttons["隐藏键盘"]
        if dismissKb.waitForExistence(timeout: 2) { dismissKb.tap(); sleep(1) }

        // 检查预览页在 App 内深色模式下的显示
        let previewBtn = app.buttons["预览"]
        if previewBtn.waitForExistence(timeout: 3) {
            previewBtn.tap()
            sleep(3)
            snap("ts2_04_preview_inapp_dark")
            let exitPreview = app.buttons["退出预览"]
            if exitPreview.exists { exitPreview.tap(); sleep(1) }
        }

        // 2. 在 App 设置里切到「浅色」：验证设置页本身、编辑器、键盘格式栏与预览页立刻全切回浅色！
        moreBtn.tap()
        sleep(1)
        settingsBtn.tap()
        sleep(1)
        themePicker.tap()
        sleep(1)
        app.buttons["浅色"].firstMatch.tap()
        sleep(1)
        snap("ts2_05_settings_inapp_light")
        if doneBtn.exists { doneBtn.tap(); sleep(1) }
        snap("ts2_06_editor_inapp_light")

        tv.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        sleep(1)
        snap("ts2_07_keyboard_formatbar_inapp_light")
        if dismissKb.waitForExistence(timeout: 2) { dismissKb.tap(); sleep(1) }

        if previewBtn.waitForExistence(timeout: 3) {
            previewBtn.tap()
            sleep(3)
            snap("ts2_08_preview_inapp_light")
            let exitPreview = app.buttons["退出预览"]
            if exitPreview.exists { exitPreview.tap(); sleep(1) }
        }

        // 恢复「跟随系统」
        moreBtn.tap()
        sleep(1)
        settingsBtn.tap()
        sleep(1)
        themePicker.tap()
        sleep(1)
        app.buttons["跟随系统"].firstMatch.tap()
        sleep(1)
        if doneBtn.exists { doneBtn.tap(); sleep(1) }
    }

    /// 设置 → 关于 → 法律信息：GPL 声明、许可证全文、第三方组件的许可证都能打开（GPLv3 第 5(d) 条，ADR-009）
    @MainActor
    func testLegalInformationPage() throws {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        openSampleDocumentIfNeeded(app)

        let moreBtn = app.buttons["更多"]
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 3))
        moreBtn.tap()
        let settingsBtn = app.buttons["设置"]
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 2))
        settingsBtn.tap()
        sleep(1)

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

    /// 起始页时先打开「全特性样例.md」，让底栏的「更多菜单」出现（同 testInAppSettingsThemeSwitch 的做法）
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
