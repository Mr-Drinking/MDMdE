// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 可以选的旧编码（ADR-007「编码」）：系统支持的都在表里，常见的几种排在菜单外层，其余收进「更多编码」。
// 名字自己列：iOS 上 `String.localizedName(of:)` 只认 Unicode 那几种，别的都返回空字符串（iOS 27.3）。

import Foundation

/// UTF-8 以外的一种编码。
public struct LegacyEncoding: Hashable, Sendable, Identifiable {
    /// 存进备份的名字，定了就不能改。
    public let id: String
    /// 菜单、弹窗里的名字。
    public let name: String
    public let encoding: String.Encoding

    /// `code` 是 `CFStringEncodings` 的编号。
    private init(_ code: UInt32, _ id: String, _ name: String) {
        self.id = id
        self.name = name
        #if canImport(Darwin)
        encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(code))
        #else
        encoding = String.Encoding(rawValue: UInt(code) | 0x8000_0000)
        #endif
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public static func named(_ id: String) -> LegacyEncoding? { byID[id] }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    public static let all = common + more

    // MARK: 常见的

    static let gb18030 = Self(0x0632, "GB18030", "简体中文（GB 18030）")
    /// 用 Windows 繁体的代码页 950。`CFStringEncodings.big5` 少了「裏」「恒」「碁」等字，遇到一个就整篇读不出。
    static let big5 = Self(0x0423, "Big5", "繁体中文（Big5）")
    /// 粤语用字（「嘅」「咗」「喺」）不在代码页 950 里。
    static let big5HKSCS = Self(0x0A06, "Big5-HKSCS", "繁体中文（Big5-HKSCS）")
    static let utf16 = Self(0x0100, "UTF-16", "Unicode（UTF-16）")
    static let utf16LittleEndian = Self(0x1400_0100, "UTF-16 LE", "Unicode（UTF-16 LE）")
    static let utf16BigEndian = Self(0x1000_0100, "UTF-16 BE", "Unicode（UTF-16 BE）")
    private static let utf32 = Self(0x0C00_0100, "UTF-32", "Unicode（UTF-32）")
    private static let utf32LittleEndian = Self(0x1C00_0100, "UTF-32 LE", "Unicode（UTF-32 LE）")
    private static let utf32BigEndian = Self(0x1800_0100, "UTF-32 BE", "Unicode（UTF-32 BE）")

    /// 猜编码时在这几种里猜。先后就是菜单里的先后，也是猜不准时的先后。
    static let guessable: [LegacyEncoding] = [
        gb18030, big5, big5HKSCS,
        Self(0x0420, "Shift_JIS", "日文（Shift JIS）"),
        Self(0x0920, "EUC-JP", "日文（EUC-JP）"),
        Self(0x0422, "EUC-KR", "韩文（EUC-KR）"),
        Self(0x0502, "Windows-1251", "俄文（Windows-1251）"),
        Self(0x0500, "Windows-1252", "西欧文字（Windows-1252）"),
    ]

    static let common = guessable + [utf16, utf16LittleEndian, utf16BigEndian]

    // MARK: 更多编码

    /// 系统支持的其余编码。UTF-8、ASCII 不在里面：要选编码的文稿都不是这两种。
    /// 也没有冰岛文的 DOS 861（0x0416）：系统拿波罗的海的 DOS 775 那张表读它，字母是错的，还不报错（iOS 27.3）。
    static let more: [LegacyEncoding] = [
        Self(0x0421, "CP936", "简体中文（GBK）"),
        Self(0x0930, "GB2312", "简体中文（GB 2312）"),
        Self(0x0A05, "HZ-GB-2312", "简体中文（HZ）"),
        Self(0x0830, "ISO-2022-CN", "简体中文（ISO 2022-CN）"),
        Self(0x0019, "x-mac-simp-chinese", "简体中文（Mac OS）"),
        Self(0x0A03, "Big5-ETEN", "繁体中文（标准Big5）"),
        Self(0x0002, "x-mac-trad-chinese", "繁体中文（Mac OS）"),
        Self(0x0A01, "Shift_JIS-standard", "日文（标准Shift JIS）"),
        Self(0x0820, "ISO-2022-JP", "日文（ISO 2022-JP）"),
        Self(0x0822, "ISO-2022-JP-1", "日文（ISO 2022-JP-1）"),
        Self(0x0821, "ISO-2022-JP-2", "日文（ISO 2022-JP-2）"),
        Self(0x0001, "x-mac-japanese", "日文（Mac OS）"),
        Self(0x0940, "EUC-KR-standard", "韩文（标准EUC-KR）"),
        Self(0x0840, "ISO-2022-KR", "韩文（ISO 2022-KR）"),
        Self(0x0003, "x-mac-korean", "韩文（Mac OS）"),
        Self(0x0A02, "KOI8-R", "俄文（KOI8-R）"),
        Self(0x041B, "CP866", "俄文（DOS 866）"),
        Self(0x0A08, "KOI8-U", "乌克兰文（KOI8-U）"),
        Self(0x0098, "x-mac-ukrainian", "乌克兰文（Mac OS）"),
        Self(0x0205, "ISO-8859-5", "西里尔文（ISO 8859-5）"),
        Self(0x0413, "CP855", "西里尔文（DOS 855）"),
        Self(0x0007, "x-mac-cyrillic", "西里尔文（Mac OS）"),
        Self(0x0201, "ISO-8859-1", "西欧文字（ISO 8859-1）"),
        Self(0x020F, "ISO-8859-15", "西欧文字（ISO 8859-15）"),
        Self(0x0410, "CP850", "西欧文字（DOS 850）"),
        Self(0x0400, "CP437", "西欧文字（DOS 437）"),
        Self(0x0000, "macintosh", "西欧文字（Mac OS）"),
        Self(0x0A04, "x-mac-roman-latin1", "西欧文字（Mac OS邮件）"),
        Self(0x0B01, "x-nextstep", "西欧文字（NextStep）"),
        Self(0x0415, "CP860", "葡萄牙文（DOS 860）"),
        Self(0x0418, "CP863", "加拿大法文（DOS 863）"),
        Self(0x020E, "ISO-8859-14", "凯尔特文（ISO 8859-14）"),
        Self(0x020A, "ISO-8859-10", "北欧文字（ISO 8859-10）"),
        Self(0x041A, "CP865", "北欧文字（DOS 865）"),
        Self(0x0025, "x-mac-icelandic", "冰岛文（Mac OS）"),
        Self(0x0501, "Windows-1250", "中欧文字（Windows-1250）"),
        Self(0x0202, "ISO-8859-2", "中欧文字（ISO 8859-2）"),
        Self(0x0412, "CP852", "中欧文字（DOS 852）"),
        Self(0x001D, "x-mac-centraleurroman", "中欧文字（Mac OS）"),
        Self(0x0024, "x-mac-croatian", "克罗地亚文（Mac OS）"),
        Self(0x0026, "x-mac-romanian", "罗马尼亚文（Mac OS）"),
        Self(0x0203, "ISO-8859-3", "南欧文字（ISO 8859-3）"),
        Self(0x0507, "Windows-1257", "波罗的海文字（Windows-1257）"),
        Self(0x0204, "ISO-8859-4", "波罗的海文字（ISO 8859-4）"),
        Self(0x020D, "ISO-8859-13", "波罗的海文字（ISO 8859-13）"),
        Self(0x0406, "CP775", "波罗的海文字（DOS 775）"),
        Self(0x0503, "Windows-1253", "希腊文（Windows-1253）"),
        Self(0x0207, "ISO-8859-7", "希腊文（ISO 8859-7）"),
        Self(0x0405, "CP737", "希腊文（DOS 737）"),
        Self(0x0411, "CP851", "希腊文（DOS 851）"),
        Self(0x041C, "CP869", "希腊文（DOS 869）"),
        Self(0x0006, "x-mac-greek", "希腊文（Mac OS）"),
        Self(0x0504, "Windows-1254", "土耳其文（Windows-1254）"),
        Self(0x0209, "ISO-8859-9", "土耳其文（ISO 8859-9）"),
        Self(0x0414, "CP857", "土耳其文（DOS 857）"),
        Self(0x0023, "x-mac-turkish", "土耳其文（Mac OS）"),
        Self(0x0505, "Windows-1255", "希伯来文（Windows-1255）"),
        Self(0x0208, "ISO-8859-8", "希伯来文（ISO 8859-8）"),
        Self(0x0417, "CP862", "希伯来文（DOS 862）"),
        Self(0x0506, "Windows-1256", "阿拉伯文（Windows-1256）"),
        Self(0x0206, "ISO-8859-6", "阿拉伯文（ISO 8859-6）"),
        Self(0x0419, "CP864", "阿拉伯文（DOS 864）"),
        Self(0x041D, "CP874", "泰文（Windows-874）"),
        Self(0x020B, "ISO-8859-11", "泰文（ISO 8859-11）"),
        Self(0x0015, "x-mac-thai", "泰文（Mac OS）"),
        Self(0x0508, "Windows-1258", "越南文（Windows-1258）"),
        utf32, utf32LittleEndian, utf32BigEndian,
        Self(0x0400_0100, "UTF-7", "Unicode（UTF-7）"),
        Self(0x0C02, "CP037", "EBCDIC（IBM 037）"),
        Self(0x0021, "x-mac-symbol", "符号（Mac OS）"),
        Self(0x0022, "x-mac-dingbats", "装饰符号（Mac OS）"),
    ]

    /// 只用 0x80 以下字节的编码。混进 0x80 以上的字节，系统照样往下读，不报错，其实读不了。
    private static let sevenBit: Set<String> = [
        "HZ-GB-2312", "ISO-2022-CN", "ISO-2022-JP", "ISO-2022-JP-1", "ISO-2022-JP-2", "ISO-2022-KR", "UTF-7",
    ]

    /// 一个字可能占好几个字节的。其余的一个字节就是一个字，读不读得通只看出现过哪些字节。
    private static let multiByte = sevenBit.union([
        "GB18030", "CP936", "GB2312", "x-mac-simp-chinese", "Big5", "Big5-HKSCS", "Big5-ETEN", "x-mac-trad-chinese",
        "Shift_JIS", "Shift_JIS-standard", "EUC-JP", "x-mac-japanese", "EUC-KR", "EUC-KR-standard", "x-mac-korean",
        "UTF-16", "UTF-16 LE", "UTF-16 BE", "UTF-32", "UTF-32 LE", "UTF-32 BE",
    ])

    // MARK: 读

    /// 整篇读不读得通。`distinct`：`data` 里出现过的字节，各一个。
    func canRead(_ data: Data, distinct: Data) -> Bool {
        read(Self.multiByte.contains(id) ? data : distinct) != nil
    }

    /// 整篇读得通才有结果：每个字节都有着落，没有这种编码没定义的字。
    func read(_ data: Data) -> String? {
        let text: String?
        var isUnicode = true
        switch self {
        case .utf16LittleEndian: text = Self.utf16Text(data, littleEndian: true)
        case .utf16BigEndian: text = Self.utf16Text(data, littleEndian: false)
        // 不写大小端的要有标记，系统在没有标记时自己挑一种
        case .utf16: text = Self.utf16Mark(data).flatMap { Self.utf16Text(data.dropFirst(2), littleEndian: $0) }
        case Self.utf32LittleEndian: text = Self.utf32Text(data, littleEndian: true)
        case Self.utf32BigEndian: text = Self.utf32Text(data, littleEndian: false)
        case Self.utf32:
            text = switch Array(data.prefix(4)) {
            case [0xFF, 0xFE, 0, 0]: Self.utf32Text(data.dropFirst(4), littleEndian: true)
            case [0, 0, 0xFE, 0xFF]: Self.utf32Text(data.dropFirst(4), littleEndian: false)
            default: nil
            }
        default:
            text = Self.sevenBit.contains(id) && data.contains { $0 >= 0x80 } ? nil : String(data: data, encoding: encoding)
            isUnicode = false
        }
        guard let text, text.unicodeScalars.allSatisfy({ Self.isDefined($0, isUnicode: isUnicode) }) else { return nil }
        return text
    }

    /// 有 UTF-16 的标记就是小端还是大端。
    static func utf16Mark(_ data: Data) -> Bool? {
        switch Array(data.prefix(2)) {
        case [0xFF, 0xFE]: true
        case [0xFE, 0xFF]: false
        default: nil
        }
    }

    /// 字节数自己数，落单的代理项自己查：系统的解码遇到奇数个字节，悄悄丢掉最后一个，后面全错位也读得「通」。
    private static func utf16Text(_ data: Data, littleEndian: Bool) -> String? {
        guard data.count.isMultiple(of: 2) else { return nil }
        let units = Self.units(of: data, littleEndian: littleEndian) as [UInt16]
        let text = String(decoding: units, as: UTF16.self)
        return text.utf16.elementsEqual(units) ? text : nil
    }

    private static func utf32Text(_ data: Data, littleEndian: Bool) -> String? {
        guard data.count.isMultiple(of: 4) else { return nil }
        var text = String.UnicodeScalarView()
        for unit in Self.units(of: data, littleEndian: littleEndian) as [UInt32] {
            guard let scalar = Unicode.Scalar(unit) else { return nil }
            text.append(scalar)
        }
        return String(text)
    }

    static func units<Unit: FixedWidthInteger>(of data: Data, littleEndian: Bool) -> [Unit] {
        let size = Unit.bitWidth / 8, bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count - size + 1, by: size).map { start in
            (0..<size).reduce(0) { $0 << 8 | Unit(bytes[start + (littleEndian ? size - 1 - $1 : $1)]) }
        }
    }

    /// 控制字符里 0x20 以下的放行（旧 DOS 文件末尾常有 0x1A），哪种编码读都一样，说明不了什么。
    /// 0x00 只在 UTF-16、UTF-32 里才有。0x80 以上的控制字符和旧编码读出来的私用区，是没定义的字节：iOS 按代码页 950 读粤语用字
    /// 就是这样，不报错。UTF-16、UTF-32 里的私用区是真写在文件里的，Word 的项目符号就是。
    private static func isDefined(_ scalar: Unicode.Scalar, isUnicode: Bool) -> Bool {
        switch scalar.value {
        case 0: return false
        case 0x01...0x7F, 0x4E00...0x9FA5, 0x3041...0x3096, 0x30A1...0x30FF, 0xAC00...0xD7A3: return true
        case 0xFFFD: return isUnicode
        default: break
        }
        switch scalar.properties.generalCategory {
        case .privateUse: return isUnicode
        case .control, .surrogate, .unassigned: return false
        default: return true
        }
    }
}

/// 一篇文稿的编码菜单里列什么。
public struct EncodingChoices: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Identifiable {
        public let encoding: LegacyEncoding
        public let isGuess: Bool
        public var id: String { encoding.id }
    }

    /// 常见的里整篇读得通的，排在外层。
    public let common: [Item]
    /// 收进「更多编码」：其余读得通的。
    public let more: [Item]
    /// 也在「更多编码」里，排在后面，不能选。
    public let unreadable: [LegacyEncoding]

    /// 要把整篇按几十种编码各读一遍，长稿在后台做。
    public init(for data: Data) {
        let guess = DecodedDocumentText(decoding: data).encoding.shownAs
        let hasMark = LegacyEncoding.utf16Mark(data) != nil
        var seen = [Bool](repeating: false, count: 256)
        for byte in data { seen[Int(byte)] = true }
        let distinct = Data((UInt8.min...UInt8.max).filter { seen[Int($0)] })
        var common: [Item] = [], more: [Item] = [], unreadable: [LegacyEncoding] = []
        for encoding in LegacyEncoding.all {
            guard encoding.canRead(data, distinct: distinct) else {
                unreadable.append(encoding)
                continue
            }
            let isOutside = switch encoding {
            // 按 Big5 读得通的，按它读是一样的字
            case .big5HKSCS: !common.contains { $0.encoding == .big5 }
            // 有标记就只剩一种；没有标记时，带 0x00 的才像 UTF-16
            case .utf16LittleEndian, .utf16BigEndian: !hasMark && seen[0]
            default: LegacyEncoding.common.contains(encoding)
            }
            let item = Item(encoding: encoding, isGuess: encoding.id == guess)
            if isOutside || item.isGuess { common.append(item) } else { more.append(item) }
        }
        (self.common, self.more, self.unreadable) = (common, more, unreadable)
    }
}
