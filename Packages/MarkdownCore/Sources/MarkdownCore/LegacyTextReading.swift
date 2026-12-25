// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 不是合法 UTF-8 的字节怎么读（ADR-007「编码」）：是坏了几个字节的 UTF-8，还是 GB 18030、Big5、UTF-16 写的旧稿。
// 认错的代价不一样：旧稿说成分不清，用户多看一眼就能转换；坏稿当成完好的，原来的字节就没了。所以拿不准的一律算分不清，
// 猜一种显示出来给用户核对。
// 先数合法和坏掉的多字节序列，做法参考妙言的 NoteText，没有搬代码。

import Foundation

enum LegacyTextReading {
    /// 至少要读出这么多个常用汉字才认旧编码。再少，坏掉的 UTF-8 也能碰巧凑成两三个常用字。
    private static let minimumCommonHan = 4

    /// 前提：`data` 不是合法的 UTF-8。
    static func read(_ data: Data) -> (text: String, encoding: DocumentEncoding) {
        if LegacyEncoding.utf16Mark(data) != nil {
            let text = LegacyEncoding.utf16.read(data)
            // 少一个字节，后面就全错位了，显示的字大半不对
            return (text ?? markedUTF16Text(data), text == nil ? .undetermined(guess: nil) : .legacy(LegacyEncoding.utf16.id))
        }
        let bytes = [UInt8](data)
        let tolerant = String(decoding: bytes, as: UTF8.self)
        let utf8 = utf8Share(of: bytes)
        if utf8 == .most { return (tolerant, .damaged) }

        // UTF-16 的换行、空格、西文字母都带一个 0x00，别的编码的文字里没有 0x00
        guard let guess = bytes.contains(0) ? guessUTF16(data) : guessByteEncoding(data, bytes) else {
            return (tolerant, .undetermined(guess: nil))
        }
        let isSure = utf8 == .none && guess.isStable && guess.reading.isPlausible && guess.reading.commonHan >= minimumCommonHan
            // 另一种中文编码也读得像，就要比它多
            && guess.rivals.allSatisfy { rival in
                guard let text = rival.read(data) else { return true }
                let other = Reading(rival, text)
                return !other.isPlausible || other.commonHan < guess.reading.commonHan
            }
        let id = guess.reading.encoding.id
        return (guess.reading.text, isSure ? .legacy(id) : .undetermined(guess: id))
    }

    private struct Guess {
        let reading: Reading
        /// 中文的才有对手，别的不算认得准。
        let rivals: [LegacyEncoding]
        /// 系统的答案跟着候选的先后变，倒过来问还是它才算准。
        let isStable: Bool
    }

    /// 没有标记的 UTF-16，看哪种字节序读出来 ASCII 多。
    private static func guessUTF16(_ data: Data) -> Guess? {
        let readings = [LegacyEncoding.utf16LittleEndian, .utf16BigEndian].compactMap { order in order.read(data).map { Reading(order, $0) } }
        return readings.max { $0.ascii < $1.ascii }.map { best in
            Guess(reading: best, rivals: readings.map(\.encoding).filter { $0 != best.encoding }, isStable: true)
        }
    }

    /// 先拿一段问系统，猜中的那种再读整篇，读不通就从候选里去掉再问。整篇只读一两遍：打开、重读都在主线程上，八种全读一遍长稿要停住。
    private static func guessByteEncoding(_ data: Data, _ bytes: [UInt8]) -> Guess? {
        let sample = sample(of: bytes)
        var candidates = LegacyEncoding.guessable.filter { $0 != .big5HKSCS && $0.read(sample) != nil }
        // 两种 Big5 都读得通时读出来一样，只留一种。先后照菜单：GB 18030、Big5、别的
        func addHKSCS() {
            if LegacyEncoding.big5HKSCS.read(sample) != nil { candidates.insert(.big5HKSCS, at: candidates.first == .gb18030 ? 1 : 0) }
        }
        if !candidates.contains(.big5) { addHKSCS() }
        while let guess = systemGuess(sample, candidates) {
            guard let text = guess.read(data) else {
                candidates.removeAll { $0 == guess }
                if guess == .big5 { addHKSCS() }
                continue
            }
            let rivals: [LegacyEncoding]? = switch guess {
            case .gb18030: [.big5]
            case .big5, .big5HKSCS: [.gb18030]
            default: nil
            }
            return Guess(
                reading: Reading(guess, text), rivals: rivals ?? [],
                isStable: rivals != nil && systemGuess(sample, candidates.reversed()) == guess
            )
        }
        return nil
    }

    static func isDamagedUTF8(_ data: Data) -> Bool {
        LegacyEncoding.utf16Mark(data) == nil && utf8Share(of: [UInt8](data)) == .most
    }

    /// 有标记、但读不通的 UTF-16，只用来显示。
    private static func markedUTF16Text(_ data: Data) -> String {
        String(decoding: LegacyEncoding.units(of: data.dropFirst(2), littleEndian: LegacyEncoding.utf16Mark(data) == true) as [UInt16], as: UTF16.self)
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

    private struct Reading {
        let encoding: LegacyEncoding
        let text: String
        private(set) var commonHan = 0
        private(set) var ascii = 0
        /// 像中文：除了换行、制表这几个没有控制字符，没有私用区的字，ASCII 以外的文字里常用汉字占四分之三以上。
        let isPlausible: Bool

        init(_ encoding: LegacyEncoding, _ text: String) {
            self.encoding = encoding
            self.text = text
            var letters = 0, hasOddity = false
            for scalar in text.unicodeScalars {
                if scalar.value < 0x80 {
                    ascii += 1
                    if scalar.value == 0x7F || scalar.value < 0x20 && ![0x09, 0x0A, 0x0C, 0x0D].contains(scalar.value) { hasOddity = true }
                } else if CommonHan.contains(scalar) {
                    letters += 1
                    commonHan += 1
                } else if scalar.properties.generalCategory == .privateUse {
                    hasOddity = true
                } else if scalar.properties.isAlphabetic {
                    letters += 1
                }
            }
            isPlausible = !hasOddity && commonHan > 0 && commonHan * 4 >= letters * 3
        }
    }

    /// 系统在给定的几种里猜一种。
    private static func systemGuess(_ sample: Data, _ candidates: [LegacyEncoding]) -> LegacyEncoding? {
        #if canImport(Darwin)
        guard candidates.count > 1 else { return candidates.first }
        let answer = NSString.stringEncoding(
            for: sample,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map(\.encoding.rawValue),
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false,
            ],
            convertedString: nil, usedLossyConversion: nil
        )
        return candidates.first { $0.encoding.rawValue == answer }
        #else
        return candidates.first
        #endif
    }

    /// 长稿只拿约 4KB 去问：准不准看几百个字节就够，整篇问一次要几百毫秒。只取带 0x80 以上字节的那几截，
    /// 开头常有大段英文、链接、代码，拿那些去问等于瞎猜。
    /// 这几种编码里，小于 0x30 的字节一定是单独的一个字符，在那里切不会切开一个字。
    private static func sample(of bytes: [UInt8]) -> Data {
        guard bytes.count > 4096 else { return Data(bytes) }
        var picked = Data()
        for piece in bytes.split(whereSeparator: { $0 < 0x30 }) where piece.contains(where: { $0 >= 0x80 }) {
            picked += piece
            picked.append(0x0A)
            if picked.count >= 4096 { break }
        }
        return picked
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
            add(0xB0...0xD7, Array(0xA1...0xFE), endingBefore: [0xD7, 0xFA], LegacyEncoding.gb18030.encoding)
            add(0xA4...0xC6, Array(0x40...0x7E) + Array(0xA1...0xFE), endingBefore: [0xC6, 0x7F], LegacyEncoding.big5.encoding)
            return table
        }()

        static func contains(_ scalar: Unicode.Scalar) -> Bool {
            (first...0x9FFF).contains(scalar.value) && table[Int(scalar.value - first)]
        }
    }
}
