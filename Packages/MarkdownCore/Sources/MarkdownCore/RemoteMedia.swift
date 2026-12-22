// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 预览加载哪些远程图片和音视频，就是设置里选的那一档（ADR-003「对不可信文稿设防」）。
///
/// 默认不加载：加载了，存放图片的网站就知道用户打开了这篇文稿。选了哪一档，所有文稿都照那一档直接生效，不逐篇询问。
/// App对网页内容放开了系统的App传输安全（`project.yml`），http拦不拦只靠这里给出的内容安全策略。
public enum RemoteMediaPolicy: String, CaseIterable, Identifiable, Sendable {
    case blocked = "none"
    case httpsOnly = "https"
    case httpsAndHTTP = "http"

    public var id: Self { self }

    /// 没存过、存的值认不出来，都按不加载算。
    public init(fromStored raw: String?) {
        self = raw.flatMap(Self.init(rawValue:)) ?? .blocked
    }

    /// 预览外壳的内容安全策略。`.blocked`这一份和`Web/Preview/public/index.html`里写的一字不差：
    /// 送出外壳时按它整句替换，对不上就选哪一档都不放行（`RemoteMediaTests`拿已提交的产物核对）。
    public var contentSecurityPolicy: String {
        let remote = switch self {
        case .blocked: ""
        case .httpsOnly: "https: "
        case .httpsAndHTTP: "https: http: "
        }
        return "default-src 'none'; img-src 'self' mdmde-asset: \(remote)data: blob:; "
            + "media-src 'self' mdmde-asset: \(remote)blob:; "
            + "style-src 'self' 'unsafe-inline'; font-src 'self' data:; script-src 'self'"
    }
}
