import Foundation

/// F6〜F10 および Ctrl+J/K/L による文字種変換の種別。
public enum TextTransformKind: Equatable, Hashable, Sendable {
    /// ひらがな（F6 / Ctrl+J）
    case hiragana
    /// 全角カタカナ（F7 / Ctrl+K）
    case fullWidthKatakana
    /// 半角カタカナ（F8）
    case halfWidthKatakana
    /// 全角英数（F9）
    case fullWidthAlphanumeric
    /// 半角英数（F10 / Ctrl+L）
    case halfWidthAlphanumeric
}

/// 英数変換（F9 / F10 / Ctrl+L）の連続押下によるケース切替状態。
public enum AlphanumericCaseMode: Equatable, Hashable, Sendable {
    /// 入力された元の大小文字をそのまま維持する。
    case original
    /// すべて小文字へ変換する。
    case lowercase
    /// すべて大文字へ変換する。
    case uppercase
    /// 先頭文字（空白区切り複数語の場合は各単語先頭）を大文字化する。
    case capitalized

    /// ローテーションの基準順序（元の大小文字 → すべて小文字 → すべて大文字 → 先頭大文字）。
    public static let rotationOrder: [AlphanumericCaseMode] = [
        .original,
        .lowercase,
        .uppercase,
        .capitalized,
    ]

    /// 基準順序における次のケースモードを返す（重複除去が必要な場合は `CharacterTransformer.nextAlphanumericCaseMode` を使用する）。
    public func next() -> AlphanumericCaseMode {
        switch self {
        case .original:
            return .lowercase
        case .lowercase:
            return .uppercase
        case .uppercase:
            return .capitalized
        case .capitalized:
            return .original
        }
    }
}

/// 変換セッション中で現在適用されている種別変換の状態。
public struct ActiveTransform: Equatable, Hashable, Sendable {
    public let kind: TextTransformKind
    public let caseMode: AlphanumericCaseMode

    public init(kind: TextTransformKind, caseMode: AlphanumericCaseMode = .original) {
        self.kind = kind
        self.caseMode = caseMode
    }
}

/// ひらがな・全角カタカナ・半角カタカナ・全角英数・半角英数の純粋な文字種変換器。
public enum CharacterTransformer: Sendable {
    /// 構成エントリ列に対して指定された文字種変換を適用する。
    public static func transform(
        entries: [CompositionEntry],
        kind: TextTransformKind,
        caseMode: AlphanumericCaseMode = .original
    ) -> String {
        switch kind {
        case .hiragana:
            return entries.map { entry in
                switch entry {
                case .kana(let unit):
                    return toHiragana(unit.kana)
                case .alphanumeric(let text):
                    return text
                }
            }.joined()

        case .fullWidthKatakana:
            return entries.map { entry in
                switch entry {
                case .kana(let unit):
                    return toFullWidthKatakana(unit.kana)
                case .alphanumeric(let text):
                    return text
                }
            }.joined()

        case .halfWidthKatakana:
            return entries.map { entry in
                switch entry {
                case .kana(let unit):
                    return toHalfWidthKatakana(unit.kana)
                case .alphanumeric(let text):
                    return toHalfWidthAscii(text)
                }
            }.joined()

        case .fullWidthAlphanumeric:
            return toFullWidthAlphanumeric(entries.rawText, caseMode: caseMode)

        case .halfWidthAlphanumeric:
            return toHalfWidthAlphanumeric(entries.rawText, caseMode: caseMode)
        }
    }

    /// カタカナをひらがなへ変換する（それ以外の文字は維持する）。
    public static func toHiragana(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value >= 0x30A1 && value <= 0x30F6, let converted = UnicodeScalar(value - 0x60) {
                result.unicodeScalars.append(converted)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// ひらがなを全角カタカナへ変換する（それ以外の文字は維持する）。
    public static func toFullWidthKatakana(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value >= 0x3041 && value <= 0x3096, let converted = UnicodeScalar(value + 0x60) {
                result.unicodeScalars.append(converted)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// ひらがな・全角カタカナを半角カタカナへ変換する（濁点・半濁点の結合展開を含む）。
    public static func toHalfWidthKatakana(_ text: String) -> String {
        let katakana = toFullWidthKatakana(text)
        var result = String()
        result.reserveCapacity(katakana.count)

        for character in katakana {
            if let mapped = halfWidthKatakanaMap[character] {
                result.append(mapped)
            } else {
                result.append(toHalfWidthAscii(String(character)))
            }
        }
        return result
    }

    /// 指定された生文字列と英数変換種別（`F9` / `F10` / `Ctrl+L`）に対し、
    /// 同一出力となるケースを重複除去したローテーション列を返す。
    public static func alphanumericCaseCycle(
        for rawText: String,
        kind: TextTransformKind
    ) -> [AlphanumericCaseMode] {
        guard kind == .fullWidthAlphanumeric || kind == .halfWidthAlphanumeric else {
            return [.original]
        }

        var cycle: [AlphanumericCaseMode] = []
        var seenOutputs = Set<String>()
        for mode in AlphanumericCaseMode.rotationOrder {
            let output: String
            switch kind {
            case .fullWidthAlphanumeric:
                output = toFullWidthAlphanumeric(rawText, caseMode: mode)
            case .halfWidthAlphanumeric:
                output = toHalfWidthAlphanumeric(rawText, caseMode: mode)
            case .hiragana, .fullWidthKatakana, .halfWidthKatakana:
                output = rawText
            }
            if seenOutputs.insert(output).inserted {
                cycle.append(mode)
            }
        }
        return cycle.isEmpty ? [.original] : cycle
    }

    /// 連続押下時の次の英数ケースモードを重複除去ローテーションで算出する。
    /// 初回押下または別種別からの切替時は常に `.original`（元の大小文字）を返す。
    public static func nextAlphanumericCaseMode(
        for rawText: String,
        kind: TextTransformKind,
        after previous: ActiveTransform?
    ) -> AlphanumericCaseMode {
        guard kind == .fullWidthAlphanumeric || kind == .halfWidthAlphanumeric else {
            return .original
        }

        let cycle = alphanumericCaseCycle(for: rawText, kind: kind)
        guard let firstMode = cycle.first else {
            return .original
        }
        guard let previous, previous.kind == kind else {
            return firstMode
        }

        if let currentIndex = cycle.firstIndex(of: previous.caseMode) {
            return cycle[(currentIndex + 1) % cycle.count]
        }

        let previousOutput: String = (kind == .fullWidthAlphanumeric)
            ? toFullWidthAlphanumeric(rawText, caseMode: previous.caseMode)
            : toHalfWidthAlphanumeric(rawText, caseMode: previous.caseMode)
        if let matchingIndex = cycle.firstIndex(where: { mode in
            let output: String = (kind == .fullWidthAlphanumeric)
                ? toFullWidthAlphanumeric(rawText, caseMode: mode)
                : toHalfWidthAlphanumeric(rawText, caseMode: mode)
            return output == previousOutput
        }) {
            return cycle[(matchingIndex + 1) % cycle.count]
        }
        return firstMode
    }

    /// 生文字列をケース変換したうえで全角英数・記号へ変換する。
    public static func toFullWidthAlphanumeric(
        _ text: String,
        caseMode: AlphanumericCaseMode = .original
    ) -> String {
        let normalizedHalf = toHalfWidthAscii(text)
        let cased = applyCase(normalizedHalf, mode: caseMode)

        var result = String()
        result.reserveCapacity(cased.count)
        for scalar in cased.unicodeScalars {
            let value = scalar.value
            if value == 0x20 {
                result.append("\u{3000}")
            } else if value == 0x00A5 {
                result.append("\u{FFE5}")
            } else if value >= 0x21 && value <= 0x7E, let converted = UnicodeScalar(value + 0xFEE0) {
                result.unicodeScalars.append(converted)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// 生文字列を半角 ASCII へ正規化したうえでケース変換する。
    public static func toHalfWidthAlphanumeric(
        _ text: String,
        caseMode: AlphanumericCaseMode = .original
    ) -> String {
        let normalizedHalf = toHalfWidthAscii(text)
        return applyCase(normalizedHalf, mode: caseMode)
    }

    /// 拗音など複数かなの末尾削除後に残った単一かな・記号に対応する標準ローマ字・生打鍵を返す。
    public static func fallbackRomaji(forSingleKana kana: String) -> String {
        if let mapped = singleKanaToRomajiMap[kana] {
            return mapped
        }
        if kana.unicodeScalars.count == 1,
           let scalar = kana.unicodeScalars.first,
           scalar.value >= 0xFF01 && scalar.value <= 0xFF5E,
           let converted = UnicodeScalar(scalar.value - 0xFEE0) {
            return String(converted)
        }
        return kana
    }

    // MARK: - 内部ヘルパー

    private static func toHalfWidthAscii(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value == 0x3000 {
                result.append(" ")
            } else if value == 0xFFE5 {
                result.append("\u{00A5}")
            } else if value == 0x301C {
                result.append("~")
            } else if value == 0x2019 {
                result.append("'")
            } else if value == 0x201D {
                result.append("\"")
            } else if value >= 0xFF01 && value <= 0xFF5E, let converted = UnicodeScalar(value - 0xFEE0) {
                result.unicodeScalars.append(converted)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func applyCase(_ text: String, mode: AlphanumericCaseMode) -> String {
        switch mode {
        case .original:
            return text
        case .lowercase:
            return text.lowercased()
        case .uppercase:
            return text.uppercased()
        case .capitalized:
            let lowered = text.lowercased()
            var result = String()
            result.reserveCapacity(lowered.count)
            var shouldCapitalizeNext = true
            for character in lowered {
                if character == " " || character == "\t" {
                    result.append(character)
                    shouldCapitalizeNext = true
                } else if shouldCapitalizeNext {
                    result.append(String(character).uppercased())
                    shouldCapitalizeNext = false
                } else {
                    result.append(character)
                }
            }
            return result
        }
    }

    /// 全角カタカナ・和文記号から半角カタカナへの変換テーブル。
    private static let halfWidthKatakanaMap: [Character: String] = [
        // 清音
        "ア": "ｱ", "イ": "ｲ", "ウ": "ｳ", "エ": "ｴ", "オ": "ｵ",
        "カ": "ｶ", "キ": "ｷ", "ク": "ｸ", "ケ": "ｹ", "コ": "ｺ",
        "サ": "ｻ", "シ": "ｼ", "ス": "ｽ", "セ": "ｾ", "ソ": "ｿ",
        "タ": "ﾀ", "チ": "ﾁ", "ツ": "ﾂ", "テ": "ﾃ", "ト": "ﾄ",
        "ナ": "ﾅ", "ニ": "ﾆ", "ヌ": "ﾇ", "ネ": "ﾈ", "ノ": "ﾉ",
        "ハ": "ﾊ", "ヒ": "ﾋ", "フ": "ﾌ", "ヘ": "ﾍ", "ホ": "ﾎ",
        "マ": "ﾏ", "ミ": "ﾐ", "ム": "ﾑ", "メ": "ﾒ", "モ": "ﾓ",
        "ヤ": "ﾔ", "ユ": "ﾕ", "ヨ": "ﾖ",
        "ラ": "ﾗ", "リ": "ﾘ", "ル": "ﾙ", "レ": "ﾚ", "ロ": "ﾛ",
        "ワ": "ﾜ", "ヲ": "ｦ", "ン": "ﾝ",
        // 小書き文字・旧仮名
        "ァ": "ｧ", "ィ": "ｨ", "ゥ": "ｩ", "ェ": "ｪ", "ォ": "ｫ",
        "ャ": "ｬ", "ュ": "ｭ", "ョ": "ｮ", "ッ": "ｯ",
        "ヮ": "ﾜ", "ヰ": "ｲ", "ヱ": "ｴ", "ヵ": "ｶ", "ヶ": "ｹ",
        // 濁音（基底文字＋半角濁点）
        "ガ": "ｶﾞ", "ギ": "ｷﾞ", "グ": "ｸﾞ", "ゲ": "ｹﾞ", "ゴ": "ｺﾞ",
        "ザ": "ｻﾞ", "ジ": "ｼﾞ", "ズ": "ｽﾞ", "ゼ": "ｾﾞ", "ゾ": "ｿﾞ",
        "ダ": "ﾀﾞ", "ヂ": "ﾁﾞ", "ヅ": "ﾂﾞ", "デ": "ﾃﾞ", "ド": "ﾄﾞ",
        "バ": "ﾊﾞ", "ビ": "ﾋﾞ", "ブ": "ﾌﾞ", "ベ": "ﾍﾞ", "ボ": "ﾎﾞ",
        "ヴ": "ｳﾞ", "ヷ": "ﾜﾞ", "ヸ": "ｲﾞ", "ヹ": "ｴﾞ", "ヺ": "ｦﾞ",
        // 半濁音（基底文字＋半角半濁点）
        "パ": "ﾊﾟ", "ピ": "ﾋﾟ", "プ": "ﾌﾟ", "ペ": "ﾍﾟ", "ポ": "ﾎﾟ",
        // 長音・句読点・約物
        "ー": "ｰ", "、": "､", "。": "｡", "「": "｢", "」": "｣", "・": "･",
        "゛": "ﾞ", "゜": "ﾟ",
    ]

    /// 単一ひらがなから標準ローマ字への逆引きテーブル（拗音の一部削除時などのフォールバック用）。
    private static let singleKanaToRomajiMap: [String: String] = [
        "あ": "a", "い": "i", "う": "u", "え": "e", "お": "o",
        "か": "ka", "き": "ki", "く": "ku", "け": "ke", "こ": "ko",
        "が": "ga", "ぎ": "gi", "ぐ": "gu", "げ": "ge", "ご": "go",
        "さ": "sa", "し": "shi", "す": "su", "せ": "se", "そ": "so",
        "ざ": "za", "じ": "ji", "ず": "zu", "ぜ": "ze", "ぞ": "zo",
        "た": "ta", "ち": "chi", "つ": "tsu", "て": "te", "と": "to",
        "だ": "da", "ぢ": "di", "づ": "du", "で": "de", "ど": "do",
        "な": "na", "に": "ni", "ぬ": "nu", "ね": "ne", "の": "no",
        "は": "ha", "ひ": "hi", "ふ": "fu", "へ": "he", "ほ": "ho",
        "ば": "ba", "び": "bi", "ぶ": "bu", "べ": "be", "ぼ": "bo",
        "ぱ": "pa", "ぴ": "pi", "ぷ": "pu", "ぺ": "pe", "ぽ": "po",
        "ま": "ma", "み": "mi", "む": "mu", "め": "me", "も": "mo",
        "や": "ya", "ゆ": "yu", "よ": "yo",
        "ら": "ra", "り": "ri", "る": "ru", "れ": "re", "ろ": "ro",
        "わ": "wa", "ゐ": "wyi", "ゑ": "wye", "を": "wo", "ん": "n",
        "ゔ": "vu",
        "ぁ": "xa", "ぃ": "xi", "ぅ": "xu", "ぇ": "xe", "ぉ": "xo",
        "ゃ": "xya", "ゅ": "xyu", "ょ": "xyo", "っ": "xtu", "ゎ": "xwa",
        "ヵ": "xka", "ヶ": "xke",
        "ー": "-", "、": ",", "。": ".", "「": "[", "」": "]", "・": "/",
        "\u{301C}": "~",
        "\u{2019}": "'",
        "\u{201D}": "\"",
        "\u{FFE5}": "\u{00A5}",
    ]
}
