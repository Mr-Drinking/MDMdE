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
//   tap:标签                         点无障碍标签等于它的第一个元素
//   tapxy:x,y                        点屏幕上的位置
//   press:标签,秒                     长按元素
//   pressxy:x,y,秒                    长按位置
//   drag:x1,y1,x2,y2,按住秒,速度        按住后拖到另一处（速度：点每秒）
//   wait:秒
//   snap:名字                        截图
//   type:文字                         往当前焦点输入
//   tree:名字                         把界面元素树写成文本（量坐标用）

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
            case "tree":
                try? app.debugDescription.write(toFile: "\(dir)/\(argument).txt", atomically: true, encoding: .utf8)
            default:
                print("不认识的步骤：\(step)")
            }
        }
    }
}
