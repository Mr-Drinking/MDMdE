// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 不是合法 UTF-8 的字节怎么读（ADR-007「编码」）：是坏了几个字节的 UTF-8，还是 GB 18030、Big5、UTF-16 写的旧稿。
// 认错的代价不一样：旧稿少给一次转换只是不方便，坏稿给了转换，原来的字节就没了。所以分不清的一律不给。
// 先数合法和坏掉的多字节序列，做法参考妙言的 NoteText，没有搬代码。

import Foundation

enum LegacyTextReading {
    /// 至少要读出这么多个常用汉字才认旧编码。再少，坏掉的 UTF-8 也能碰巧凑成两三个常用字。
    private static let minimumCommonHan = 4

    /// 前提：`data` 不是合法的 UTF-8。
    static func read(_ data: Data) -> (text: String, encoding: DocumentEncoding) {
        let bytes = [UInt8](data)
        if let marked = readMarkedUTF16(bytes) { return marked }

        let tolerant = String(decoding: bytes, as: UTF8.self)
        let utf8 = utf8Share(of: bytes)
        if utf8 == .most { return (tolerant, .damaged) }

        // UTF-16 的换行、空格、西文字母都带一个 0x00，另外两种编码的文字里没有 0x00
        let isUTF16 = bytes.contains(0)
        let candidates: [Candidate] = isUTF16 ? [.utf16LittleEndian, .utf16BigEndian] : [.gb18030, .big5]
        let readings = candidates.compactMap { reading(of: data, as: $0) }
        var convincing = readings.filter { $0.isPlausible && $0.commonHan >= minimumCommonHan }
        // 两种都像，留常用汉字多的，一样多就都不认
        if let most = convincing.map(\.commonHan).max() { convincing.removeAll { $0.commonHan < most } }
        if convincing.count > 1 { convincing = [] }
        // GB 18030、Big5 都读得通的短稿，系统也得猜同一种：丢了一两个字节的 GBK，按 Big5 读会碰巧像样。
        // 长稿不会，系统猜一次又要几百毫秒
        if let one = convincing.first, readings.count > 1, !isUTF16, bytes.count <= 1024,
           systemGuess(data, readings.map(\.candidate)) != one.candidate {
            convincing = []
        }
        if utf8 == .none, let reading = convincing.first { return (reading.text, .legacy(reading.candidate.name)) }
        // 只管显示：有像样的照它显示
        let shown = readings.filter(\.isPlausible).max { $0.commonHan < $1.commonHan }
        return (shown?.text ?? tolerant, .undetermined)
    }

    // MARK: - 带 BOM 的 UTF-16

    private static func readMarkedUTF16(_ bytes: [UInt8]) -> (text: String, encoding: DocumentEncoding)? {
        let isLittleEndian: Bool
        switch bytes.prefix(2) {
        case [0xFF, 0xFE]: isLittleEndian = true
        case [0xFE, 0xFF]: isLittleEndian = false
        default: return nil
        }
        let units = stride(from: 2, to: bytes.count - 1, by: 2).map { i in
            isLittleEndian ? UInt16(bytes[i + 1]) << 8 | UInt16(bytes[i]) : UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1])
        }
        let text = String(decoding: units, as: UTF16.self)
        // 少一个字节，后面就全错位了，显示的字大半不对。字节数要自己数：系统的解码遇到奇数个字节，悄悄丢掉最后一个
        let isIntact = bytes.count.isMultiple(of: 2) && text.utf16.elementsEqual(units) && text.unicodeScalars.allSatisfy(isOrdinary)
        return (text, isIntact ? .legacy("UTF-16") : .undetermined)
    }

    // MARK: - 坏了几个字节的 UTF-8

    private enum UTF8Share {
        /// 大半读得通：是坏了几个字节的 UTF-8。
        case most
        /// 有一段读得通：混进了 UTF-8 的旧稿，照哪种读都有一段是乱码。
        case some
        case none
    }

    /// 按 UTF-8 逐个读，看读得通的占多少。旧编码的字节碰巧也能凑出合法的序列，但凑不到下面这么多。
    private static func utf8Share(of bytes: [UInt8]) -> UTF8Share {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return .most }
        var multibyte = 0, threeBytesOrMore = 0, invalid = 0, run = 0, longestRun = 0
        var iterator = bytes.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let scalar):
                if scalar.value >= 0x80 { multibyte += 1 }
                if scalar.value >= 0x800 { threeBytesOrMore += 1 }
                run = CommonHan.contains(scalar) ? run + 1 : 0
                longestRun = max(longestRun, run)
            case .error:
                invalid += 1
                run = 0
            case .emptyInput:
                // 一个汉字少一个字节，最多报两处错：读通的不比坏掉的少就算。
                // 两字节的（俄文、带重音的西文）旧编码容易碰巧凑出来，要多得多才算
                if threeBytesOrMore * 2 >= invalid || multibyte >= 4 * invalid { return .most }
                return longestRun >= 3 ? .some : .none
            }
        }
    }

    // MARK: - 旧编码

    private enum Candidate {
        case gb18030, big5, utf16LittleEndian, utf16BigEndian

        var name: String {
            switch self {
            case .gb18030: "GB18030"
            case .big5: "Big5"
            case .utf16LittleEndian: "UTF-16 LE"
            case .utf16BigEndian: "UTF-16 BE"
            }
        }

        var encoding: String.Encoding {
            switch self {
            case .gb18030: .gb18030
            case .big5: .big5
            case .utf16LittleEndian: .utf16LittleEndian
            case .utf16BigEndian: .utf16BigEndian
            }
        }
    }

    private struct Reading {
        let candidate: Candidate
        let text: String
        let commonHan: Int
        /// 像中文：没有控制字符、私用区和未分配的码点，ASCII 以外的文字里常用汉字占四分之三以上。
        let isPlausible: Bool
    }

    /// 有一个字节读不出就是空。
    private static func reading(of data: Data, as candidate: Candidate) -> Reading? {
        if candidate == .utf16LittleEndian || candidate == .utf16BigEndian, !data.count.isMultiple(of: 2) { return nil }
        guard let text = String(data: data, encoding: candidate.encoding) else { return nil }
        var letters = 0, commonHan = 0
        for scalar in text.unicodeScalars where scalar.value >= 0x80 || scalar.value < 0x20 || scalar.value == 0x7F {
            guard isOrdinary(scalar) else {
                // 代码页 950 没有定义的字节，macOS 读不出，iOS 读成私用区或控制字符，统一算读不出
                return candidate == .big5 ? nil : Reading(candidate: candidate, text: text, commonHan: commonHan, isPlausible: false)
            }
            if CommonHan.contains(scalar) {
                letters += 1
                commonHan += 1
            } else if scalar.value >= 0x80, scalar.properties.isAlphabetic {
                letters += 1
            }
        }
        return Reading(candidate: candidate, text: text, commonHan: commonHan, isPlausible: commonHan > 0 && commonHan * 4 >= letters * 3)
    }

    /// 系统在给定的几种里猜一种。它的答案跟着候选的先后变，两种先后答得一样才算。
    private static func systemGuess(_ data: Data, _ candidates: [Candidate]) -> Candidate? {
        #if canImport(Darwin)
        func ask(_ order: [Candidate]) -> Candidate? {
            let answer = NSString.stringEncoding(
                for: data,
                encodingOptions: [
                    .suggestedEncodingsKey: order.map(\.encoding.rawValue),
                    .useOnlySuggestedEncodingsKey: true,
                    .allowLossyKey: false,
                ],
                convertedString: nil, usedLossyConversion: nil
            )
            return order.first { $0.encoding.rawValue == answer }
        }
        let first = ask(candidates)
        return first == ask(candidates.reversed()) ? first : nil
        #else
        return nil
        #endif
    }

    private static func isOrdinary(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x0C, 0x0D, 0x20...0x7E, 0x4E00...0x9FA5: return true
        default: break
        }
        switch scalar.properties.generalCategory {
        case .control, .privateUse, .surrogate, .unassigned: return false
        default: return true
        }
    }

    // MARK: - 常用汉字

    /// GB2312 的一级字（简体 3755 个）加 Big5 的常用字（繁体 5401 个）。这两份标准本来就把常用字排在连着的一片码位上，
    /// 让系统把那一片解出来就是字表，不用另带数据。
    private enum CommonHan {
        private static let first: UInt32 = 0x4E00
        private static let table: [Bool] = {
            var table = [Bool](repeating: false, count: 0x9FFF - Int(first) + 1)
            func add(_ leads: ClosedRange<UInt8>, _ trails: [UInt8], endingBefore end: [UInt8], _ encoding: String.Encoding) {
                var bytes: [UInt8] = []
                for lead in leads {
                    for trail in trails where (lead, trail) < (end[0], end[1]) { bytes += [lead, trail] }
                }
                guard let text = String(data: Data(bytes), encoding: encoding) else { return assertionFailure("常用字表没解出来") }
                for scalar in text.unicodeScalars where (first...0x9FFF).contains(scalar.value) { table[Int(scalar.value - first)] = true }
            }
            add(0xB0...0xD7, Array(0xA1...0xFE), endingBefore: [0xD7, 0xFA], .gb18030)
            add(0xA4...0xC6, Array(0x40...0x7E) + Array(0xA1...0xFE), endingBefore: [0xC6, 0x7F], .big5)
            return table
        }()

        static func contains(_ scalar: Unicode.Scalar) -> Bool {
            (first...0x9FFF).contains(scalar.value) && table[Int(scalar.value - first)]
        }
    }
}

/// Foundation 没给名字的编码，值是 `CFStringEncodings` 的编号加上 0x80000000。
extension String.Encoding {
    static let gb18030 = Self(rawValue: 0x8000_0632)
    /// 用 Windows 繁体的代码页 950（`dosChineseTrad`）。`CFStringEncodings.big5` 少了「裏」「恒」「碁」等字，遇到一个就整篇读不出。
    static let big5 = Self(rawValue: 0x8000_0423)
}
