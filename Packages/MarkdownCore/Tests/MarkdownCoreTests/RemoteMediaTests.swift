// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 预览放行哪些远程图片和音视频（ADR-003「对不可信文稿设防」）。
final class RemoteMediaTests: XCTestCase {
    /// 没存过的按不加载；存过的照原样读回；认不出来的值（写坏了、以后版本加的）也按不加载，不能变成放行。
    func testStoredValueFallsBackToBlocked() {
        XCTAssertEqual(RemoteMediaPolicy(fromStored: nil), .blocked)
        for unknown in ["", "all", "HTTPS", "1"] {
            XCTAssertEqual(RemoteMediaPolicy(fromStored: unknown), .blocked, unknown)
        }
        for policy in RemoteMediaPolicy.allCases {
            XCTAssertEqual(RemoteMediaPolicy(fromStored: policy.rawValue), policy)
        }
    }

    /// 三档的内容安全策略各放行哪些网络来源。只有图片和音视频能放宽，别的一项都不变。
    func testContentSecurityPolicyOnlyWidensImagesAndMedia() {
        let expected: [RemoteMediaPolicy: Set<String>] = [
            .blocked: [], .httpsOnly: ["https:"], .httpsAndHTTP: ["https:", "http:"],
        ]
        for policy in RemoteMediaPolicy.allCases {
            let directives = Self.directives(policy.contentSecurityPolicy)
            for name in ["img-src", "media-src"] {
                XCTAssertEqual(directives[name]?.intersection(["https:", "http:"]), expected[policy], "\(policy)的\(name)")
                XCTAssertTrue(directives[name]?.isSuperset(of: ["'self'", "mdmde-asset:"]) == true, "工作区里的图片照常显示")
            }
            XCTAssertEqual(directives["default-src"], ["'none'"])
            XCTAssertEqual(directives["script-src"], ["'self'"])
            XCTAssertEqual(directives["style-src"], ["'self'", "'unsafe-inline'"])
            XCTAssertEqual(directives["font-src"], ["'self'", "data:"])
        }
    }

    /// 送出外壳时把页面里写的那一句整句换掉。页面和这里只要差一个字，替换就悄悄不生效，选哪一档都不放行：
    /// 所以拿仓库里已提交的产物核对，不能只看这边自己。
    func testDefaultPolicyIsExactlyTheOneInTheShippedPage() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
        for name in ["Web/Preview/dist/index.html", "Web/Preview/public/index.html"] {
            let html = try String(contentsOf: root.appending(path: name), encoding: .utf8)
            let tag = "content=\"\(RemoteMediaPolicy.blocked.contentSecurityPolicy)\""
            XCTAssertEqual(html.components(separatedBy: tag).count, 2, "\(name)里应当正好有一处默认的内容安全策略")
        }
    }

    private static func directives(_ policy: String) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for part in policy.split(separator: ";") {
            let words = part.split(separator: " ").map(String.init)
            guard let name = words.first else { continue }
            XCTAssertNil(result[name], "\(name)写了两遍，浏览器只认第一遍")
            result[name] = Set(words.dropFirst())
        }
        return result
    }
}
