import Foundation

/// JIS かな標準配列で使用する macOS 仮想キーコード定数（`HIToolbox/Events.h` 準拠）。
/// `IMECore` は Carbon / AppKit に依存しない純粋な Swift モジュールとして維持するため `UInt16` 定数で定義する。
public enum JISKanaKeyCode: Sendable {
    // 数字行（13 キー）
    public static let ansi1: UInt16 = 0x12            // 18: ぬ
    public static let ansi2: UInt16 = 0x13            // 19: ふ
    public static let ansi3: UInt16 = 0x14            // 20: あ / ぁ
    public static let ansi4: UInt16 = 0x15            // 21: う / ぅ
    public static let ansi5: UInt16 = 0x17            // 23: え / ぇ
    public static let ansi6: UInt16 = 0x16            // 22: お / ぉ
    public static let ansi7: UInt16 = 0x1A            // 26: や / ゃ
    public static let ansi8: UInt16 = 0x1C            // 28: ゆ / ゅ
    public static let ansi9: UInt16 = 0x19            // 25: よ / ょ
    public static let ansi0: UInt16 = 0x1D            // 29: わ / を
    public static let ansiMinus: UInt16 = 0x1B        // 27: ほ
    public static let ansiEqual: UInt16 = 0x18        // 24: へ（JIS 刻印 ^）
    public static let jisYen: UInt16 = 0x5D           // 93: ー（JIS 固有 ¥）

    // 上段（12 キー）
    public static let ansiQ: UInt16 = 0x0C            // 12: た
    public static let ansiW: UInt16 = 0x0D            // 13: て
    public static let ansiE: UInt16 = 0x0E            // 14: い / ぃ
    public static let ansiR: UInt16 = 0x0F            // 15: す
    public static let ansiT: UInt16 = 0x11            // 17: か
    public static let ansiY: UInt16 = 0x10            // 16: ん
    public static let ansiU: UInt16 = 0x20            // 32: な
    public static let ansiI: UInt16 = 0x22            // 34: に
    public static let ansiO: UInt16 = 0x1F            // 31: ら
    public static let ansiP: UInt16 = 0x23            // 35: せ
    public static let ansiLeftBracket: UInt16 = 0x21  // 33: ゛（JIS 刻印 @）
    public static let ansiRightBracket: UInt16 = 0x1E // 30: ゜ / 「（JIS 刻印 [）

    // 中段（12 キー）
    public static let ansiA: UInt16 = 0x00            // 0: ち
    public static let ansiS: UInt16 = 0x01            // 1: と
    public static let ansiD: UInt16 = 0x02            // 2: し
    public static let ansiF: UInt16 = 0x03            // 3: は
    public static let ansiG: UInt16 = 0x05            // 5: き
    public static let ansiH: UInt16 = 0x04            // 4: く
    public static let ansiJ: UInt16 = 0x26            // 38: ま
    public static let ansiK: UInt16 = 0x28            // 40: の
    public static let ansiL: UInt16 = 0x25            // 37: り
    public static let ansiSemicolon: UInt16 = 0x29    // 41: れ（JIS 刻印 ;）
    public static let ansiQuote: UInt16 = 0x27        // 39: け（JIS 刻印 :）
    public static let ansiBackslash: UInt16 = 0x2A    // 42: む / 」（JIS 刻印 ]）

    // 下段（11 キー）
    public static let ansiZ: UInt16 = 0x06            // 6: つ / っ
    public static let ansiX: UInt16 = 0x07            // 7: さ
    public static let ansiC: UInt16 = 0x08            // 8: そ
    public static let ansiV: UInt16 = 0x09            // 9: ひ
    public static let ansiB: UInt16 = 0x0B            // 11: こ
    public static let ansiN: UInt16 = 0x2D            // 45: み
    public static let ansiM: UInt16 = 0x2E            // 46: も
    public static let ansiComma: UInt16 = 0x2B        // 43: ね / 、
    public static let ansiPeriod: UInt16 = 0x2F       // 47: る / 。
    public static let ansiSlash: UInt16 = 0x2C        // 44: め / ・
    public static let jisUnderscore: UInt16 = 0x5E    // 94: ろ（JIS 固有 _）
}

/// JIS かな配列の 1 物理キーに対する出力定義。
public struct JISKanaKeyMapping: Equatable, Hashable, Sendable {
    public let keyCode: UInt16
    public let normal: String
    public let shifted: String
    public let defaultRawKey: String

    public init(keyCode: UInt16, normal: String, shifted: String, defaultRawKey: String) {
        self.keyCode = keyCode
        self.normal = normal
        self.shifted = shifted
        self.defaultRawKey = defaultRawKey
    }
}

/// JIS かな標準配列（全 48 物理キー）と濁点・半濁点の後置合成を提供する純粋マッパー。
public enum JISKanaMapper: Sendable {
    /// JIS かな標準配列の全 48 物理キー定義。
    public static let mappings: [JISKanaKeyMapping] = [
        // 数字行（13 キー）
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi1, normal: "ぬ", shifted: "ぬ", defaultRawKey: "1"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi2, normal: "ふ", shifted: "ふ", defaultRawKey: "2"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi3, normal: "あ", shifted: "ぁ", defaultRawKey: "3"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi4, normal: "う", shifted: "ぅ", defaultRawKey: "4"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi5, normal: "え", shifted: "ぇ", defaultRawKey: "5"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi6, normal: "お", shifted: "ぉ", defaultRawKey: "6"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi7, normal: "や", shifted: "ゃ", defaultRawKey: "7"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi8, normal: "ゆ", shifted: "ゅ", defaultRawKey: "8"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi9, normal: "よ", shifted: "ょ", defaultRawKey: "9"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansi0, normal: "わ", shifted: "を", defaultRawKey: "0"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiMinus, normal: "ほ", shifted: "ほ", defaultRawKey: "-"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiEqual, normal: "へ", shifted: "へ", defaultRawKey: "^"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.jisYen, normal: "ー", shifted: "ー", defaultRawKey: "\\"),

        // 上段（12 キー）
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiQ, normal: "た", shifted: "た", defaultRawKey: "q"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiW, normal: "て", shifted: "て", defaultRawKey: "w"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiE, normal: "い", shifted: "ぃ", defaultRawKey: "e"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiR, normal: "す", shifted: "す", defaultRawKey: "r"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiT, normal: "か", shifted: "か", defaultRawKey: "t"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiY, normal: "ん", shifted: "ん", defaultRawKey: "y"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiU, normal: "な", shifted: "な", defaultRawKey: "u"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiI, normal: "に", shifted: "に", defaultRawKey: "i"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiO, normal: "ら", shifted: "ら", defaultRawKey: "o"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiP, normal: "せ", shifted: "せ", defaultRawKey: "p"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiLeftBracket, normal: "゛", shifted: "゛", defaultRawKey: "@"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiRightBracket, normal: "゜", shifted: "「", defaultRawKey: "["),

        // 中段（12 キー）
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiA, normal: "ち", shifted: "ち", defaultRawKey: "a"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiS, normal: "と", shifted: "と", defaultRawKey: "s"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiD, normal: "し", shifted: "し", defaultRawKey: "d"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiF, normal: "は", shifted: "は", defaultRawKey: "f"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiG, normal: "き", shifted: "き", defaultRawKey: "g"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiH, normal: "く", shifted: "く", defaultRawKey: "h"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiJ, normal: "ま", shifted: "ま", defaultRawKey: "j"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiK, normal: "の", shifted: "の", defaultRawKey: "k"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiL, normal: "り", shifted: "り", defaultRawKey: "l"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiSemicolon, normal: "れ", shifted: "れ", defaultRawKey: ";"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiQuote, normal: "け", shifted: "け", defaultRawKey: ":"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiBackslash, normal: "む", shifted: "」", defaultRawKey: "]"),

        // 下段（11 キー）
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiZ, normal: "つ", shifted: "っ", defaultRawKey: "z"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiX, normal: "さ", shifted: "さ", defaultRawKey: "x"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiC, normal: "そ", shifted: "そ", defaultRawKey: "c"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiV, normal: "ひ", shifted: "ひ", defaultRawKey: "v"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiB, normal: "こ", shifted: "こ", defaultRawKey: "b"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiN, normal: "み", shifted: "み", defaultRawKey: "n"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiM, normal: "も", shifted: "も", defaultRawKey: "m"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiComma, normal: "ね", shifted: "、", defaultRawKey: ","),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiPeriod, normal: "る", shifted: "。", defaultRawKey: "."),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.ansiSlash, normal: "め", shifted: "・", defaultRawKey: "/"),
        JISKanaKeyMapping(keyCode: JISKanaKeyCode.jisUnderscore, normal: "ろ", shifted: "ろ", defaultRawKey: "_"),
    ]

    /// 仮想キーコードから高速に引くための辞書。
    public static let mappingByKeyCode: [UInt16: JISKanaKeyMapping] = {
        var dict: [UInt16: JISKanaKeyMapping] = [:]
        dict.reserveCapacity(mappings.count)
        for entry in mappings {
            dict[entry.keyCode] = entry
        }
        return dict
    }()

    /// 濁点（`゛`）との結合テーブル（21 文字・NFC 単一スカラー）。
    public static let dakutenMap: [Character: Character] = [
        "か": "が", "き": "ぎ", "く": "ぐ", "け": "げ", "こ": "ご",
        "さ": "ざ", "し": "じ", "す": "ず", "せ": "ぜ", "そ": "ぞ",
        "た": "だ", "ち": "ぢ", "つ": "づ", "て": "で", "と": "ど",
        "は": "ば", "ひ": "び", "ふ": "ぶ", "へ": "べ", "ほ": "ぼ",
        "う": "ゔ",
    ]

    /// 半濁点（`゜`）との結合テーブル（5 文字・NFC 単一スカラー）。
    public static let handakutenMap: [Character: Character] = [
        "は": "ぱ", "ひ": "ぴ", "ふ": "ぷ", "へ": "ぺ", "ほ": "ぽ",
    ]

    /// 指定の物理仮想キーコードが JIS かな配列に含まれるか判定する。
    public static func contains(physicalKeyCode: UInt16) -> Bool {
        mappingByKeyCode[physicalKeyCode] != nil
    }

    /// 物理仮想キーコードと `Shift` 状態から、かな文字と生打鍵の対応単位 `RomajiOutputUnit` を生成する。
    /// 対象外キー（テンキー等）の場合は `nil` を返す。
    public static func map(
        physicalKeyCode: UInt16,
        isShiftPressed: Bool,
        rawCharacters: String? = nil
    ) -> RomajiOutputUnit? {
        guard let entry = mappingByKeyCode[physicalKeyCode] else {
            return nil
        }
        let kana = isShiftPressed ? entry.shifted : entry.normal
        let raw: String
        if let rawCharacters, !rawCharacters.isEmpty, isPrintableASCII(rawCharacters) {
            raw = rawCharacters
        } else {
            raw = entry.defaultRawKey
        }
        return RomajiOutputUnit(kana: kana, romaji: raw)
    }

    /// 直前文字 `base` に濁点（`゛`）または半濁点（`゜`）を後置合成できる場合、NFC 合成文字を返す。
    public static func combine(base: Character, mark: String) -> Character? {
        switch mark {
        case "゛":
            return dakutenMap[base]
        case "゜":
            return handakutenMap[base]
        default:
            return nil
        }
    }

    private static func isPrintableASCII(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value > 0x7E {
                return false
            }
        }
        return true
    }
}
