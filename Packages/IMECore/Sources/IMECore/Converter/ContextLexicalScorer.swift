import Foundation

/// 文脈照合・ブースト計算の共通エンジン（`ContextRerankingConverter` と `AutoRerankingClausePostProcessor` で共用）。
/// 取得文脈はメモリ上の一時処理のみで使用し、キャッシュ・ディスク保存・ログ出力は一切行わない。
internal struct ContextLexicalScorer: Sendable {
    internal enum ProximityDirection: Sendable {
        /// カーソル直前テキスト・確定履歴など、末尾（直近）ほど高く評価する。
        case preferEnd
        /// カーソル直後テキストなど、先頭（カーソル近傍）ほど高く評価する。
        case preferStart
        /// ウィンドウタイトルなど、出現位置によらず一律で評価する。
        case uniform
    }

    internal struct ContextSource: Sendable {
        let text: String
        let weight: Double
        let proximity: ProximityDirection
    }

    /// 1 候補に対する文脈ブースト評価の詳細結果。
    internal struct BoostEvaluation: Equatable, Sendable {
        /// `maxBoost` キャップ適用後の文脈ブースト値。
        let boost: Double
        /// いずれかの文脈ソースで候補全文が完全一致したか。
        let matchedFullText: Bool
        /// 部分一致で文脈に一致した固有内容語トークンの総文字数。
        let matchedPartialCharacters: Int
        /// 部分一致の評価対象となった固有内容語トークンの総文字数。
        let totalPartialCharacters: Int

        /// 内容語カバー率（全文一致時は `1.0`、部分一致対象が空のときは `0.0`）。
        var contentTokenCoverage: Double {
            if matchedFullText {
                return 1.0
            }
            guard totalPartialCharacters > 0 else {
                return 0.0
            }
            return Double(matchedPartialCharacters) / Double(totalPartialCharacters)
        }
    }

    private enum TokenScript {
        case kanji
        case katakana
        case alphanumeric
    }

    /// 英語の一般的な短機能語（ノイズブースト抑止用）。
    private static let asciiStopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "do",
        "for", "from", "if", "in", "is", "it", "no", "not",
        "of", "on", "or", "so", "the", "to", "up", "us", "we",
    ]

    let configuration: ContextRerankingConfiguration

    init(configuration: ContextRerankingConfiguration) {
        self.configuration = configuration
    }

    // MARK: - 文脈ソース構築

    func buildContextSources(
        from context: InputContext,
        includeHistoryFallback: Bool = true
    ) -> [ContextSource] {
        guard !context.isSecureField else {
            return []
        }

        var sources: [ContextSource] = []
        sources.reserveCapacity(3)

        if !(context.isHistoryFallback && !includeHistoryFallback),
           let preceding = ContextTextExtractor.trimPreceding(
               context.precedingText,
               maxLength: configuration.maxPrecedingScanLength
           ) {
            let weight = context.isHistoryFallback
                ? configuration.historyFallbackWeight
                : configuration.precedingTextWeight
            if weight > 0 {
                sources.append(
                    ContextSource(text: preceding, weight: weight, proximity: .preferEnd)
                )
            }
        }

        if (!context.isHistoryFallback || context.hasSessionFollowingContext),
           let following = ContextTextExtractor.trimFollowing(
               context.followingText,
               maxLength: configuration.maxFollowingScanLength
           ),
           configuration.followingTextWeight > 0 {
            sources.append(
                ContextSource(
                    text: following,
                    weight: configuration.followingTextWeight,
                    proximity: .preferStart
                )
            )
        }

        if let windowTitle = ContextTextExtractor.trimWindowTitle(
            context.windowTitle,
            maxLength: configuration.maxWindowTitleScanLength
        ),
           configuration.windowTitleWeight > 0 {
            sources.append(
                ContextSource(
                    text: windowTitle,
                    weight: configuration.windowTitleWeight,
                    proximity: .uniform
                )
            )
        }

        return sources
    }

    // MARK: - スコア計算

    /// 実質的な比較対象候補（非フォールバックかつ内容語トークンを1個以上持つ候補）が 2 件以上ある場合、
    /// 全実質候補の積集合となる共通トークン集合を返す。
    func computeSharedContentTokens(
        candidateTokens: [[String]],
        isNonPrimaryFallbackFlags: [Bool]
    ) -> Set<String> {
        var intersection: Set<String>?
        var substantiveCount = 0

        for (tokens, isNonPrimaryFallback) in zip(candidateTokens, isNonPrimaryFallbackFlags) {
            guard !isNonPrimaryFallback, !tokens.isEmpty else {
                continue
            }
            substantiveCount += 1
            let tokenSet = Set(tokens)
            if let current = intersection {
                intersection = current.intersection(tokenSet)
                if intersection?.isEmpty == true {
                    return []
                }
            } else {
                intersection = tokenSet
            }
        }

        guard substantiveCount >= 2, let result = intersection else {
            return []
        }
        return result
    }

    func evaluateBoost(
        for text: String,
        sources: [ContextSource],
        fixedAlphanumericTerms: Set<String>,
        partialTokens: [String],
        allowPartialMatch: Bool
    ) -> BoostEvaluation {
        let totalPartialCharacters = allowPartialMatch
            ? partialTokens.reduce(0) { $0 + $1.count }
            : 0
        guard !text.isEmpty, configuration.maxBoost > 0, !sources.isEmpty else {
            return BoostEvaluation(
                boost: 0,
                matchedFullText: false,
                matchedPartialCharacters: 0,
                totalPartialCharacters: totalPartialCharacters
            )
        }

        let canMatchFullText = !fixedAlphanumericTerms.contains(text) && isEligibleTerm(text)
        var totalBoost = 0.0
        var matchedFullText = false
        var matchedTokens = Set<String>()

        for source in sources {
            if canMatchFullText, let proximityFactor = findProximityFactor(of: text, in: source) {
                totalBoost += source.weight * proximityFactor
                matchedFullText = true
                continue
            }

            guard allowPartialMatch, !partialTokens.isEmpty else {
                continue
            }

            var weightedMatchedCharacters = 0.0
            for token in partialTokens {
                if let proximityFactor = findProximityFactor(of: token, in: source) {
                    weightedMatchedCharacters += Double(token.count) * proximityFactor
                    matchedTokens.insert(token)
                }
            }

            if weightedMatchedCharacters > 0 {
                let denominator = weightedMatchedCharacters + configuration.partialMatchSaturationLength
                let saturationFactor = denominator > 0
                    ? (weightedMatchedCharacters / denominator)
                    : 0.0
                totalBoost += source.weight * configuration.partialMatchDiscount * saturationFactor
            }
        }

        let matchedPartialCharacters = matchedTokens.reduce(0) { $0 + $1.count }
        return BoostEvaluation(
            boost: min(totalBoost, configuration.maxBoost),
            matchedFullText: matchedFullText,
            matchedPartialCharacters: matchedPartialCharacters,
            totalPartialCharacters: totalPartialCharacters
        )
    }

    func computeBoost(
        for candidate: ConversionCandidate,
        sources: [ContextSource],
        fixedAlphanumericTerms: Set<String>,
        partialTokens: [String],
        allowPartialMatch: Bool
    ) -> Double {
        evaluateBoost(
            for: candidate.text,
            sources: sources,
            fixedAlphanumericTerms: fixedAlphanumericTerms,
            partialTokens: partialTokens,
            allowPartialMatch: allowPartialMatch
        ).boost
    }

    // MARK: - 適格語フィルタと内容語トークン抽出

    func isEligibleTerm(_ term: String) -> Bool {
        var meaningfulScalarCount = 0
        var hasContentScalar = false
        var allAsciiAlphanumeric = true

        for scalar in term.unicodeScalars {
            if Self.isLanguageScalar(scalar) {
                meaningfulScalarCount += 1
                if Self.isContentScalar(scalar) {
                    hasContentScalar = true
                }
                if !Self.isAsciiAlphanumeric(scalar) {
                    allAsciiAlphanumeric = false
                }
            } else {
                allAsciiAlphanumeric = false
            }
        }

        guard meaningfulScalarCount >= configuration.minimumTermLength, hasContentScalar else {
            return false
        }

        if allAsciiAlphanumeric && Self.asciiStopWords.contains(term.lowercased()) {
            return false
        }

        return true
    }

    func extractContentTokens(
        from text: String,
        excluding excludedTerms: Set<String>
    ) -> [String] {
        var tokens: [String] = []
        var seen = Set<String>()

        var currentScript: TokenScript?
        var currentScalars: [UnicodeScalar] = []
        var currentHasCoreScalar = false

        func flushCurrentToken() {
            defer {
                currentScript = nil
                currentScalars.removeAll(keepingCapacity: true)
                currentHasCoreScalar = false
            }
            guard currentHasCoreScalar, !currentScalars.isEmpty else {
                return
            }
            let token = String(String.UnicodeScalarView(currentScalars))
            guard token.count >= configuration.minimumTermLength,
                  !excludedTerms.contains(token),
                  !Self.isExcludedAsciiStopWord(token, script: currentScript),
                  seen.insert(token).inserted else {
                return
            }
            tokens.append(token)
        }

        for scalar in text.unicodeScalars {
            if let (script, isCore) = Self.classifyTokenScalar(scalar) {
                if currentScript == script {
                    currentScalars.append(scalar)
                    if isCore {
                        currentHasCoreScalar = true
                    }
                } else {
                    flushCurrentToken()
                    currentScript = script
                    currentScalars.append(scalar)
                    currentHasCoreScalar = isCore
                }
            } else {
                flushCurrentToken()
            }
        }
        flushCurrentToken()

        return tokens
    }

    // MARK: - 照合・近接係数・境界チェック

    private func findProximityFactor(of term: String, in source: ContextSource) -> Double? {
        guard !term.isEmpty, !source.text.isEmpty else {
            return nil
        }

        let needsLeadingAsciiBoundary = term.unicodeScalars.first.map(Self.isAsciiAlphanumeric) ?? false
        let needsTrailingAsciiBoundary = term.unicodeScalars.last.map(Self.isAsciiAlphanumeric) ?? false
        let needsShortKatakanaBoundary = Self.isShortKatakanaTerm(term)

        let searchBackwards = (source.proximity == .preferEnd)
        let options: String.CompareOptions = searchBackwards ? [.literal, .backwards] : .literal

        var searchRange = source.text.startIndex..<source.text.endIndex
        while searchRange.lowerBound < searchRange.upperBound {
            guard let matchRange = source.text.range(of: term, options: options, range: searchRange) else {
                return nil
            }

            let asciiOK = satisfiesAsciiBoundaries(
                matchRange,
                in: source.text,
                needsLeading: needsLeadingAsciiBoundary,
                needsTrailing: needsTrailingAsciiBoundary
            )
            let katakanaOK = !needsShortKatakanaBoundary
                || satisfiesKatakanaBoundaries(matchRange, in: source.text)

            if asciiOK && katakanaOK {
                return proximityFactor(for: matchRange, in: source)
            }

            if searchBackwards {
                if matchRange.upperBound == source.text.startIndex {
                    return nil
                }
                let nextUpper = source.text.index(before: matchRange.upperBound)
                searchRange = source.text.startIndex..<nextUpper
            } else {
                if matchRange.lowerBound == source.text.endIndex {
                    return nil
                }
                let nextLower = source.text.index(after: matchRange.lowerBound)
                searchRange = nextLower..<source.text.endIndex
            }
        }

        return nil
    }

    private static func isShortKatakanaTerm(_ term: String) -> Bool {
        guard term.count <= 2 else {
            return false
        }
        var hasKatakana = false
        for scalar in term.unicodeScalars {
            if isKatakana(scalar) {
                hasKatakana = true
            } else if !isProlongedSoundMark(scalar) {
                return false
            }
        }
        return hasKatakana
    }

    private func satisfiesKatakanaBoundaries(
        _ range: Range<String.Index>,
        in text: String
    ) -> Bool {
        if range.lowerBound > text.startIndex {
            let previousIndex = text.index(before: range.lowerBound)
            if let scalar = text[previousIndex].unicodeScalars.last,
               Self.isKatakana(scalar) || Self.isProlongedSoundMark(scalar) {
                return false
            }
        }

        if range.upperBound < text.endIndex {
            if let scalar = text[range.upperBound].unicodeScalars.first,
               Self.isKatakana(scalar) || Self.isProlongedSoundMark(scalar) {
                return false
            }
        }

        return true
    }

    private func satisfiesAsciiBoundaries(
        _ range: Range<String.Index>,
        in text: String,
        needsLeading: Bool,
        needsTrailing: Bool
    ) -> Bool {
        if needsLeading, range.lowerBound > text.startIndex {
            let previousIndex = text.index(before: range.lowerBound)
            if let scalar = text[previousIndex].unicodeScalars.last, Self.isAsciiAlphanumeric(scalar) {
                return false
            }
        }

        if needsTrailing, range.upperBound < text.endIndex {
            if let scalar = text[range.upperBound].unicodeScalars.first, Self.isAsciiAlphanumeric(scalar) {
                return false
            }
        }

        return true
    }

    private func proximityFactor(
        for range: Range<String.Index>,
        in source: ContextSource
    ) -> Double {
        let floor = configuration.proximityFloorRatio
        let totalUTF8Count = max(1, source.text.utf8.count)

        switch source.proximity {
        case .uniform:
            return 1.0
        case .preferEnd:
            let endOffset = source.text.utf8.distance(from: source.text.startIndex, to: range.upperBound)
            let ratio = min(max(Double(endOffset) / Double(totalUTF8Count), 0.0), 1.0)
            return floor + (1.0 - floor) * ratio
        case .preferStart:
            let startOffset = source.text.utf8.distance(from: source.text.startIndex, to: range.lowerBound)
            let ratio = min(max(1.0 - (Double(startOffset) / Double(totalUTF8Count)), 0.0), 1.0)
            return floor + (1.0 - floor) * ratio
        }
    }

    private static func isExcludedAsciiStopWord(_ token: String, script: TokenScript?) -> Bool {
        guard script == .alphanumeric else {
            return false
        }
        return asciiStopWords.contains(token.lowercased())
    }

    private static func classifyTokenScalar(_ scalar: UnicodeScalar) -> (TokenScript, Bool)? {
        if isKanji(scalar) {
            return (.kanji, true)
        }
        if isKanjiIterationMark(scalar) {
            return (.kanji, false)
        }
        if isKatakana(scalar) {
            return (.katakana, true)
        }
        if isProlongedSoundMark(scalar) {
            return (.katakana, false)
        }
        if isAsciiLetter(scalar) || isFullWidthLetter(scalar) {
            return (.alphanumeric, true)
        }
        if isAsciiDigit(scalar) || isFullWidthDigit(scalar) {
            return (.alphanumeric, false)
        }
        return nil
    }

    // MARK: - Unicode スカラ判定ヘルパー

    internal static func isLanguageScalar(_ scalar: UnicodeScalar) -> Bool {
        isKanji(scalar)
            || isKanjiIterationMark(scalar)
            || isKatakana(scalar)
            || isProlongedSoundMark(scalar)
            || isHiragana(scalar)
            || isAsciiAlphanumeric(scalar)
            || isFullWidthAlphanumeric(scalar)
    }

    internal static func isContentScalar(_ scalar: UnicodeScalar) -> Bool {
        isKanji(scalar)
            || isKatakana(scalar)
            || isAsciiLetter(scalar)
            || isFullWidthLetter(scalar)
    }

    internal static func isKanji(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2EBEF).contains(v)
    }

    internal static func isKanjiIterationMark(_ scalar: UnicodeScalar) -> Bool {
        scalar.value == 0x3005
    }

    internal static func isKatakana(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30A1...0x30FA).contains(v)
            || (0x31F0...0x31FF).contains(v)
            || (0xFF66...0xFF9F).contains(v)
    }

    internal static func isProlongedSoundMark(_ scalar: UnicodeScalar) -> Bool {
        scalar.value == 0x30FC || scalar.value == 0xFF70
    }

    internal static func isHiragana(_ scalar: UnicodeScalar) -> Bool {
        (0x3041...0x3096).contains(scalar.value)
    }

    internal static func isHiraganaCharacter(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first else {
            return false
        }
        return character.unicodeScalars.allSatisfy { isHiragana($0) || $0.value == 0x309D || $0.value == 0x309E }
            && isHiragana(first)
    }

    internal static func isAsciiLetter(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
    }

    internal static func isAsciiDigit(_ scalar: UnicodeScalar) -> Bool {
        (0x0030...0x0039).contains(scalar.value)
    }

    internal static func isAsciiAlphanumeric(_ scalar: UnicodeScalar) -> Bool {
        isAsciiLetter(scalar) || isAsciiDigit(scalar)
    }

    internal static func isFullWidthLetter(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0xFF21...0xFF3A).contains(v) || (0xFF41...0xFF5A).contains(v)
    }

    internal static func isFullWidthDigit(_ scalar: UnicodeScalar) -> Bool {
        (0xFF10...0xFF19).contains(scalar.value)
    }

    internal static func isFullWidthAlphanumeric(_ scalar: UnicodeScalar) -> Bool {
        isFullWidthLetter(scalar) || isFullWidthDigit(scalar)
    }
}
