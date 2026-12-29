// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

// 各个测试文件共用的工具。只有一个文件用得到的，留在那个文件里。

extension SessionPool {
    /// 照横幅上的「关闭标签页」放弃一篇，等它收完尾离开会话池。没核准的（版本旧了、别处正在关）什么都不动。
    func discardAndWait(id: SessionID, revision: Int) async {
        guard let session = session(id: id),
              discardNow(id: id, revision: revision, text: session.currentText, willClose: {}) else { return }
        while self.session(id: id) === session { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

extension WorkspaceStore {
    /// 直接让 iCloud 失联：和 App 一样先记下冻结，再撤索引，容器地址也取不到了。连打开着的文稿一起冻结的，用同步服务送信号。
    func loseICloud() {
        _ = applyICloudFreezeSignal(.unavailable(.containerUnavailable))
        withdrawICloudIndex()
        setICloudStateWhileFrozen(.unavailable(.containerUnavailable), announcedGeneration: iCloudImportFence.generation)
    }
}

/// 只放在内存里的偏好，每条用例一份，彼此不沾。
/// 不用 `UserDefaults(suiteName:)`：模拟器的偏好服务给每个名字留着一个打开的目录，到重启模拟器才放，
/// 攒到两百多个就再也写不进，整套连跑时排在后面的用例会失败，单独跑又都能过。
final class MemoryDefaults: UserDefaults {
    private let lock = NSLock()
    private var values: [String: Any]

    /// `other`：接着那一份此刻的内容，之后各写各的。
    init(copying other: MemoryDefaults? = nil) {
        values = other.map { other in other.lock.withLock { other.values } } ?? [:]
        super.init(suiteName: nil)!
    }

    // 其余的读写（`bool`、`data`、`set(_: Bool…)`）都从这三个走
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    override func set(_ value: Any?, forKey key: String) {
        // 和真的一样，存不进去的类型当场就停
        precondition(value.map { PropertyListSerialization.propertyList($0, isValidFor: .binary) } ?? true, "偏好存不了这种值：\(key)")
        lock.withLock { values[key] = value }
    }
}

extension UserDefaults {
    /// 存好这几条收藏，第一条最新。iCloud 里的，`kv` 里已经有的照它的记录存。
    func saveFavorites(_ paths: [WorkspacePath], folders: Set<WorkspacePath> = [], matching kv: InMemoryCloudKVStore? = nil) {
        let now = Date().timeIntervalSince1970
        let entries = paths.enumerated().map { offset, path in
            let entry = FavoriteEntry(
                path: path, isFolder: folders.contains(path), addedAt: now - Double(offset)
            )
            return kv?.favoriteRecords.first { $0.key == entry.syncRecord?.key }.flatMap { FavoriteEntry(record: $0) } ?? entry
        }
        set(FavoriteEntryStorage.encode(entries), forKey: "mdmde_favoriteEntries_v2")
    }

    /// 写成和 `kv` 同步过的样子：开关开着，账号确认过，基线里是两边都有的收藏，设置都是默认值。收藏先存好再调。
    func markAsSyncing(with kv: InMemoryCloudKVStore, account: Data? = nil) {
        struct Preferences: Encodable { let marker: String, values: [String: SyncedPreferenceValue] = [:] }
        struct Favorites: Encodable { let marker: String, records: [String: FavoriteSyncRecord] }
        let marker = kv.stringStorage[PreferencesSyncEngine.cloudMarkerKey] ?? "上次的标记"
        kv.stringStorage[PreferencesSyncEngine.cloudMarkerKey] = marker
        var records: [String: FavoriteSyncRecord] = [:]
        if case .entries(let entries) = FavoriteEntryStorage.decode(data(forKey: "mdmde_favoriteEntries_v2")) {
            let mine = FavoriteEntries.syncRecords(entries)
            for record in kv.favoriteRecords where mine[record.key] == record { records[record.key] = record }
        }
        set(true, forKey: PreferencesSyncEngine.syncEnabledDefaultsKey)
        set(account ?? Data(), forKey: PreferencesSyncEngine.confirmedAccountDefaultsKey)
        set(try? JSONEncoder().encode(Preferences(marker: marker)), forKey: PreferencesSyncEngine.preferencesBaselineDefaultsKey)
        set(try? JSONEncoder().encode(Favorites(marker: marker, records: records)), forKey: PreferencesSyncEngine.favoritesBaselineDefaultsKey)
    }
}

extension UIView {
    /// 里面头一个叫这个名字的按钮。
    func button(_ label: String) -> UIButton? { firstInTree { view in (view as? UIButton).flatMap { $0.accessibilityLabel == label ? $0 : nil } } }

    /// 里面所有合意的视图，从外到里。
    func allInTree<Found>(_ pick: (UIView) -> Found?) -> [Found] { (pick(self).map { [$0] } ?? []) + subviews.flatMap { $0.allInTree(pick) } }

    /// 屏幕上此刻画着多少点查找气泡的那种黄。系统画的气泡问不到，只能看画面。
    var highlightedPoints: Int { countPoints { $0 > 200 && $1 > 170 && $2 < 90 } }

    /// 屏幕上此刻这一块里，有多少点的颜色（红、绿、蓝）符合条件。不给 `area` 就看整个视图；`area` 是视图自己的坐标。
    func countPoints(in area: CGRect? = nil, where matches: (UInt8, UInt8, UInt8) -> Bool) -> Int {
        let width = Int(bounds.width), height = Int(bounds.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in drawHierarchy(in: CGRect(origin: .zero, size: bounds.size), afterScreenUpdates: false) }
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!.draw(image.cgImage!, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let shown = (area?.offsetBy(dx: -bounds.minX, dy: -bounds.minY) ?? .infinite).intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !shown.isEmpty else { return 0 }
        var count = 0
        for y in Int(shown.minY.rounded())..<Int(shown.maxY.rounded()) {
            for x in Int(shown.minX.rounded())..<Int(shown.maxX.rounded()) {
                let start = (y * width + x) * 4
                if matches(pixels[start], pixels[start + 1], pixels[start + 2]) { count += 1 }
            }
        }
        return count
    }
}

/// 用例故意卡住的东西（占着写的文件夹、不返回的扫描）最多卡多少秒，免得用例中途失败了还一直占着。
/// 要比 `waitUntil` 的上限长得多：短了，「不被它拖住」的用例会等到它自己放开，什么也没测到。
let holdLimit: TimeInterval = 60

extension XCTestCase {
    /// 等条件成立，成立了马上往下走。等满了报错，这条用例到此为止。
    /// 上限放得宽：几台模拟器一起跑、机器忙的时候也够。只有「要在多久以内」本身是要求时才另给 `timeout`，
    /// 而且要比 `holdLimit` 短得多。
    @MainActor @nonobjc
    func waitUntil(
        _ what: @autoclosure () -> String = "", timeout: TimeInterval = 15,
        file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async throws {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition() {
            guard Date() < deadline else {
                let what = what()
                XCTFail(what.isEmpty ? "等待超时" : "等不到：\(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 真的转屏。刚转完又来请求，系统会不理，没转过去就再请求一次。
    @MainActor @nonobjc
    func rotate(_ scene: UIWindowScene, to orientation: UIInterfaceOrientation, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<20 where scene.effectiveGeometry.interfaceOrientation != orientation {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: UIInterfaceOrientationMask(rawValue: 1 << UInt(orientation.rawValue))))
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertEqual(scene.effectiveGeometry.interfaceOrientation, orientation, "没转过去", file: file, line: line)
    }

    /// 这条用例自己的临时目录（还没建）和偏好，跑完删掉。不碰模拟器里用户的文稿和设置。
    /// 偏好里「打开文稿和设置时」选的是替换当前标签页，一条用例里先后打开几篇，都在一个标签页里；要新开的用例自己改。
    /// `asShipped`：什么都不预先选，和刚装好的一样。核对往云端写了什么的用例要给，不然这一项也算改过，会被推上去。
    @MainActor @nonobjc
    func makeIsolatedStorage(asShipped: Bool = false) -> (root: URL, defaults: MemoryDefaults) {
        let name = "mdmde.\(type(of: self)).\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = MemoryDefaults()
        if !asShipped { defaults.set(OpenPlacement.replaceCurrent.rawValue, forKey: "mdmde_fileTreeOpenBehavior_v1") }
        return (root, defaults)
    }

    /// 像别的程序正在写（或者正在读）那样占住一个文件，占上了才返回，`signal` 以后放开。
    @MainActor @nonobjc
    func occupy(_ url: URL, reading: Bool = false) async -> DispatchSemaphore {
        let release = DispatchSemaphore(value: 0)
        await withCheckedContinuation { continuation in
            let occupy: @Sendable (URL) -> Void = { _ in
                continuation.resume()
                _ = release.wait(timeout: .now() + holdLimit)
            }
            Thread.detachNewThread {
                if reading {
                    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: nil, byAccessor: occupy)
                } else {
                    NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil, byAccessor: occupy)
                }
            }
        }
        return release
    }

    /// 窗口里这一篇的会话，等它读完。
    @MainActor @nonobjc
    func loadedSession(_ path: WorkspacePath, in win: WindowModel) async throws -> DocumentSession {
        let session = try XCTUnwrap(win.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        return session
    }

    /// 直接改编辑器的文字，不弹键盘。
    @MainActor @nonobjc
    func appendTextWithoutKeyboard(_ text: String, to session: DocumentSession, in win: WindowModel) {
        let editor = session.editorController(for: win.windowID, preferences: EditorPreferences())
        let storage = editor.textView.textStorage
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: text)
    }
}

extension XCTestCase {
    /// 占满一个手机竖屏窗口的编辑器。用完调一次返回的 `close`。
    /// `fitsWindow`：正好和真的窗口一样高。要看键盘的用例都要给：高出去的那一截也算在键盘盖住的里面，光标滚不到键盘上面（横着的 iPad）；
    /// 矮了够不着屏幕底下的格式条（竖着的 iPad、大屏手机）。
    @MainActor @nonobjc
    func showEditor(
        _ preferences: EditorPreferences = EditorPreferences(), fitsWindow: Bool = false
    ) throws -> (editor: EditorViewController, close: () -> Void) {
        let host = try FixedSizeHost(), container = EditorContainerController(), editor = EditorViewController(preferences: preferences)
        host.place(container, width: 390, height: fitsWindow ? host.window.bounds.height : 844)
        container.claim(editor)
        editor.updateChromeInsets(top: 118, bottom: 114)
        container.view.layoutIfNeeded()
        return (editor, {
            container.releaseClaim()
            editor.teardown()
            host.window.isHidden = true
        })
    }
}

/// 大小由测试说了算的容器区域，模拟转屏、开关边栏时的布局尺寸。
/// 不改窗口的 `frame`：iPhone 上尺寸恰好等于屏幕转 90 度的窗口会被系统改回场景大小（docs/pitfalls/layout-and-sizing.md），
/// 写死的横屏尺寸碰上同尺寸的机器，要么断言失败，要么一直在竖屏宽度下空过。
@MainActor
final class FixedSizeHost {
    let window: UIWindow
    private let root = UIViewController()

    init() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.rootViewController = root
        window.makeKeyAndVisible()
    }

    /// 放上容器，或者给已经放上的容器改大小。
    func place(_ container: EditorContainerController, width: CGFloat, height: CGFloat) {
        if container.parent !== root {
            root.addChild(container)
            container.view.autoresizingMask = []
            root.view.addSubview(container.view)
            container.didMove(toParent: root)
        }
        container.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
    }

    /// 拆掉容器并放弃认领，同 SwiftUI 拆旧视图树（`EditorHostView.dismantleUIViewController`）。
    func dismantle(_ container: EditorContainerController) {
        container.willMove(toParent: nil)
        container.view.removeFromSuperview()
        container.removeFromParent()
        container.releaseClaim()
    }
}

/// 一份全新的磁盘和偏好，上面开两个窗口。
struct TwoWindowApp {
    /// 这份环境的临时目录，「斟酌」的文稿目录是它下面的 `Documents`。
    let root: URL
    let store: WorkspaceStore
    let shared: SharedAppStore
    let first: WindowModel
    let second: WindowModel
}

extension XCTestCase {
    @MainActor @nonobjc
    func makeTwoWindowApp(
        trashItem: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> TwoWindowApp {
        let (root, defaults) = makeIsolatedStorage()
        let store = WorkspaceStore(
            defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory),
            trashItem: trashItem
        )
        let shared = SharedAppStore(store: store, defaults: defaults)
        return TwoWindowApp(
            root: root, store: store, shared: shared, first: WindowModel(shared: shared, isPrimaryWindow: false),
            second: WindowModel(shared: shared, isPrimaryWindow: false)
        )
    }
}

/// 在后台协调着移动，和「文件」App 里改名、移动一样：开着它的文稿收得到通知。
func coordinatedMove(_ source: URL, to destination: URL, isCaseOnly: Bool = false) async throws {
    try await Task.detached {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var moveError: Error?
        coordinator.coordinate(
            writingItemAt: source, options: .forMoving,
            writingItemAt: destination, options: isCaseOnly ? .forMoving : .forReplacing,
            error: &coordError
        ) { from, to in
            do {
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch {
                moveError = error
            }
        }
        if let error = coordError ?? moveError { throw error }
    }.value
}

/// 在后台线程上不停往主线程投，记下主线程最长多久没有理会。
nonisolated final class MainWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ContinuousClock.now
    private var longest = Duration.zero
    private var isStopped = false

    init() {
        Thread.detachNewThread { [self] in
            while !lock.withLock({ isStopped }) {
                DispatchQueue.main.async { [self] in
                    lock.withLock {
                        longest = max(longest, last.duration(to: .now))
                        last = .now
                    }
                }
                usleep(5_000)
            }
        }
    }

    func reset() { lock.withLock { longest = .zero; last = .now } }

    func finish() -> Double {
        lock.withLock {
            isStopped = true
            return Double(longest.components.seconds) + Double(longest.components.attoseconds) / 1e18
        }
    }
}
