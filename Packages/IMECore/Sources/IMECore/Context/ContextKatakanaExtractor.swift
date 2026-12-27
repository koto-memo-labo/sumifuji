import Foundation

/// 周囲テキストおよびウィンドウタイトル由来のカタカナ語を
/// 変換前の動的辞書へ一時注入するための設定値（完全ローカル・揮発性）。
public struct DynamicKatakanaVocabularyConfiguration: Equatable, Hashable, Sendable {
    /// 動的カタカナ語注入を有効にするか。
    public let isEnabled: Bool
    /// 抽出対象とする最小文字数（1〜2 文字の短語は誤爆防止のため最低 2 以上、既定 3）。
    public let minimumLength: Int
    /// 抽出対象とする最大文字数（`DicdataStore.maxlength == 20` に合わせて最大 20）。
    public let maximumLength: Int
    /// 文脈全体から抽出保持する最大エントリ数。
    public let maxExtractedEntries: Int
    /// 入力読みへスコープ絞込した後に動的辞書へ渡す最大エントリ数。
    public let maxInjectedEntries: Int
    /// ウィンドウタイトルも抽出ソースに含めるか。
    public let includeWindowTitle: Bool
    /// 確定履歴フォールバック（`isHistoryFallback == true`）由来の直前テキストも抽出対象にするか。
    public let allowHistoryFallback: Bool
    /// `ヴ` を含むカタカナ語に対し、バ行入力揺れ（`ヴァ→バ` 等）の補助読み 1 パターンを追加するか。
    public let enableVuBaFallback: Bool
    /// 中黒 `・` を含む複合語に対し、中黒を除去した連続読み→中黒あり表記のエントリを追加するか（既定 `false`）。
    public let enableNakaguroConcatenatedReading: Bool
    /// 動的辞書エントリへ設定する基準コスト（`DicdataElement.value`、`-16.5...0.0`）。
    public let baseEntryValue: Float
    /// 3 文字以下の短語へ追加適用するコスト調整値（既定 `-1.0`：既存高頻度漢字語の上書きを抑止）。
    public let shortEntryValuePenalty: Float
    /// カーソル直前テキストから走査対象とする防御的最大文字数（既定 2,000 文字）。
    public let maxPrecedingScanLength: Int

    /// `DicdataStore.maxlength` と整合する最大読み長。
    public static let engineMaxReadingLength = 20
    /// `DicdataStore.threshold (-17)` を確実に上回る最小コスト下限。
    public static let minimumSafeEntryValue: Float = -16.5
    /// カーソル直前テキストのデフォルト最大走査文字数。
    public static let defaultMaxPrecedingScanLength = ContextTextExtractor.defaultMaxPrecedingLength

    /// 動的カタカナ語注入を無効化した設定（テスト・評価切替用）。
    public static let disabled = DynamicKatakanaVocabularyConfiguration(isEnabled: false)

    /// 推奨パラメータで動的カタカナ語注入を有効化した設定。
    public static let enabledDefault = DynamicKatakanaVocabularyConfiguration(isEnabled: true)

    /// 本番既定設定（Phase 4A 確定パラメータ）。
    public static let `default` = DynamicKatakanaVocabularyConfiguration.enabledDefault

    public init(
        isEnabled: Bool = false,
        minimumLength: Int = 3,
        maximumLength: Int = 20,
        maxExtractedEntries: Int = 48,
        maxInjectedEntries: Int = 16,
        includeWindowTitle: Bool = true,
        allowHistoryFallback: Bool = true,
        enableVuBaFallback: Bool = true,
        enableNakaguroConcatenatedReading: Bool = false,
        baseEntryValue: Float = -10.0,
        shortEntryValuePenalty: Float = -1.0,
        maxPrecedingScanLength: Int = DynamicKatakanaVocabularyConfiguration.defaultMaxPrecedingScanLength
    ) {
        let clampedMin = min(max(2, minimumLength), Self.engineMaxReadingLength)
        let clampedMax = min(max(clampedMin, maximumLength), Self.engineMaxReadingLength)
        self.isEnabled = isEnabled
        self.minimumLength = clampedMin
        self.maximumLength = clampedMax
        self.maxExtractedEntries = max(0, maxExtractedEntries)
        self.maxInjectedEntries = max(0, maxInjectedEntries)
        self.includeWindowTitle = includeWindowTitle
        self.allowHistoryFallback = allowHistoryFallback
        self.enableVuBaFallback = enableVuBaFallback
        self.enableNakaguroConcatenatedReading = enableNakaguroConcatenatedReading
        self.baseEntryValue = Self.clampEntryValue(baseEntryValue)
        self.shortEntryValuePenalty = min(0.0, shortEntryValuePenalty)
        self.maxPrecedingScanLength = max(0, maxPrecedingScanLength)
    }

    /// 対象表記の文字数に応じた有効コストを返す。
    public func effectiveValue(forWordLength length: Int) -> Float {
        let adjusted = length <= 3
            ? (baseEntryValue + shortEntryValuePenalty)
            : baseEntryValue
        return Self.clampEntryValue(adjusted)
    }

    private static func clampEntryValue(_ value: Float) -> Float {
        guard value.isFinite else {
            return -10.0
        }
        return min(0.0, max(minimumSafeEntryValue, value))
    }
}

/// 動的辞書へ一時注入するカタカナ語 1 エントリの純粋データモデル。
public struct DynamicKatakanaEntry: Equatable, Hashable, Sendable {
    /// 辞書へ登録する表記（NFC 正規化済み全角カタカナ。必要に応じ長音・中黒を含む）。
    public let word: String
    /// 変換エンジン照合用の全角カタカナ読み（`DicdataElement.ruby` 相当）。
    public let katakanaReading: String
    /// 逆算したひらがな読み。
    public let hiraganaReading: String
    /// 動的辞書エントリに付与する対数生起確率コスト。
    public let value: Float

    public init(
        word: String,
        katakanaReading: String,
        hiraganaReading: String,
        value: Float
    ) {
        self.word = word
        self.katakanaReading = katakanaReading
        self.hiraganaReading = hiraganaReading
        self.value = value
    }
}

/// `InputContext`（周囲テキストおよびウィンドウタイトル）からカタカナ固有名詞・造語候補を
/// ステートレスかつ純粋関数で抽出し、入力読みスコープへ絞り込む抽出器。
/// - 機密入力欄（`InputContext.isSecureField == true`）では即座に空配列を返す。
/// - メモリ上の一時処理のみで完結し、ディスク保存・永続キャッシュ・ログ出力を一切行わない。
public enum ContextKatakanaExtractor: Sendable {
    /// `precedingText` 内で直後テキスト・ウィンドウタイトルより優先して収集するカーソル近傍幅（文字数）。
    /// 2,000 文字拡張時にカタカナ密集文書で 48 枠が枯渇し、`followingText` / `windowTitle` が落ちるのを防ぐ。
    internal static let nearPrecedingPriorityWindow = 300

    /// `InputContext` から動的辞書候補のカタカナ語列を優先順位順（カーソル近傍優先）で抽出する。
    public static func extract(
        from context: InputContext,
        configuration: DynamicKatakanaVocabularyConfiguration = .enabledDefault
    ) -> [DynamicKatakanaEntry] {
        guard configuration.isEnabled,
              !context.isSecureField,
              configuration.maxExtractedEntries > 0 else {
            return []
        }

        var results: [DynamicKatakanaEntry] = []
        results.reserveCapacity(min(configuration.maxExtractedEntries, 16))
        var seenPairs = Set<EntryKey>()

        func appendEntry(word: String, katakanaReading: String) {
            guard results.count < configuration.maxExtractedEntries else {
                return
            }
            guard katakanaReading.count >= configuration.minimumLength,
                  katakanaReading.count <= configuration.maximumLength else {
                return
            }
            let key = EntryKey(word: word, katakanaReading: katakanaReading)
            guard seenPairs.insert(key).inserted else {
                return
            }
            let hiragana = reverseHiraganaReading(from: katakanaReading)
            let value = configuration.effectiveValue(forWordLength: word.count)
            results.append(
                DynamicKatakanaEntry(
                    word: word,
                    katakanaReading: katakanaReading,
                    hiraganaReading: hiragana,
                    value: value
                )
            )
        }

        func appendCandidate(word: String, katakanaReading: String) {
            appendEntry(word: word, katakanaReading: katakanaReading)
            if configuration.enableVuBaFallback,
               let vuFallback = vuToBaFallbackKatakana(from: katakanaReading) {
                appendEntry(word: word, katakanaReading: vuFallback)
            }
        }

        func appendPairs(
            _ pairs: [(word: String, katakanaReading: String)],
            reverseOrder: Bool
        ) {
            guard results.count < configuration.maxExtractedEntries, !pairs.isEmpty else {
                return
            }
            if reverseOrder {
                for pair in pairs.reversed() {
                    if results.count >= configuration.maxExtractedEntries {
                        break
                    }
                    appendCandidate(word: pair.word, katakanaReading: pair.katakanaReading)
                }
            } else {
                for pair in pairs {
                    if results.count >= configuration.maxExtractedEntries {
                        break
                    }
                    appendCandidate(word: pair.word, katakanaReading: pair.katakanaReading)
                }
            }
        }

        func collect(from rawText: String?, reverseOrder: Bool) {
            guard results.count < configuration.maxExtractedEntries,
                  let rawText,
                  !rawText.isEmpty else {
                return
            }
            let spans = extractCandidatePairs(from: rawText, configuration: configuration)
            appendPairs(spans, reverseOrder: reverseOrder)
        }

        // カーソル直前テキストは防御的上限（既定 2,000 文字）で切り出した全体から 1 回だけスパン抽出し、
        // 境界またぎ語を分断せずに「直前 300 文字」と「301〜上限文字」の 2 帯域へ振り分ける。
        let precedingBuckets: (
            near: [(word: String, katakanaReading: String)],
            far: [(word: String, katakanaReading: String)]
        )
        if !(context.isHistoryFallback && !configuration.allowHistoryFallback),
           let trimmedPreceding = ContextTextExtractor.trimPreceding(
               context.precedingText,
               maxLength: configuration.maxPrecedingScanLength
           ) {
            precedingBuckets = extractPrecedingCandidatePairsPartitioned(
                from: trimmedPreceding,
                nearWindowLength: Self.nearPrecedingPriorityWindow,
                configuration: configuration
            )
        } else {
            precedingBuckets = ([], [])
        }

        // 優先順位 1: カーソル直前テキスト近傍（直前 300 文字・末尾＝直近出現優先）
        appendPairs(precedingBuckets.near, reverseOrder: true)

        // 優先順位 2: カーソル直後テキスト（先頭＝カーソル近傍優先。履歴フォールバック時の外部右文脈は除外）
        if !context.isHistoryFallback || context.hasSessionFollowingContext {
            collect(from: context.followingText, reverseOrder: false)
        }

        // 優先順位 3: ウィンドウタイトル（設定有効時のみ）
        if configuration.includeWindowTitle {
            collect(from: context.windowTitle, reverseOrder: false)
        }

        // 優先順位 4: カーソル直前テキスト拡張帯（301〜最大走査幅・末尾＝直近出現優先）
        appendPairs(precedingBuckets.far, reverseOrder: true)

        return results
    }

    /// `InputContext` から抽出したカタカナ語のうち、今回の変換対象読み `reading` に
    /// 部分一致し得るエントリのみをスコープ絞込して返す（読み長降順・最大 `maxInjectedEntries` 件）。
    /// 一致語が 0 件なら空配列を返し、変換エンジンの静的キャッシュを阻害しない。
    public static func extractMatching(
        from context: InputContext,
        forReading reading: String,
        configuration: DynamicKatakanaVocabularyConfiguration = .enabledDefault
    ) -> [DynamicKatakanaEntry] {
        guard configuration.isEnabled,
              !context.isSecureField,
              !reading.isEmpty,
              configuration.maxInjectedEntries > 0 else {
            return []
        }

        let normalizedInput = reading.precomposedStringWithCanonicalMapping
        let katakanaInput = CharacterTransformer.toFullWidthKatakana(normalizedInput)
        guard katakanaInput.count >= configuration.minimumLength else {
            return []
        }

        let extracted = extract(from: context, configuration: configuration)
        guard !extracted.isEmpty else {
            return []
        }

        let matched = extracted.filter { entry in
            katakanaInput.contains(entry.katakanaReading)
        }
        guard !matched.isEmpty else {
            return []
        }

        // 同じ優先順位のなかでは長い語を先に並べつつ、元の抽出優先順（直近優先）を安定維持する。
        let sorted = matched.enumerated().sorted { lhs, rhs in
            let lhsLen = lhs.element.katakanaReading.count
            let rhsLen = rhs.element.katakanaReading.count
            if lhsLen != rhsLen {
                return lhsLen > rhsLen
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        if sorted.count <= configuration.maxInjectedEntries {
            return sorted
        }
        return Array(sorted.prefix(configuration.maxInjectedEntries))
    }

    /// 全角カタカナ語から入力用のひらがな読みを逆算する（`ヴ→ゔ`・小書き・長音 `ー`・中黒 `・` 対応）。
    internal static func reverseHiraganaReading(from katakanaWord: String) -> String {
        CharacterTransformer.toHiragana(katakanaWord.precomposedStringWithCanonicalMapping)
    }

    /// `ヴ` を含むカタカナ読みから、バ行入力揺れ用の全置換 1 パターンを生成する。
    /// `ヴ` を含まない場合や変換前後で変化しない場合は `nil` を返す。
    internal static func vuToBaFallbackKatakana(from katakanaReading: String) -> String? {
        guard katakanaReading.contains("ヴ") else {
            return nil
        }

        let chars = Array(katakanaReading)
        var result = String()
        result.reserveCapacity(chars.count)

        var index = 0
        while index < chars.count {
            let current = chars[index]
            if current == "ヴ" {
                let next: Character? = (index + 1 < chars.count) ? chars[index + 1] : nil
                switch next {
                case "ァ":
                    result.append("バ")
                    index += 2
                case "ィ":
                    result.append("ビ")
                    index += 2
                case "ェ":
                    result.append("ベ")
                    index += 2
                case "ォ":
                    result.append("ボ")
                    index += 2
                case "ャ":
                    result.append("ビャ")
                    index += 2
                case "ュ":
                    result.append("ビュ")
                    index += 2
                case "ョ":
                    result.append("ビョ")
                    index += 2
                default:
                    result.append("ブ")
                    index += 1
                }
            } else {
                result.append(current)
                index += 1
            }
        }

        return (result != katakanaReading && !result.isEmpty) ? result : nil
    }

    /// 一般高頻度カタカナ語・セリフ和語カタカナ化など誤爆抑止用の静的ストップワード判定。
    internal static func isStopWord(_ katakanaWord: String) -> Bool {
        stopWords.contains(katakanaWord)
    }

    // MARK: - 内部スパン切り出し・バリデーション

    private struct EntryKey: Hashable {
        let word: String
        let katakanaReading: String
    }

    private static func extractPrecedingCandidatePairsPartitioned(
        from rawText: String,
        nearWindowLength: Int,
        configuration: DynamicKatakanaVocabularyConfiguration
    ) -> (
        near: [(word: String, katakanaReading: String)],
        far: [(word: String, katakanaReading: String)]
    ) {
        let normalized = rawText.precomposedStringWithCanonicalMapping
        let nearStartIndex: String.Index
        if nearWindowLength <= 0 {
            nearStartIndex = normalized.endIndex
        } else {
            nearStartIndex = normalized.index(
                normalized.endIndex,
                offsetBy: -nearWindowLength,
                limitedBy: normalized.startIndex
            ) ?? normalized.startIndex
        }

        var nearPairs: [(word: String, katakanaReading: String)] = []
        var farPairs: [(word: String, katakanaReading: String)] = []
        var currentScalars: [UnicodeScalar] = []

        func flushRawSpan(endingAt endIndex: String.Index) {
            guard !currentScalars.isEmpty else {
                return
            }
            defer {
                currentScalars.removeAll(keepingCapacity: true)
            }
            let rawSpan = String(String.UnicodeScalarView(currentScalars))
            if endIndex > nearStartIndex {
                appendValidatedPairs(fromRawSpan: rawSpan, configuration: configuration, into: &nearPairs)
            } else {
                appendValidatedPairs(fromRawSpan: rawSpan, configuration: configuration, into: &farPairs)
            }
        }

        let scalars = normalized.unicodeScalars
        var cursor = scalars.startIndex
        while cursor < scalars.endIndex {
            let scalar = scalars[cursor]
            if isSpanScalar(scalar) {
                currentScalars.append(scalar)
            } else {
                flushRawSpan(endingAt: cursor)
            }
            cursor = scalars.index(after: cursor)
        }
        flushRawSpan(endingAt: scalars.endIndex)

        return (nearPairs, farPairs)
    }

    private static func extractCandidatePairs(
        from rawText: String,
        configuration: DynamicKatakanaVocabularyConfiguration
    ) -> [(word: String, katakanaReading: String)] {
        let normalized = rawText.precomposedStringWithCanonicalMapping
        var pairs: [(word: String, katakanaReading: String)] = []

        var currentScalars: [UnicodeScalar] = []

        func flushRawSpan() {
            guard !currentScalars.isEmpty else {
                return
            }
            defer {
                currentScalars.removeAll(keepingCapacity: true)
            }
            let rawSpan = String(String.UnicodeScalarView(currentScalars))
            appendValidatedPairs(fromRawSpan: rawSpan, configuration: configuration, into: &pairs)
        }

        for scalar in normalized.unicodeScalars {
            if isSpanScalar(scalar) {
                currentScalars.append(scalar)
            } else {
                flushRawSpan()
            }
        }
        flushRawSpan()

        return pairs
    }

    private static func appendValidatedPairs(
        fromRawSpan rawSpan: String,
        configuration: DynamicKatakanaVocabularyConfiguration,
        into pairs: inout [(word: String, katakanaReading: String)]
    ) {
        // 単独の中黒 `・` のみを複合語連結子とみなし、連続中黒 `・・` や先頭・末尾の `・` でグループ分割する。
        var compoundGroups: [[String]] = []
        var currentGroup: [String] = []
        var currentSegment = String()
        var consecutiveDots = 0

        func finishSegment() {
            if !currentSegment.isEmpty {
                let trimmed = trimLeadingProlongedMarks(currentSegment)
                if !trimmed.isEmpty {
                    currentGroup.append(trimmed)
                } else if !currentGroup.isEmpty {
                    compoundGroups.append(currentGroup)
                    currentGroup.removeAll(keepingCapacity: true)
                }
                currentSegment.removeAll(keepingCapacity: true)
            }
        }

        for character in rawSpan {
            if character == "・" {
                finishSegment()
                consecutiveDots += 1
                if consecutiveDots >= 2, !currentGroup.isEmpty {
                    compoundGroups.append(currentGroup)
                    currentGroup.removeAll(keepingCapacity: true)
                }
            } else {
                if currentGroup.isEmpty && consecutiveDots > 0 {
                    // 先頭中黒の直後は新規グループ開始
                }
                consecutiveDots = 0
                currentSegment.append(character)
            }
        }
        finishSegment()
        if !currentGroup.isEmpty {
            compoundGroups.append(currentGroup)
        }

        for group in compoundGroups {
            // 1. 各単独パート（3 文字以上等の条件を満たすもの）を登録
            for part in group {
                if isValidStandaloneKatakanaWord(part, configuration: configuration) {
                    pairs.append((word: part, katakanaReading: part))
                }
            }

            // 2. 単独中黒で連結された 2 パート以上の複合語を登録
            if group.count >= 2 {
                let allPartsWellFormed = group.allSatisfy { isWellFormedCompoundPart($0) }
                if allPartsWellFormed {
                    let fullWord = group.joined(separator: "・")
                    if isValidCompoundKatakanaWord(fullWord, configuration: configuration) {
                        // `/` 入力で中黒を含めて打つケース用
                        pairs.append((word: fullWord, katakanaReading: fullWord))
                        // 中黒なし連続読み→中黒あり表記（既定 false、設定有効時のみ）
                        if configuration.enableNakaguroConcatenatedReading {
                            let concatenatedReading = group.joined()
                            if concatenatedReading.count >= configuration.minimumLength,
                               concatenatedReading.count <= configuration.maximumLength,
                               !isStopWord(concatenatedReading) {
                                pairs.append((word: fullWord, katakanaReading: concatenatedReading))
                            }
                        }
                    }
                }
            }
        }
    }

    private static func trimLeadingProlongedMarks(_ text: String) -> String {
        var index = text.startIndex
        while index < text.endIndex && text[index] == "ー" {
            index = text.index(after: index)
        }
        return index == text.startIndex ? text : String(text[index...])
    }

    private static func isWellFormedCompoundPart(_ part: String) -> Bool {
        guard !part.isEmpty else {
            return false
        }
        if hasConsecutiveProlongedMarks(part) || hasTripleRepeatedCharacter(part) {
            return false
        }
        if part.first == "ッ" || part.first == "ー" {
            return false
        }
        return countBodyKatakanaCharacters(in: part) >= 1
    }

    private static func isValidStandaloneKatakanaWord(
        _ word: String,
        configuration: DynamicKatakanaVocabularyConfiguration
    ) -> Bool {
        let count = word.count
        guard count >= configuration.minimumLength,
              count <= configuration.maximumLength else {
            return false
        }
        if word.first == "ー" || word.first == "ッ" {
            return false
        }
        // 3 文字の末尾促音（例：`グハッ`, `ハァッ` 等の感嘆詞・擬音）を除外
        if count == 3 && word.last == "ッ" {
            return false
        }
        if hasConsecutiveProlongedMarks(word) || hasTripleRepeatedCharacter(word) {
            return false
        }
        if countBodyKatakanaCharacters(in: word) < 2 {
            return false
        }
        if isStopWord(word) {
            return false
        }
        return true
    }

    private static func isValidCompoundKatakanaWord(
        _ word: String,
        configuration: DynamicKatakanaVocabularyConfiguration
    ) -> Bool {
        let count = word.count
        guard count >= configuration.minimumLength,
              count <= configuration.maximumLength else {
            return false
        }
        if hasConsecutiveProlongedMarks(word) || hasTripleRepeatedCharacter(word) {
            return false
        }
        if countBodyKatakanaCharacters(in: word) < 2 {
            return false
        }
        if isStopWord(word) {
            return false
        }
        return true
    }

    private static func hasConsecutiveProlongedMarks(_ text: String) -> Bool {
        var previousWasProlonged = false
        for character in text {
            if character == "ー" {
                if previousWasProlonged {
                    return true
                }
                previousWasProlonged = true
            } else {
                previousWasProlonged = false
            }
        }
        return false
    }

    private static func hasTripleRepeatedCharacter(_ text: String) -> Bool {
        var previous: Character?
        var runLength = 0
        for character in text {
            if character == previous {
                runLength += 1
                if runLength >= 3 {
                    return true
                }
            } else {
                previous = character
                runLength = 1
            }
        }
        return false
    }

    private static func countBodyKatakanaCharacters(in text: String) -> Int {
        var bodyCount = 0
        for scalar in text.unicodeScalars {
            if isBodyKatakanaScalar(scalar) {
                bodyCount += 1
            }
        }
        return bodyCount
    }

    private static func isBodyKatakanaScalar(_ scalar: UnicodeScalar) -> Bool {
        (0x30A1...0x30F6).contains(scalar.value)
    }

    private static func isSpanScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30A1...0x30F6).contains(v) || v == 0x30FC || v == 0x30FB
    }

    /// 誤爆防止用の静的ストップワード集合。
    /// - セリフ・会話文で強調カタカナ表記されがちな和語・代名詞・感動詞・副詞（後続の地の文での誤カタカナ化を防止）
    /// - 標準辞書に既登録かつ UI / ウィンドウタイトル等で頻出する汎用外来語（同音漢字語の上書きや不要な辞書汚染を防止）
    private static let stopWords: Set<String> = [
        // 代名詞・指示語・人称
        "ワタシ", "アタシ", "ワタクシ", "アナタ", "アンタ", "オマエ", "オマエタチ",
        "コイツ", "ソイツ", "アイツ", "ドイツ", "ミンナ", "ミナサン",
        "アソコ", "ドチラ", "コチラ", "ソチラ", "アチラ",
        "ナニカ", "ダレカ", "ドコカ", "イツカ", "ナンデ", "ナンデモ", "ナニモ",
        // セリフ強調和語・感動詞・副詞・接続表現
        "ホント", "ホントウ", "ヤバイ", "スゴイ", "チョット", "マサカ",
        "ヤハリ", "ヤッパ", "ヤッパリ", "タシカ", "タブン", "キット",
        "ゼッタイ", "モチロン", "ダカラ", "ソレデ", "ソレニ", "ソレデモ",
        "シカシ", "ケレド", "ケレドモ", "ダケド", "ナラバ", "ツマリ",
        "サラニ", "バカリ", "クライ", "グライ", "トコロ", "コトバ",
        "ヤメテ", "ヤメロ", "マッテ", "チガウ", "ワカル", "ワカラナイ",
        "シラナイ", "シカタ", "ショウガナイ", "アリガトウ", "アリガト",
        "ゴメン", "ゴメンナサイ", "スミマセン", "スイマセン",
        "オハヨウ", "コンニチハ", "コンバンハ", "サヨウナラ", "オヤスミ",
        "イラッシャイ", "オネガイ", "ドウゾ", "ドウモ", "ドウシテ",
        "イツモ", "キョウ", "アシタ", "キノウ", "チクショウ", "バカタレ",
        "ウザイ", "キモイ", "カワイイ", "カッコイイ", "オモシロイ", "ツマラナイ",
        "ウレシイ", "カナシイ", "コワイ", "イタイ", "アツイ", "サムイ",
        "ハヤイ", "オソイ", "オオキイ", "チイサイ", "ナガイ", "ミジカイ",
        "タカイ", "ヒクイ", "ワルイ", "イイネ", "オッケ", "オッケー",
        // 既存辞書既登録の超汎用 UI・タイトル・一般外来語
        "ページ", "メニュー", "ホーム", "ウィンドウ", "ログイン", "サインイン",
        "クリック", "コピー", "ペースト", "キャンセル", "エラー", "テスト",
        "サンプル", "ガイド", "ヘルプ", "ノート", "ニュース", "ブログ",
        "サイト", "アプリ", "スマホ", "パソコン", "メール", "チャット",
        "ファイル", "フォルダ", "データ", "リスト", "リンク", "ボタン",
        "コード", "ゲーム", "アニメ", "テレビ", "ラジオ", "ビデオ",
        "カメラ", "ホテル", "カード", "サイズ", "タイプ", "レベル",
        "テーマ", "カラー", "モデル", "クラス", "ルール", "ツール",
        "チーム", "メンバー", "ユーザー", "ユーザ", "システム", "サービス",
        "プラン", "コース", "ポイント", "ランク", "スコア", "タイム",
        "スタート", "ストップ", "クリア", "リセット", "チェック", "セット",
        "カット", "アップ", "ダウン", "アウト", "トップ", "ボトム",
        "サイド", "センター", "フロント", "バック", "メイン", "タイトル",
        "コメント", "テキスト", "メッセージ", "アドレス", "アカウント",
        "パスワード", "プロフィール", "チャンネル", "グループ", "イベント",
        "プロジェクト", "レポート", "ドキュメント", "スケジュール", "カレンダー",
        "バージョン", "アップデート", "ダウンロード", "インストール", "ブラウザ",
        "サーバー", "サーバ", "ネットワーク", "インターネット", "オンライン",
        "オフライン", "デジタル", "メディア", "コンテンツ", "デザイン",
        "イメージ", "スタイル", "パターン", "バランス",
        "チャンス", "トラブル", "リスク", "コスト", "メリット", "デメリット",
        "ベース", "ケース", "スペース", "ステップ", "ステージ",
    ]
}
