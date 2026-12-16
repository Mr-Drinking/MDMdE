// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 什么时候在专属 iCloud 容器里补建默认文件夹「斟酌笔记」。只排时机，不碰磁盘。
///
/// 两件事要记：
/// - 用户刚打开「使用iCloud云盘」：下一次容器接好时，没有「斟酌笔记」就补建，哪怕以前建过、容器里有别的东西。
///   这个请求只管一次，容器一时接不上就一直留着。
/// - 容器接好了，但元数据初扫还没完：先不建，等初扫完成再看。另一台设备可能已经建过，只是还没同步过来，
///   抢着建会撞出「斟酌笔记 2」。等的这段时间里容器不可用了、换了账号或者正在关闭云盘，这一次就作废。
///
/// 这两件事可以同时成立（等初扫的时候用户又拨了一次开关），所以是两个字段，不是一个三态的枚举；
/// 它们只经下面几个方法改。
public struct ICloudSeedSchedule: Equatable, Sendable {
    /// 一次补建：到容器的 `Documents/` 里看有没有「斟酌笔记」。
    public struct Request: Equatable, Sendable {
        public let documentsURL: URL
        /// 真：没有就建。假：只在从没建过、容器又是空的时候建。
        public let forceIfMissing: Bool

        public init(documentsURL: URL, forceIfMissing: Bool) {
            self.documentsURL = documentsURL
            self.forceIfMissing = forceIfMissing
        }
    }

    /// 用户打开了开关，还没等到容器接好。
    private var forcesOnNextAvailable = false
    /// 容器接好了，等元数据初扫完成再做的那一次。
    private var deferred: Request?

    public init() {}

    /// 有一次补建在等元数据初扫完成。
    public var hasDeferredRequest: Bool { deferred != nil }

    /// 用户打开了「使用iCloud云盘」。
    public mutating func userDidEnableDrive() {
        forcesOnNextAvailable = true
    }

    /// 容器接好了。
    /// - Parameter awaitsInitialGather: 开着元数据查询、初扫还没完成。
    /// - Returns: 现在就做的补建；要等初扫时为 nil，这一次记下来，由 `initialGatherDidFinish` 取出。
    public mutating func containerDidBecomeAvailable(at documentsURL: URL, awaitsInitialGather: Bool) -> Request? {
        let request = Request(documentsURL: documentsURL, forceIfMissing: forcesOnNextAvailable)
        forcesOnNextAvailable = false
        guard awaitsInitialGather else { return request }
        deferred = request
        return nil
    }

    /// 容器不再可用（连接中、已关闭、不可用）、换了 Apple 账号，或者正在关闭云盘：等初扫的那一次作废。
    /// 用户打开开关的请求不受影响。
    public mutating func cancelDeferredRequest() {
        deferred = nil
    }

    /// 元数据初扫完成了。
    /// - Returns: 等着的那一次补建；没有在等的，或者容器这时不可用（那一次留着不动），为 nil。
    public mutating func initialGatherDidFinish(isContainerAvailable: Bool) -> Request? {
        guard let request = deferred, isContainerAvailable else { return nil }
        deferred = nil
        return request
    }
}
