import Foundation

/// ユーザー辞書で指定可能な品詞種別および IPADic / AzooKey 互換の CID / MID マッピング。
public enum UserDictionaryPartOfSpeech: String, CaseIterable, Equatable, Hashable, Codable, Sendable, Identifiable {
    case properNoun = "固有名詞"
    case noun = "名詞"
    case sahenNoun = "サ変名詞"
    case personName = "人名"
    case familyName = "姓"
    case givenName = "名"
    case organization = "組織"
    case placeName = "地名"
    case symbol = "記号"

    /// 省略・未知の品詞指定時に使用する既定品詞。
    public static let defaultValue: UserDictionaryPartOfSpeech = .properNoun

    public var id: String { rawValue }

    /// UI および TSV 出力用の表示名。
    public var displayName: String { rawValue }

    /// `AzooKeyKanaKanjiConverter` の `DicdataElement.lcid` / `rcid` に対応する接続 ID。
    public var cid: Int {
        switch self {
        case .properNoun: 1288
        case .noun: 1285
        case .sahenNoun: 1283
        case .personName: 1289
        case .familyName: 1290
        case .givenName: 1291
        case .organization: 1292
        case .placeName: 1293
        case .symbol: 5
        }
    }

    /// `AzooKeyKanaKanjiConverter` の `DicdataElement.mid` に対応する意味 ID。
    public var mid: Int {
        switch self {
        case .properNoun: 501
        case .noun: 501
        case .sahenNoun: 501
        case .personName: 501
        case .familyName: 344
        case .givenName: 370
        case .organization: 378
        case .placeName: 501
        case .symbol: 501
        }
    }

    /// TSV の品詞列文字列を解決する。省略・空文字・未知の名称は既定の `固有名詞` へフォールバックする。
    public static func parse(_ rawValue: String?) -> UserDictionaryPartOfSpeech {
        guard let rawValue else {
            return defaultValue
        }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return defaultValue
        }
        return UserDictionaryPartOfSpeech(rawValue: trimmed) ?? defaultValue
    }
}

/// ユーザー辞書エントリのバリデーションおよび登録時エラー。
public enum UserDictionaryValidationError: Error, Equatable, Sendable, LocalizedError {
    case emptyReading
    case readingTooLong(maxLength: Int)
    case invalidReadingCharacter
    case emptyWord
    case wordTooLong(maxLength: Int)
    case invalidWordControlCharacter
    case duplicateEntry
    case entryLimitExceeded(maxCount: Int)
    case fileSizeLimitExceeded(maxBytes: UInt64)
    case unreadableExistingFile

    public var errorDescription: String? {
        switch self {
        case .emptyReading:
            return "読みを入力してください。"
        case .readingTooLong(let maxLength):
            return "読みは \(maxLength) 文字以内で入力してください。"
        case .invalidReadingCharacter:
            return "読みにはひらがな・全角カタカナ・「ー」「・」のみ使用できます。"
        case .emptyWord:
            return "単語を入力してください。"
        case .wordTooLong(let maxLength):
            return "単語は \(maxLength) 文字以内で入力してください。"
        case .invalidWordControlCharacter:
            return "単語にタブ・改行・制御文字は使用できません。"
        case .duplicateEntry:
            return "同じ読みと単語の組み合わせはすでに登録されています。"
        case .entryLimitExceeded(let maxCount):
            return "登録上限（\(maxCount) 件）に達しているため追加できません。"
        case .fileSizeLimitExceeded(let maxBytes):
            let megabytes = maxBytes / (1024 * 1024)
            return "ユーザー辞書ファイルのサイズ上限（\(megabytes) MB）を超えています。"
        case .unreadableExistingFile:
            return "既存のユーザー辞書ファイルを UTF-8 として読み込めないため、安全のため書き込みを中止しました。"
        }
    }
}

/// ユーザー辞書の 1 エントリを表す純粋データモデル。
public struct UserDictionaryEntry: Equatable, Hashable, Sendable, Identifiable {
    /// 読みの最大文字数（`DicdataStore.maxlength == 20` と整合）。
    public static let maxReadingLength = 20
    /// 単語の最大文字数。
    public static let maxWordLength = 128

    /// 重複判定・同一性判定に用いる正規化キー（`(katakanaReading, word)`）。
    public struct IdentityKey: Equatable, Hashable, Sendable {
        public let katakanaReading: String
        public let word: String

        public init(katakanaReading: String, word: String) {
            self.katakanaReading = katakanaReading
            self.word = word
        }
    }

    /// TSV 上の表示用読み（NFC 正規化済み）。
    public let reading: String
    /// 変換エンジン照合・重複判定用の全角カタカナ読み（NFC 正規化済み）。
    public let katakanaReading: String
    /// ひらがな正規化読み。
    public let hiraganaReading: String
    /// 登録単語。
    public let word: String
    /// 品詞。
    public let partOfSpeech: UserDictionaryPartOfSpeech
    /// 任意コメント（タブ・改行除去済み）。
    public let comment: String

    public var identityKey: IdentityKey {
        IdentityKey(katakanaReading: katakanaReading, word: word)
    }

    public var id: String {
        "\(katakanaReading)\u{001F}\(word)"
    }

    /// 検証・正規化済み入力からエントリを生成する。
    public static func validated(
        reading: String,
        word: String,
        partOfSpeech: UserDictionaryPartOfSpeech = .defaultValue,
        comment: String = ""
    ) -> Result<UserDictionaryEntry, UserDictionaryValidationError> {
        let normalizedReading = reading.precomposedStringWithCanonicalMapping
        guard !normalizedReading.isEmpty else {
            return .failure(.emptyReading)
        }
        guard normalizedReading.count <= maxReadingLength else {
            return .failure(.readingTooLong(maxLength: maxReadingLength))
        }
        for scalar in normalizedReading.unicodeScalars {
            guard isAllowedReadingScalar(scalar) else {
                return .failure(.invalidReadingCharacter)
            }
        }

        guard !word.isEmpty else {
            return .failure(.emptyWord)
        }
        guard !word.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(.emptyWord)
        }
        guard word.count <= maxWordLength else {
            return .failure(.wordTooLong(maxLength: maxWordLength))
        }
        for scalar in word.unicodeScalars {
            if isDisallowedWordScalar(scalar) {
                return .failure(.invalidWordControlCharacter)
            }
        }

        let katakana = toFullWidthKatakana(normalizedReading)
        let hiragana = toHiragana(normalizedReading)
        let sanitizedComment = sanitizeComment(comment)

        return .success(
            UserDictionaryEntry(
                reading: normalizedReading,
                katakanaReading: katakana,
                hiraganaReading: hiragana,
                word: word,
                partOfSpeech: partOfSpeech,
                comment: sanitizedComment
            )
        )
    }

    internal init(
        reading: String,
        katakanaReading: String,
        hiraganaReading: String,
        word: String,
        partOfSpeech: UserDictionaryPartOfSpeech,
        comment: String
    ) {
        self.reading = reading
        self.katakanaReading = katakanaReading
        self.hiraganaReading = hiraganaReading
        self.word = word
        self.partOfSpeech = partOfSpeech
        self.comment = comment
    }

    /// ひらがな（`ぁ`〜`ゖ`）・全角カタカナ（`ァ`〜`ヶ`）・`ー`・`・` のみを許可する。
    public static func isAllowedReadingScalar(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (0x3041...0x3096).contains(value)
            || (0x30A1...0x30F6).contains(value)
            || value == 0x30FC
            || value == 0x30FB
    }

    /// 制御文字・タブ・改行を禁止する。
    public static func isDisallowedWordScalar(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        if value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value) {
            return true
        }
        if value == 0x2028 || value == 0x2029 {
            return true
        }
        return false
    }

    /// ひらがなを全角カタカナへ変換する（それ以外の文字は維持）。
    public static func toFullWidthKatakana(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x3041...0x3096).contains(value), let converted = UnicodeScalar(value + 0x60) {
                result.unicodeScalars.append(converted)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// 全角カタカナをひらがなへ変換する（それ以外の文字は維持）。
    public static func toHiragana(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x30A1...0x30F6).contains(value), let converted = UnicodeScalar(value - 0x60) {
                result.unicodeScalars.append(converted)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// コメント欄からタブ・改行・制御文字を除去して安全な 1 行文字列へ整形する。
    public static func sanitizeComment(_ rawComment: String) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(rawComment.unicodeScalars.count)
        for scalar in rawComment.unicodeScalars {
            if scalar == "\t" || scalar == "\n" || scalar == "\r" {
                scalars.append(" ")
            } else if !isDisallowedWordScalar(scalar) {
                scalars.append(scalar)
            }
        }
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespaces)
    }
}
