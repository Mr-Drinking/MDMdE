// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 磁盘上的版本和打开着的文稿比对后的结论（ADR-007）。
///
/// 只判定，不带副作用：调用方按结论决定载入、报冲突，还是什么都不动。
/// 文件的修改时间变了不等于内容变了（别的设备存了同样的内容、同步服务只改了时间戳），
/// 所以一律拿内容来比；比较按字节，不按字符（`"\r\n"` 是一个 `Character`，规范等价的写法也要分得开）。
public enum DiskReloadResult: Sendable, Equatable {
    /// 磁盘内容和上次读入或保存的一样：编辑器里的文字、没保存的输入、文末留着的空行都不动。
    case unchanged
    /// 磁盘内容变了，本机没有要保住的改动：载入磁盘版本。
    case reloaded
    /// 磁盘内容变了，本机还有没保存的改动：冲突，锁住写盘等用户处理。
    case conflict

    /// - Parameters:
    ///   - diskText: 刚从磁盘读到并解码的文字（已去 BOM、统一成 LF）。
    ///   - diskEncoding: 磁盘版本的编码。
    ///   - saved: 上次读入或保存的版本。
    ///   - savedEncoding: 上次读入或保存时的编码。
    ///   - editorText: 编辑器里现在的文字。
    ///   - documentIsDirty: 文稿是否标着有改动（文字改回原样时这个标记还在）。
    public static func classify(
        diskText: String,
        diskEncoding: DocumentEncoding,
        saved: DocumentSaveSnapshot,
        savedEncoding: DocumentEncoding,
        editorText: String,
        documentIsDirty: Bool
    ) -> DiskReloadResult {
        // 不完好的不按文字比：字节一样的，调用方先按指纹认出来了
        let sameEncoding = diskEncoding.isIntact && diskEncoding == savedEncoding
        if sameEncoding, DocumentSaveSnapshot.sameText(diskText, saved.diskText) {
            return .unchanged
        }
        // 本机改成的正好就是磁盘上这一版时不算冲突，直接认磁盘版本
        let editorMatchesDisk = sameEncoding && DocumentSaveSnapshot.sameText(diskText, editorText)
        if !editorMatchesDisk, saved.hasUnsavedChanges(in: editorText, documentIsDirty: documentIsDirty) {
            return .conflict
        }
        return .reloaded
    }
}
