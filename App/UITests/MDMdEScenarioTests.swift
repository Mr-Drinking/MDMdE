// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 按脚本操作界面并截图，给人看界面用（不做断言）。脚本从环境变量 MDMDE_UITEST_SCENARIO 读，
// xcodebuild 前加 TEST_RUNNER_ 前缀传进来；截图写到 MDMDE_UITEST_SHOT_DIR。没设脚本时跳过。
// 这样改脚本不用重新编译测试，配合 test-without-building 反复跑。
//
// 步骤用「;」分隔，参数用「,」分隔，坐标是 0～1 的比例：
//   portrait / landscape            转屏
//   reset                           关掉所有标签页回到起始页
//   open:名称                        在文件列表里打开名字包含它的文稿
//   quickopen:名字                    在地址栏输入名字回车，打开最匹配的文稿
//   tap:标签                         点无障碍标签等于它的第一个元素
//   tapxy:x,y                        点屏幕上的位置
//   press:标签,秒                     长按元素
//   pressxy:x,y,秒                    长按位置
//   drag:x1,y1,x2,y2,按住秒,速度        按住后拖到另一处（速度：点每秒）
//   wait:秒
//   snap:名字                        截图
//   type:文字                         往当前焦点输入
//   typefile:路径                     把文本文件的内容输进当前焦点
//   tree:名字                         把界面元素树写成文本（量坐标用）
//   tapc:文字                         点标签包含它的第一个可点元素
//   pressc:文字,秒                    长按标签包含它的第一个可点元素
//   showfiles                         把文件面板拉到全高
//   settings                          从「更多」菜单打开设置
//   clipimage:路径                    把图片放进剪贴板（png/jpeg/heic/gif）
//   clipmixed:图片路径,文本路径        剪贴板里同时放图片和纯文字（测「文字优先」）
//   cliptext:路径                     把文本文件的内容放进剪贴板
//   clipurl:网址                      把一段文字（网址）放进剪贴板
//   clipfiles:路径1,路径2              把若干文件地址放进剪贴板（Files 里拷贝文件的样子）
//   clipfileproviders:路径1,路径2      按文件内容放进剪贴板（「文件」App 拷贝的样子，登记 public.jpeg 等具体类型）
//   clipuiimage:路径                  用 UIPasteboard.image 放一张图片
//   cmdv                              按 ⌘V
//   fieldpaste:路径                   点第一个输入框、全选，再粘贴文本文件的内容
//   dumpvalue:名字                    把编辑器的文字写成 <名字>.value.txt
//   dumpfield:名字                    把第一个输入框的值写成 <名字>.field.txt
//   relaunch                          关掉再打开 App
//   hidekb                            收起键盘
//   swipeup / swipedown               整页滑动
//   tapeditor                         点编辑器正文
//   dismiss                           点设置右上角的「完成」
//   navback                           点导航栏返回
//   fieldclear                        清空第一个输入框
//   fielderase:次数                   点第一个输入框，按若干次退格（默认 30 次）
//   fieldselectall                    长按第一个输入框，点菜单里的「全选」
//   fielddeletekey                    往当前焦点按一次退格
//   clipinfo:名字                     把剪贴板里的类型写成 <名字>.clip.txt
//   presseditor:秒                    长按编辑器
//   doubleeditor                      双击编辑器
//   menupaste                         双击编辑器后点菜单里的「粘贴」
//   swapaste:图片路径                  先用文字调出编辑菜单，换成图片剪贴板后点「粘贴」（模拟器没有硬件键盘时的替代）
//   swappastemixed:图片路径,文本路径    同上，换成图文混排的剪贴板
//   home                              回主屏
//   backtoapp                         从别的 App 回到斟酌
//   springok                          点系统弹窗里的「好」
//   photos                            打开「照片」
//   phototree:名字                    把「照片」的界面元素树写成文本
//   phototap:文字 / photopress:文字    在「照片」里点按 / 长按标签包含它的元素
//   photoshot:名字                    截整个屏幕（停在别的 App 时用）
//   movefile:原路径,新路径             移动文件（模拟外部原件暂时用不了）
//   removefile:路径                   删除文件
//   writefile:路径,文本路径            写文件
//   mkdir:路径                        建文件夹（连同上层）
//   mark:名字                         写一个空文件当标记，供外面的脚本等待

import UIKit
import UniformTypeIdentifiers
import XCTest

final class MDMdEScenarioTests: XCTestCase {
    @MainActor
    func testScenario() throws {
        let env = ProcessInfo.processInfo.environment
        guard let script = env["MDMDE_UITEST_SCENARIO"], !script.isEmpty else {
            throw XCTSkip("没有设置 MDMDE_UITEST_SCENARIO")
        }
        let dir = env["MDMDE_UITEST_SHOT_DIR"] ?? NSTemporaryDirectory()
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let app = XCUIApplication()
        app.launch()
        sleep(2)

        for rawStep in script.split(separator: ";") {
            let step = rawStep.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !step.isEmpty else { continue }
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let command = parts[0]
            let argument = parts.count > 1 ? parts[1] : ""
            let numbers = argument.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }

            func point(_ x: Double, _ y: Double) -> XCUICoordinate {
                app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
            }
            func element(_ label: String) -> XCUIElement {
                app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            }
            func firstContaining(_ text: String) -> XCUIElement {
                let predicate = NSPredicate(format: "label CONTAINS %@", text)
                for type in [XCUIElement.ElementType.button, .cell, .staticText, .textField, .switch, .segmentedControl, .menuItem] {
                    let query = app.descendants(matching: type).matching(predicate)
                    let count = min(query.count, 8)
                    for index in 0..<count {
                        let candidate = query.element(boundBy: index)
                        if candidate.exists && candidate.isHittable { return candidate }
                    }
                }
                return app.descendants(matching: .any).matching(predicate).firstMatch
            }
            func readText(_ path: String) -> String? {
                try? String(contentsOfFile: path, encoding: .utf8)
            }
            func imageType(_ path: String) -> UTType {
                switch (path as NSString).pathExtension.lowercased() {
                case "jpg", "jpeg": return .jpeg
                case "heic", "heif": return .heic
                case "gif": return .gif
                default: return .png
                }
            }
            func setClipboardImage(_ path: String, text: String? = nil) {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                    print("读不到图片：\(path)")
                    return
                }
                var item: [String: Any] = [imageType(path).identifier: data]
                if let text, !text.isEmpty {
                    item[UTType.utf8PlainText.identifier] = text
                }
                UIPasteboard.general.setItems([item], options: [:])
            }

            switch command {
            case "portrait":
                XCUIDevice.shared.orientation = .portrait
                sleep(2)
            case "landscape":
                XCUIDevice.shared.orientation = .landscapeLeft
                sleep(2)
            case "reset":
                MDMdEUITestSupport.resetToStartPage(app)
            case "open":
                _ = MDMdEUITestSupport.openDocument(named: argument, in: app)
            case "quickopen":
                // 点地址栏，输入名字回车，打开最匹配的文稿
                let address = app.descendants(matching: .any).matching(NSPredicate(format: "label == '搜索或输入路径' OR label CONTAINS '.md'")).firstMatch
                if address.waitForExistence(timeout: 3) {
                    address.tap()
                    sleep(1)
                    app.typeText(argument + "\n")
                    sleep(2)
                } else {
                    print("找不到：地址栏")
                }
            case "tap":
                let target = element(argument)
                if target.waitForExistence(timeout: 3) {
                    target.tap()
                } else {
                    print("找不到：\(argument)")
                }
            case "tapxy":
                point(numbers[0], numbers[1]).tap()
            case "press":
                let pieces = argument.split(separator: ",").map(String.init)
                let target = element(pieces[0])
                let seconds = pieces.count > 1 ? Double(pieces[1]) ?? 1 : 1
                if target.waitForExistence(timeout: 3) {
                    target.press(forDuration: seconds)
                } else {
                    print("找不到：\(pieces[0])")
                }
            case "pressxy":
                point(numbers[0], numbers[1]).press(forDuration: numbers.count > 2 ? numbers[2] : 1)
            case "drag":
                let hold = numbers.count > 4 ? numbers[4] : 0.6
                let velocity = numbers.count > 5 ? numbers[5] : 400
                point(numbers[0], numbers[1]).press(
                    forDuration: hold,
                    thenDragTo: point(numbers[2], numbers[3]),
                    withVelocity: XCUIGestureVelocity(rawValue: velocity),
                    thenHoldForDuration: 0.3
                )
            case "wait":
                Thread.sleep(forTimeInterval: numbers.first ?? 1)
            case "snap":
                let shot = XCUIScreen.main.screenshot()
                try? shot.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(argument).png"))
            case "type":
                app.typeText(argument)
            case "typefile":
                if let text = readText(argument) {
                    app.typeText(text)
                } else {
                    print("读不到文本：\(argument)")
                }
            case "tree":
                try? app.debugDescription.write(toFile: "\(dir)/\(argument).txt", atomically: true, encoding: .utf8)
            case "tapc":
                let target = firstContaining(argument)
                if target.waitForExistence(timeout: 3), target.isHittable {
                    target.tap()
                } else {
                    print("找不到：\(argument)")
                }
            case "pressc":
                let pieces = argument.split(separator: ",", maxSplits: 1).map(String.init)
                let target = firstContaining(pieces[0])
                let seconds = pieces.count > 1 ? Double(pieces[1]) ?? 1 : 1
                if target.waitForExistence(timeout: 3) {
                    target.press(forDuration: seconds)
                } else {
                    print("找不到：\(pieces[0])")
                }
            case "showfiles":
                MDMdEUITestSupport.showFileList(app)
            case "settings":
                let more = app.buttons["更多"].firstMatch
                if more.waitForExistence(timeout: 3) {
                    more.tap()
                    sleep(1)
                    let settings = firstContaining("设置")
                    if settings.waitForExistence(timeout: 3) {
                        settings.tap()
                        sleep(2)
                    } else {
                        print("找不到：设置")
                    }
                } else {
                    print("找不到：更多")
                }
            case "clipimage":
                setClipboardImage(argument)
            case "clipmixed":
                let pieces = argument.split(separator: ",", maxSplits: 1).map(String.init)
                setClipboardImage(pieces[0], text: pieces.count > 1 ? readText(pieces[1]) : nil)
            case "cliptext":
                if let text = readText(argument) {
                    UIPasteboard.general.string = text
                } else {
                    print("读不到文本：\(argument)")
                }
            case "clipurl":
                UIPasteboard.general.string = argument
            case "clipfiles":
                let urls = argument.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
                UIPasteboard.general.setItems(urls.map { [UTType.fileURL.identifier: $0.dataRepresentation] }, options: [:])
            case "clipfileproviders":
                // 像「文件」App 那样按文件内容放进剪贴板（注册 public.jpeg 等具体类型）
                let urls = argument.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
                let providers = urls.compactMap { NSItemProvider(contentsOf: $0) }
                UIPasteboard.general.setItemProviders(providers, localOnly: false, expirationDate: nil)
            case "cmdv":
                app.typeKey("v", modifierFlags: .command)
                sleep(1)
            case "fieldpaste":
                let field = app.textFields.firstMatch
                if field.waitForExistence(timeout: 3) {
                    field.tap()
                    sleep(1)
                    app.typeKey("a", modifierFlags: .command)
                    if let text = readText(argument) {
                        UIPasteboard.general.string = text
                    }
                    app.typeKey("v", modifierFlags: .command)
                    sleep(1)
                } else {
                    print("找不到输入框")
                }
            case "dumpvalue":
                let value = (app.textViews.firstMatch.value as? String) ?? ""
                try? value.write(toFile: "\(dir)/\(argument).value.txt", atomically: true, encoding: .utf8)
            case "dumpfield":
                let value = (app.textFields.firstMatch.value as? String) ?? ""
                try? value.write(toFile: "\(dir)/\(argument).field.txt", atomically: true, encoding: .utf8)
            case "relaunch":
                app.terminate()
                sleep(1)
                app.launch()
                sleep(3)
            case "hidekb":
                let hide = app.buttons["隐藏键盘"].firstMatch
                if hide.waitForExistence(timeout: 2), hide.isHittable {
                    hide.tap()
                    sleep(1)
                }
            case "swipeup":
                app.swipeUp()
                sleep(1)
            case "swipedown":
                app.swipeDown()
                sleep(1)
            case "tapeditor":
                let editor = app.textViews.firstMatch
                if editor.waitForExistence(timeout: 3) {
                    editor.tap()
                    sleep(1)
                } else {
                    print("找不到编辑器")
                }
            case "dismiss":
                let done = MDMdEUITestSupport.overviewButton("完成", in: app)
                if done.waitForExistence(timeout: 3) {
                    done.tap()
                    sleep(1)
                } else {
                    print("找不到：完成")
                }
            case "navback":
                let back = app.navigationBars.buttons.matching(NSPredicate(format: "label != '完成'")).firstMatch
                if back.waitForExistence(timeout: 3) {
                    back.tap()
                    sleep(1)
                } else {
                    print("找不到导航栏返回")
                }
            case "fieldclear":
                let field = app.textFields.firstMatch
                if field.waitForExistence(timeout: 3) {
                    field.tap()
                    sleep(1)
                    app.typeKey("a", modifierFlags: .command)
                    app.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
                    sleep(1)
                } else {
                    print("找不到输入框")
                }
            case "fielderase":
                // 按退格清空，次数给个上限（默认 30）
                let field = app.textFields.firstMatch
                let count = Int(numbers.first ?? 30)
                if field.waitForExistence(timeout: 3) {
                    field.tap()
                    sleep(1)
                    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
                    sleep(1)
                } else {
                    print("找不到输入框")
                }
            case "fieldselectall":
                let field = app.textFields.firstMatch
                if field.waitForExistence(timeout: 3) {
                    field.tap()
                    sleep(1)
                    field.press(forDuration: 1.0)
                    sleep(1)
                    let all = firstContaining("全选")
                    if all.waitForExistence(timeout: 2) {
                        all.tap()
                        sleep(1)
                    } else {
                        print("菜单里没有全选")
                    }
                } else {
                    print("找不到输入框")
                }
            case "fielddeletekey":
                app.typeText(XCUIKeyboardKey.delete.rawValue)
                sleep(1)
            case "clipinfo":
                let board = UIPasteboard.general
                let info = "types=\(board.types)\nhasImages=\(board.hasImages)\nhasStrings=\(board.hasStrings)\nnumberOfItems=\(board.numberOfItems)\n"
                try? info.write(toFile: "\(dir)/\(argument).clip.txt", atomically: true, encoding: .utf8)
            case "presseditor":
                let editor = app.textViews.firstMatch
                if editor.waitForExistence(timeout: 3) {
                    editor.press(forDuration: numbers.first ?? 1.2)
                    sleep(1)
                } else {
                    print("找不到编辑器")
                }
            case "doubleeditor":
                let editor = app.textViews.firstMatch
                if editor.waitForExistence(timeout: 3) {
                    editor.doubleTap()
                    sleep(1)
                } else {
                    print("找不到编辑器")
                }
            case "menupaste":
                let editor = app.textViews.firstMatch
                if editor.waitForExistence(timeout: 3) {
                    editor.doubleTap()
                    sleep(1)
                }
                let paste = firstContaining("粘贴")
                if paste.waitForExistence(timeout: 2) {
                    paste.tap()
                    sleep(2)
                } else {
                    print("菜单里没有粘贴")
                }
            case "swapaste", "swappastemixed":
                // 图片剪贴板时系统菜单里不出现「粘贴」，先用文字把菜单调出来，
                // 菜单还在的时候把剪贴板换成图片，再点菜单里的「粘贴」。
                let pieces = argument.split(separator: ",", maxSplits: 1).map(String.init)
                UIPasteboard.general.string = "占位"
                let editor = app.textViews.firstMatch
                if editor.waitForExistence(timeout: 3) {
                    editor.doubleTap()
                    sleep(1)
                } else {
                    print("找不到编辑器")
                }
                let paste = firstContaining("粘贴")
                if paste.waitForExistence(timeout: 2) {
                    if command == "swapaste" {
                        setClipboardImage(pieces[0])
                    } else {
                        setClipboardImage(pieces[0], text: pieces.count > 1 ? readText(pieces[1]) : nil)
                    }
                    paste.tap()
                    sleep(2)
                } else {
                    print("菜单里没有粘贴")
                }
            case "clipuiimage":
                if let image = UIImage(contentsOfFile: argument) {
                    UIPasteboard.general.image = image
                } else {
                    print("读不到图片：\(argument)")
                }
            case "photos":
                let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
                photos.launch()
                sleep(4)
            case "phototree":
                let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
                try? photos.debugDescription.write(toFile: "\(dir)/\(argument).txt", atomically: true, encoding: .utf8)
            case "phototap":
                let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
                let target = photos.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", argument)).firstMatch
                if target.waitForExistence(timeout: 3), target.isHittable {
                    target.tap()
                    sleep(2)
                } else {
                    print("照片里找不到：\(argument)")
                }
            case "photopress":
                let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
                let target = photos.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", argument)).firstMatch
                if target.waitForExistence(timeout: 3) {
                    target.press(forDuration: 1.2)
                    sleep(2)
                } else {
                    print("照片里找不到：\(argument)")
                }
            case "photoshot":
                let shot = XCUIScreen.main.screenshot()
                try? shot.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(argument).png"))
            case "backtoapp":
                app.activate()
                sleep(2)
            case "home":
                XCUIDevice.shared.press(.home)
                sleep(2)
            case "springok":
                let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
                let ok = springboard.buttons["好"].firstMatch
                if ok.waitForExistence(timeout: 2) {
                    ok.tap()
                    sleep(1)
                } else {
                    print("SpringBoard 没有好")
                }
            case "movefile":
                let pieces = argument.split(separator: ",", maxSplits: 1).map(String.init)
                if pieces.count == 2 {
                    try? FileManager.default.moveItem(atPath: pieces[0], toPath: pieces[1])
                } else {
                    print("movefile 要两个路径")
                }
            case "removefile":
                try? FileManager.default.removeItem(atPath: argument)
            case "mkdir":
                try? FileManager.default.createDirectory(atPath: argument, withIntermediateDirectories: true)
            case "writefile":
                let pieces = argument.split(separator: ",", maxSplits: 1).map(String.init)
                if pieces.count == 2, let text = readText(pieces[1]) {
                    try? text.write(toFile: pieces[0], atomically: true, encoding: .utf8)
                }
            case "mark":
                try? Data().write(to: URL(fileURLWithPath: "\(dir)/\(argument).marker"))
            default:
                print("不认识的步骤：\(step)")
            }
        }
    }
}
