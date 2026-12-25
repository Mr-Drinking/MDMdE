// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

extension LinkCompletion {
    // MARK: - 筛

    /// 列表里的一行。
    public struct Row: Equatable, Identifiable, Sendable {
        /// 在列出来的那些里是第几个，筛来筛去都不变。
        public let id: Int
        public let item: Item
        /// 名字里对上了哪几个字（UTF-16），从前往后。
        let found: [Range<Int>]

        /// 对上了哪几段，加粗用。总是整个字，挨着的连成一段：打分时按 UTF-16 数，表情、生僻字可能只对上半个。
        public var matched: [Range<Int>] {
            let title = item.title as NSString
            return found.reduce(into: []) { ranges, next in
                let whole = title.rangeOfComposedCharacterSequences(for: NSRange(next)), range = whole.location..<NSMaxRange(whole)
                if let last = ranges.last, last.upperBound >= range.lowerBound {
                    ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else {
                    ranges.append(range)
                }
            }
        }
    }

    /// 列出来的那些。边打边从里面筛。
    ///
    /// 先照名字比（`FuzzyMatch`）。打的字里有字母、数字的，对不上名字时再比拼音，排在后面：打 `dushu`、`ds` 都找得到「读书笔记」，
    /// 打 `2` 找得到「笔记2」。
    public struct List: Sendable {
        public private(set) var items: [Item]
        /// 各个名字按拼音拆开的样子，要比拼音时才算，算过的留着。
        private var words: [Int: [Word]] = [:]
        /// 各个名字、标题在链接里的写法，拆好的样子，同上。
        private var names: [Int: FuzzyMatch.Units] = [:], slugs: [Int: FuzzyMatch.Units] = [:]
        private var readings: [Character: [UInt8]] = [:]
        /// 上一次照着什么筛的、对得上的那些、那时一共有多少条。接着往下打的只在对得上的里面筛，后来才读到的只筛新来的（VS Code 也这样）：
        /// 几千篇文稿的几万个标题，每打一个字都从头筛，主线程要停零点几秒。
        private var last: (query: String, found: [Found], count: Int)?

        /// 对得上的一条。先是照名字对上的，再是照拼音的，最后是标题里从单词中间对起的、照它在链接里的写法对上的；各自分高的在前。
        private struct Found {
            enum Way: Int { case name, spelling, middle }

            let row: Row, way: Way, score: Int

            func isBetter(than other: Found) -> Bool {
                way != other.way ? way.rawValue < other.way.rawValue : score != other.score ? score > other.score : row.id < other.row.id
            }
        }

        public init(_ items: [Item] = []) { self.items = items }

        /// 后来才读到的接在后面，已经列出来的不挪。
        public mutating func append(_ more: [Item]) { items += more }

        /// 对得上的，对得最好的在前，一样好的照原来的先后。什么都没打就全列出来；只打了 `.`、`..` 也一样，那是 `./`、`../` 打到一半，
        /// 拿点去筛的话，列表一下变少、一下没了，打了 `/` 又全回来。
        /// `composing` 是还没上屏的拼音：对不上就先不管它，照已经上屏的筛。五笔、注音打到一半本来就对不上。
        public mutating func rows(matching typed: String, composing: String = "") -> [Row] {
            // 注音、音节之间的细空格不算，ü 照打的写成 v
            let letters = PathIdentity.nfc(composing).replacingOccurrences(of: "ü", with: "v").filter(\.isASCII), query = PathIdentity.nfc(typed + letters)
            guard query.contains(where: { $0 != "." }) else { return items.enumerated().map { Row(id: $0, item: $1, found: []) } }
            var found: [Found] = [], ids = Array(items.indices)
            if let last, query.hasPrefix(last.query) {
                let new = Array(last.count..<items.count)
                (found, ids) = query == last.query ? (last.found, new) : ([], last.found.map(\.row.id) + new)
            }
            // 汉字之间没有空格，从名字中间打起的也要找得到。太多时不试打反了的，同 VS Code
            let wanted = FuzzyMatch.Query(query, startsAnywhere: query.unicodeScalars.first?.isASCII == false, allowsSwaps: ids.count <= 2_000)
            // 标题里从单词中间打起也行：VS Code 是连着前面的 `#` 一起比的，`#` 已经占了开头
            let fromMiddle = items.first?.slug == nil ? nil : FuzzyMatch.Query(query, startsAnywhere: true, allowsSwaps: ids.count <= 2_000)
            // 已经写下的汉字照原字比，只有字母比拼音：「会议ji」不去找「回忆集锦」
            let spelling = query.contains { $0.isASCII && ($0.isLetter || $0.isNumber) } ? query.flatMap { reading(of: $0) ?? [] } : []
            let written = query.filter { !$0.isASCII }, writtenPart = written.isEmpty ? nil : FuzzyMatch.Query(written, startsAnywhere: true)
            for id in ids {
                let item = items[id], name = units(of: item.title, id, in: \.names)
                func add(_ way: Found.Way, _ score: Int, _ positions: [Range<Int>]) {
                    found.append(Found(row: Row(id: id, item: item, found: positions), way: way, score: score))
                }
                if let match = FuzzyMatch(wanted, in: name) {
                    add(.name, match.score, match.positions.map { $0..<($0 + 1) })
                } else if !spelling.isEmpty, writtenPart.map({ FuzzyMatch($0, in: name) != nil }) ?? true, let words = Self.match(spelling, words(of: id)) {
                    // 字挨着的在前，断开几处一样的，从越前面的字对起越好
                    add(.spelling, -(Self.gaps(in: words) * FuzzyMatch.maxLength * 2 + words[0].lowerBound), words)
                } else if let fromMiddle, let match = FuzzyMatch(fromMiddle, in: name) {
                    add(.middle, match.score, match.positions.map { $0..<($0 + 1) })
                } else if let fromMiddle, let slug = item.slug, let match = FuzzyMatch(fromMiddle, in: units(of: slug, id, in: \.slugs)) {
                    add(.middle, match.score, [])
                }
            }
            last = (query, found, items.count)
            guard !found.isEmpty || letters.isEmpty else { return rows(matching: typed) }
            return found.sorted { $0.isBetter(than: $1) }.map(\.row)
        }

        /// 名字拆好的样子，拆过的留着。
        private mutating func units(of text: String, _ id: Int, in cache: WritableKeyPath<Self, [Int: FuzzyMatch.Units]>) -> FuzzyMatch.Units {
            if let known = self[keyPath: cache][id] { return known }
            let units = FuzzyMatch.Units(text)
            self[keyPath: cache][id] = units
            return units
        }

        // MARK: 拼音

        /// 一个汉字，或者连着的一串字母、数字，或者一个点。
        private struct Word { var letters: [UInt8], range: Range<Int>, isIdeograph: Bool }

        private static func gaps(in found: [Range<Int>]) -> Int { zip(found, found.dropFirst()).count { $0.upperBound != $1.lowerBound } }

        private static let dot = UInt8(ascii: ".")

        /// 小写的字母、数字和点原样；汉字是不带声调的拼音，多音字只有系统给的那一个。别的字没有读音。
        private mutating func reading(of character: Character) -> [UInt8]? {
            if character == "." { return [Self.dot] }
            if let ascii = character.asciiValue {
                return character.isLetter || character.isNumber ? [ascii | (character.isLetter ? 0x20 : 0)] : nil
            }
            if let known = readings[character] { return known.isEmpty ? nil : known }
            var letters: [UInt8] = []
            if character.unicodeScalars.allSatisfy(\.properties.isIdeographic) {
                let latin = String(character).applyingTransform(.mandarinToLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)
                letters = Array((latin ?? "").lowercased().utf8)
                if !letters.allSatisfy({ UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 }) { letters = [] }
            }
            readings[character] = letters
            return letters.isEmpty ? nil : letters
        }

        /// 没有汉字的名字为空：照名字比就够了。太长的只看前面一截：没有空行的一整章下面写着 `---`，几千字都是一个标题，
        /// 一个字一层地往下找，栈装不下。
        private mutating func words(of id: Int) -> [Word] {
            if let known = words[id] { return known }
            var found: [Word] = [], offset = 0, hasIdeographs = false, continues = false
            for character in items[id].title.prefix(FuzzyMatch.maxLength) {
                let range = offset..<(offset + character.utf16.count)
                offset = range.upperBound
                guard let letters = reading(of: character) else {
                    continues = false
                    continue
                }
                if !character.isASCII { hasIdeographs = true }
                if character.isASCII, character != ".", continues {
                    found[found.count - 1].letters += letters
                    found[found.count - 1].range = found[found.count - 1].range.lowerBound..<range.upperBound
                } else {
                    found.append(Word(letters: letters, range: range, isIdeograph: !character.isASCII))
                }
                continues = character.isASCII && character != "."
            }
            if !hasIdeographs { found = [] }
            words[id] = found
            return found
        }

        /// 打的字母依次分给几个字，每个字从头对起，中间的字可以跳过，跳到点为止：打还没有的 `b.md`，不能跳过「记」去对上「笔记.md」。
        /// 返回对上了哪几个字，断开得最少的那一种。
        private static func match(_ letters: [UInt8], _ words: [Word]) -> [Range<Int>]? {
            /// 从第几个字母、第几个字起已经知道对不上
            var failed: Set<[Int]> = []
            /// 第 `letter` 个字母落在第 `index` 个字上，后面的也都对上了
            func found(_ letter: Int, at index: Int) -> [Range<Int>]? {
                let word = words[index]
                // ü 打的是 v，系统给的读音里是 u
                var length = zip(letters[letter...], word.letters).prefix {
                    $0 == $1 || word.isIdeograph && $0 == UInt8(ascii: "v") && $1 == UInt8(ascii: "u")
                }.count
                while length > 0 {
                    if let more = rest(letter + length, index + 1) {
                        // 一串字母、数字里只有开头几个对上了
                        return [word.isIdeograph ? word.range : word.range.lowerBound..<(word.range.lowerBound + length)] + more
                    }
                    length -= 1
                }
                return nil
            }
            func rest(_ letter: Int, _ index: Int) -> [Range<Int>]? {
                guard letter < letters.count else { return [] }
                guard index < words.count, !failed.contains([letter, index]) else { return nil }
                if let more = found(letter, at: index) { return more }
                if letters[letter] != dot, let more = rest(letter, index + 1) { return more }
                failed.insert([letter, index])
                return nil
            }
            var best: [Range<Int>]?
            for index in words.indices {
                guard let next = found(0, at: index), best.map({ gaps(in: next) < gaps(in: $0) }) ?? true else { continue }
                best = next
                if gaps(in: next) == 0 { break }
            }
            return best
        }
    }

    // MARK: - 什么时候开、什么时候收

    /// 列表开着没有，手里是哪一份。文字、光标每变一次问一下该怎么办。
    ///
    /// 打 `.`、`/`、`#` 才开，打别的字只在已经列出来的里面筛；没有对得上的就收起，手里那份留着，往回删又有了就再出来。
    public struct Session: Equatable, Sendable {
        public enum Change: Equatable, Sendable {
            /// 打进来的、上屏的，给最后一个字。
            case inserted(Character?)
            case deleted
            /// 文字没变，光标动了。
            case moved
        }

        public enum Step: Equatable, Sendable {
            /// 本来就没开，不用管。
            case ignore
            case close
            /// 换成 `place.request` 要的那一份。
            case load
            /// 还是这一份，照 `place.typed` 再筛一次。
            case filter
        }

        private struct Source: Equatable, Sendable {
            let start: Int, request: Request

            init(_ place: Place) { (start, request) = (place.start, place.request) }
        }

        /// 手里那份列表是给哪儿的。
        private var source: Source?
        /// 列出来过，或者还没打名字、读完就有东西可列。从来没列出来过的，往回删也不冒出来：比如打了 `www.` 又删掉。
        private var wasListed = false
        /// 要这份列表的时候，光标后面到行末还有多长。
        private var after = 0
        public private(set) var isOpen = false

        /// 打这几个字才开（VS Code 的 Markdown 语言服务登记的就是这三个）。
        private static let triggers: Set<Character> = [".", "/", "#"]

        public init() {}

        /// 手里有一份列表：开着，或者没有对得上的先收起了。
        public var hasList: Bool { isOpen || wasListed }

        /// 列着的就是这个位置要的。
        public func isShowing(_ place: Place) -> Bool { isOpen && source == Source(place) }

        /// 这样变了要不要管。不用管的，连光标在不在链接里都不用去认：平常打字每个字都要问一次。
        public func isAffected(by change: Change) -> Bool {
            if case .inserted(let last?) = change, Self.triggers.contains(last) { return true }
            return hasList
        }

        public mutating func step(after change: Change, at place: Place?) -> Step {
            guard let place else {
                defer { close() }
                return isOpen ? .close : .ignore
            }
            if isShowing(place) { return .filter }
            let isSameLink = source?.start == place.start
            let opens = switch change {
            // 开着的时候一下进来一串、换到了别的文件夹，也接着列：拼音键盘上 `docs/ro` 是一起上屏的
            case .inserted(let last): last.map(Self.triggers.contains) == true || isOpen && isSameLink
            // 删掉了 `/`：前面是个名字就接着找它，只剩 `.`、`/` 的不再列
            case .deleted: isSameLink && (!isOpen || place.typed.contains { $0 != "." })
            case .moved: false
            }
            if opens {
                // 往回删，要的还是手里这份，不用再去读
                let hasIt = change == .deleted && source == Source(place)
                (isOpen, source) = (true, Source(place))
                if hasIt { return .filter }
                after = place.after
                wasListed = place.typed.allSatisfy { $0 == "." }
                return .load
            }
            defer { if case .inserted = change, isSameLink { isOpen = false } else { close() } }
            return isOpen ? .close : .ignore
        }

        /// 列出来以后打的字，有几个落在光标后面：打完往回挪了光标。选中时这几个也要换掉，不然留在地址里就断了。
        public func typedAfter(_ place: Place) -> Int { max(0, place.after - after) }

        /// 有对得上的，列出来了。
        public mutating func didShow() { wasListed = true }

        /// 一个都没有，收起。
        public mutating func foundNothing() { isOpen = false }

        /// 选好了、按了 Esc、光标去了别处。
        public mutating func close() { (isOpen, source, wasListed) = (false, nil, false) }
    }
}
