import Foundation
import SumiFujiStorage

/// ローマ字からひらがなへの変換テーブルとプレフィックス判定を提供する。
public enum RomajiTable: Sendable {
    /// ローマ字列（小文字）から対応するひらがな・記号へのマッピング。
    public static let entries: [String: String] = [
        // 母音
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",

        // か行
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "kya": "きゃ", "kyi": "きぃ", "kyu": "きゅ", "kye": "きぇ", "kyo": "きょ",
        "kwa": "くぁ", "kwi": "くぃ", "kwu": "くぅ", "kwe": "くぇ", "kwo": "くぉ",
        "qa": "くぁ", "qi": "くぃ", "qu": "くぅ", "qe": "くぇ", "qo": "くぉ",
        "qya": "くゃ", "qyu": "くゅ", "qyo": "くょ",
        "ca": "か", "ci": "し", "cu": "く", "ce": "せ", "co": "こ",

        // が行
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "gya": "ぎゃ", "gyi": "ぎぃ", "gyu": "ぎゅ", "gye": "ぎぇ", "gyo": "ぎょ",
        "gwa": "ぐぁ", "gwi": "ぐぃ", "gwu": "ぐぅ", "gwe": "ぐぇ", "gwo": "ぐぉ",

        // さ行
        "sa": "さ", "si": "し", "shi": "し", "su": "す", "se": "せ", "so": "そ",
        "sya": "しゃ", "syi": "しぃ", "syu": "しゅ", "sye": "しぇ", "syo": "しょ",
        "sha": "しゃ", "shu": "しゅ", "she": "しぇ", "sho": "しょ",
        "swa": "すぁ", "swi": "すぃ", "swu": "すぅ", "swe": "すぇ", "swo": "すぉ",

        // ざ行
        "za": "ざ", "zi": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "zya": "じゃ", "zyi": "じぃ", "zyu": "じゅ", "zye": "じぇ", "zyo": "じょ",
        "ja": "じゃ", "ji": "じ", "ju": "じゅ", "je": "じぇ", "jo": "じょ",
        "jya": "じゃ", "jyi": "じぃ", "jyu": "じゅ", "jye": "じぇ", "jyo": "じょ",

        // た行
        "ta": "た", "ti": "ち", "chi": "ち", "tu": "つ", "tsu": "つ", "te": "て", "to": "と",
        "tya": "ちゃ", "tyi": "ちぃ", "tyu": "ちゅ", "tye": "ちぇ", "tyo": "ちょ",
        "cha": "ちゃ", "chu": "ちゅ", "che": "ちぇ", "cho": "ちょ",
        "cya": "ちゃ", "cyi": "ちぃ", "cyu": "ちゅ", "cye": "ちぇ", "cyo": "ちょ",
        "tha": "てゃ", "thi": "てぃ", "thu": "てゅ", "the": "てぇ", "tho": "てょ",
        "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ",
        "twa": "とぁ", "twi": "とぃ", "twu": "とぅ", "twe": "とぇ", "two": "とぉ",

        // だ行
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "dya": "ぢゃ", "dyi": "ぢぃ", "dyu": "ぢゅ", "dye": "ぢぇ", "dyo": "ぢょ",
        "dha": "でゃ", "dhi": "でぃ", "dhu": "でゅ", "dhe": "でぇ", "dho": "でょ",
        "dwa": "どぁ", "dwi": "どぃ", "dwu": "どぅ", "dwe": "どぇ", "dwo": "どぉ",

        // な行
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "nya": "にゃ", "nyi": "にぃ", "nyu": "にゅ", "nye": "にぇ", "nyo": "にょ",

        // は行
        "ha": "は", "hi": "ひ", "hu": "ふ", "fu": "ふ", "he": "へ", "ho": "ほ",
        "hya": "ひゃ", "hyi": "ひぃ", "hyu": "ひゅ", "hye": "ひぇ", "hyo": "ひょ",
        "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ",
        "fya": "ふゃ", "fyi": "ふぃ", "fyu": "ふゅ", "fye": "ふぇ", "fyo": "ふょ",
        "fwa": "ふぁ", "fwi": "ふぃ", "fwu": "ふぅ", "fwe": "ふぇ", "fwo": "ふぉ",

        // ば行
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "bya": "びゃ", "byi": "びぃ", "byu": "びゅ", "bye": "びぇ", "byo": "びょ",

        // ぱ行
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "pya": "ぴゃ", "pyi": "ぴぃ", "pyu": "ぴゅ", "pye": "ぴぇ", "pyo": "ぴょ",

        // ま行
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "mya": "みゃ", "myi": "みぃ", "myu": "みゅ", "mye": "みぇ", "myo": "みょ",

        // や行
        "ya": "や", "yi": "い", "yu": "ゆ", "ye": "いぇ", "yo": "よ",

        // ら行
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "rya": "りゃ", "ryi": "りぃ", "ryu": "りゅ", "rye": "りぇ", "ryo": "りょ",

        // わ行
        "wa": "わ", "wi": "うぃ", "wu": "う", "we": "うぇ", "wo": "を",
        "wyi": "ゐ", "wye": "ゑ",
        "wha": "うぁ", "whi": "うぃ", "whu": "う", "whe": "うぇ", "who": "うぉ",

        // ゔ行
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
        "vya": "ゔゃ", "vyi": "ゔぃ", "vyu": "ゔゅ", "vye": "ゔぇ", "vyo": "ゔょ",

        // 小書き文字（l / x 両対応）
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
        "lya": "ゃ", "lyi": "ぃ", "lyu": "ゅ", "lye": "ぇ", "lyo": "ょ",
        "xya": "ゃ", "xyi": "ぃ", "xyu": "ゅ", "xye": "ぇ", "xyo": "ょ",
        "ltu": "っ", "ltsu": "っ", "xtu": "っ", "xtsu": "っ",
        "lwa": "ゎ", "xwa": "ゎ",
        "lka": "ヵ", "lke": "ヶ", "xka": "ヵ", "xke": "ヶ",

        // 撥音
        "nn": "ん", "n'": "ん", "xn": "ん",

        // 長音・句読点・基本記号（かな入力時・Google 日本語入力 / macOS 標準 IM 準拠）
        "-": "ー",
        ",": "、",
        ".": "。",
        "[": "「",
        "]": "」",
        "/": "・",
        "!": "\u{FF01}", // ！
        "?": "\u{FF1F}", // ？
        "(": "\u{FF08}", // （
        ")": "\u{FF09}", // ）
        "{": "\u{FF5B}", // ｛
        "}": "\u{FF5D}", // ｝
        ":": "\u{FF1A}", // ：
        ";": "\u{FF1B}", // ；
        "~": "\u{301C}", // 〜（波ダッシュ）
        "'": "\u{2019}", // ’（直前が未確定 n のときは n' → ん が優先）
        "\"": "\u{201D}", // ”
        "\u{00A5}": "\u{FFE5}", // ¥ → ￥
        "\\": "\u{FF3C}", // \ → ＼
        "@": "\u{FF20}", // ＠
        "#": "\u{FF03}", // ＃
        "$": "\u{FF04}", // ＄
        "%": "\u{FF05}", // ％
        "&": "\u{FF06}", // ＆
        "*": "\u{FF0A}", // ＊
        "+": "\u{FF0B}", // ＋
        "=": "\u{FF1D}", // ＝
        "<": "\u{FF1C}", // ＜
        ">": "\u{FF1E}", // ＞
        "^": "\u{FF3E}", // ＾
        "_": "\u{FF3F}", // ＿
        "`": "\u{FF40}", // ｀
        "|": "\u{FF5C}", // ｜
    ]

    /// 全角数字モード（`NumberWidthMode.fullWidth`）選択時に合成する数字マッピング。
    public static let fullWidthNumberEntries: [String: String] = [
        "0": "０",
        "1": "１",
        "2": "２",
        "3": "３",
        "4": "４",
        "5": "５",
        "6": "６",
        "7": "７",
        "8": "８",
        "9": "９",
    ]

    /// いずれかのキーの真接頭辞（部分一致で追加入力を待つべき文字列）の集合。
    public static let validPrefixes: Set<String> = computeValidPrefixes(for: entries)

    /// 指定テーブル内の全キーから真接頭辞集合を事前計算する。
    public static func computeValidPrefixes(for entries: [String: String]) -> Set<String> {
        var prefixes = Set<String>()
        for key in entries.keys where key.count > 1 {
            var currentIndex = key.startIndex
            while let nextIndex = key.index(currentIndex, offsetBy: 1, limitedBy: key.endIndex),
                  nextIndex < key.endIndex {
                prefixes.insert(String(key[..<nextIndex]))
                currentIndex = nextIndex
            }
        }
        return prefixes
    }
}

/// デフォルトテーブルまたはカスタムオーバーレイを不変スナップショットとして保持するローマ字変換ルールテーブル。
/// 内部ストレージを不変参照共有することで、`InputConfiguration` や `RomajiBuffer` のコピー・等価比較を O(1) で行える。
public struct RomajiRuleTable: Equatable, Hashable, Sendable {
    private final class Storage: Sendable {
        let entries: [String: String]
        let validPrefixes: Set<String>
        let maxKeyLength: Int
        let isDefault: Bool

        init(
            entries: [String: String],
            validPrefixes: Set<String>,
            maxKeyLength: Int,
            isDefault: Bool
        ) {
            self.entries = entries
            self.validPrefixes = validPrefixes
            self.maxKeyLength = maxKeyLength
            self.isDefault = isDefault
        }
    }

    private let storage: Storage

    /// 既定のローマ字テーブル（半角数字・カスタムなし、共有不変インスタンス）。
    public static let `default` = RomajiRuleTable(
        entries: RomajiTable.entries,
        validPrefixes: RomajiTable.validPrefixes,
        isDefault: true
    )

    /// 全角数字モード用のベースローマ字テーブル（カスタムなし、共有不変インスタンス）。
    public static let fullWidthNumbers: RomajiRuleTable = {
        var merged = RomajiTable.entries
        for (key, value) in RomajiTable.fullWidthNumberEntries {
            merged[key] = value
        }
        return RomajiRuleTable(
            entries: merged,
            validPrefixes: RomajiTable.validPrefixes,
            isDefault: false
        )
    }()

    /// 指定された数字幅設定に対応するカスタムなしベーステーブルを O(1) で返す。
    public static func baseTable(for numberWidthMode: NumberWidthMode) -> RomajiRuleTable {
        switch numberWidthMode {
        case .halfWidth:
            return .default
        case .fullWidth:
            return .fullWidthNumbers
        }
    }

    /// ローマ字列（小文字）から出力文字列へのマッピング。
    public var entries: [String: String] { storage.entries }
    /// いずれかのキーの真接頭辞集合。
    public var validPrefixes: Set<String> { storage.validPrefixes }
    /// 登録済みキーの最大文字数。
    public var maxKeyLength: Int { storage.maxKeyLength }
    /// 既定テーブル（カスタムオーバーレイなし）であるか。
    public var isDefault: Bool { storage.isDefault }

    private init(
        entries: [String: String],
        validPrefixes: Set<String>,
        isDefault: Bool
    ) {
        let maxLength = entries.keys.reduce(into: 0) { partialResult, key in
            let count = key.count
            if count > partialResult {
                partialResult = count
            }
        }
        self.storage = Storage(
            entries: entries,
            validPrefixes: validPrefixes,
            maxKeyLength: maxLength,
            isDefault: isDefault
        )
    }

    /// 任意のルール辞書から不変テーブルを構築する。
    public init(entries: [String: String]) {
        if entries == RomajiTable.entries {
            self = .default
            return
        }
        let prefixes = RomajiTable.computeValidPrefixes(for: entries)
        self.init(entries: entries, validPrefixes: prefixes, isDefault: false)
    }

    /// 既定テーブルへ数字幅設定およびカスタムエントリ群を合成した不変テーブルを構築する。
    /// 優先順位は「`romaji_custom.tsv` カスタムルール > 数字幅設定 > 既定ローマ字テーブル」。
    /// `enabled == false` または有効エントリ 0 件時は `baseTable(for: numberWidthMode)` を O(1) で返す。
    /// 同一打鍵が複数渡された場合は先勝ちで適用する。
    public static func overlaying(
        customEntries: [RomajiCustomEntry],
        enabled: Bool = true,
        numberWidthMode: NumberWidthMode = .halfWidth
    ) -> RomajiRuleTable {
        let base = baseTable(for: numberWidthMode)
        guard enabled, !customEntries.isEmpty else {
            return base
        }

        var merged = base.entries
        var seenInputs = Set<String>()
        seenInputs.reserveCapacity(customEntries.count)
        for entry in customEntries {
            guard seenInputs.insert(entry.input).inserted else {
                continue
            }
            merged[entry.input] = entry.output
        }

        if merged == RomajiTable.entries {
            return .default
        }
        if merged == Self.fullWidthNumbers.entries {
            return .fullWidthNumbers
        }
        let prefixes = RomajiTable.computeValidPrefixes(for: merged)
        return RomajiRuleTable(entries: merged, validPrefixes: prefixes, isDefault: false)
    }

    public static func == (lhs: RomajiRuleTable, rhs: RomajiRuleTable) -> Bool {
        if lhs.storage === rhs.storage {
            return true
        }
        return lhs.storage.entries == rhs.storage.entries
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(storage.entries)
    }
}
