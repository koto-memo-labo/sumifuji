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

    /// 1 文あたりの文脈照合を O(1) 事前棄却で高速化するための揮発性インデックス。
    /// メソッドローカルの一時処理のみで使用し、キャッシュやディスク保存は一切行わない。
    internal struct PreparedContextSource: Sendable {
        let source: ContextSource
        /// 隣接 2 `UnicodeScalar` ペアのビットパック集合（`.literal` 一致の必要条件チェック用）。
        let scalarBigrams: Set<UInt64>
        /// ソース内に 1 文字以上の内容語スカラ（漢字・カタカナ・英字）が含まれるか。
        let hasContentCharacters: Bool

        init(source: ContextSource) {
            self.source = source
            var bigrams = Set<UInt64>()
            var hasContent = false
            var previousValue: UInt32?
            for scalar in source.text.unicodeScalars {
                let value = scalar.value
                if ContextLexicalScorer.isContentScalar(scalar) {
                    hasContent = true
                }
                if let prev = previousValue {
                    bigrams.insert((UInt64(prev) << 32) | UInt64(value))
                }
                previousValue = value
            }
            self.scalarBigrams = bigrams
            self.hasContentCharacters = hasContent
        }

        /// `term` がソースに `.literal` 部分一致し得るかを先頭・末尾 2-gram で O(1) 判定する。
        /// 2 スカラ未満の語は常に `true` を返し、後続の厳密照合へ委譲する。
        func mayContain(_ term: String) -> Bool {
            let scalars = term.unicodeScalars
            guard let first = scalars.first else {
                return false
            }
            let secondIndex = scalars.index(after: scalars.startIndex)
            guard secondIndex < scalars.endIndex else {
                return true
            }
            let second = scalars[secondIndex]
            let headBigram = (UInt64(first.value) << 32) | UInt64(second.value)
            guard scalarBigrams.contains(headBigram) else {
                return false
            }
            let thirdIndex = scalars.index(after: secondIndex)
            if thirdIndex < scalars.endIndex {
                let lastIndex = scalars.index(before: scalars.endIndex)
                let beforeLastIndex = scalars.index(before: lastIndex)
                let tailBigram = (UInt64(scalars[beforeLastIndex].value) << 32) | UInt64(scalars[lastIndex].value)
                guard scalarBigrams.contains(tailBigram) else {
                    return false
                }
            }
            return true
        }
    }

    /// 候補・元表記の文字種構成サマリー（混ぜ書き・ひらがな崩れ判定用）。
    internal struct ScriptProfile: Equatable, Sendable {
        /// 漢字（`々` 含む）・カタカナ（長音含む）・英字の総スカラ数。
        let contentCharCount: Int
        /// ひらがなの総スカラ数。
        let hiraganaCharCount: Int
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
        /// 全文一致が近傍（直近／直後 `nearFullTextDistanceThreshold` 文字以内）またはタイトル（`uniform`）で成立したか。
        let matchedFullTextWithinNearDistance: Bool
        /// 全文一致が文脈ソース全体で 2 回以上成立したか（複数ソース一致または同一ソース内複数出現）。
        let matchedFullTextMultipleOccurrences: Bool

        init(
            boost: Double,
            matchedFullText: Bool,
            matchedPartialCharacters: Int,
            totalPartialCharacters: Int,
            matchedFullTextWithinNearDistance: Bool = false,
            matchedFullTextMultipleOccurrences: Bool = false
        ) {
            self.boost = boost
            self.matchedFullText = matchedFullText
            self.matchedPartialCharacters = matchedPartialCharacters
            self.totalPartialCharacters = totalPartialCharacters
            self.matchedFullTextWithinNearDistance = matchedFullTextWithinNearDistance
            self.matchedFullTextMultipleOccurrences = matchedFullTextMultipleOccurrences
        }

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

    func prepareContextSources(
        from context: InputContext,
        includeHistoryFallback: Bool = true
    ) -> [PreparedContextSource] {
        buildContextSources(from: context, includeHistoryFallback: includeHistoryFallback)
            .map(PreparedContextSource.init(source:))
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
        allowPartialMatch: Bool,
        checkTruncatedKanjiHiraganaBoundary: Bool = false,
        checkTwoCharKanjiCompoundBoundary: Bool = false,
        nearFullTextDistanceThreshold: Int = ContextRerankingConfiguration.defaultMaxPrecedingScanLength
    ) -> BoostEvaluation {
        let prepared = sources.map(PreparedContextSource.init(source:))
        return evaluateBoost(
            for: text,
            preparedSources: prepared,
            fixedAlphanumericTerms: fixedAlphanumericTerms,
            partialTokens: partialTokens,
            allowPartialMatch: allowPartialMatch,
            checkTruncatedKanjiHiraganaBoundary: checkTruncatedKanjiHiraganaBoundary,
            checkTwoCharKanjiCompoundBoundary: checkTwoCharKanjiCompoundBoundary,
            nearFullTextDistanceThreshold: nearFullTextDistanceThreshold
        )
    }

    func evaluateBoost(
        for text: String,
        preparedSources: [PreparedContextSource],
        fixedAlphanumericTerms: Set<String>,
        partialTokens: [String],
        allowPartialMatch: Bool,
        checkTruncatedKanjiHiraganaBoundary: Bool = false,
        checkTwoCharKanjiCompoundBoundary: Bool = false,
        nearFullTextDistanceThreshold: Int = ContextRerankingConfiguration.defaultMaxPrecedingScanLength
    ) -> BoostEvaluation {
        let totalPartialCharacters = allowPartialMatch
            ? partialTokens.reduce(0) { $0 + $1.count }
            : 0
        guard !text.isEmpty, configuration.maxBoost > 0, !preparedSources.isEmpty else {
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
        var matchedFullTextSourceCount = 0
        var matchedFullTextWithinNearDistance = false
        var matchedFullTextMultipleOccurrences = false
        var matchedTokens = Set<String>()

        for prepared in preparedSources {
            if canMatchFullText,
               let fullMatch = findFullTextMatch(
                   of: text,
                   in: prepared,
                   checkTruncatedKanjiHiraganaBoundary: checkTruncatedKanjiHiraganaBoundary,
                   checkTwoCharKanjiCompoundBoundary: checkTwoCharKanjiCompoundBoundary,
                   nearDistanceThreshold: nearFullTextDistanceThreshold
               ) {
                totalBoost += prepared.source.weight * fullMatch.proximityFactor
                matchedFullText = true
                matchedFullTextSourceCount += 1
                if fullMatch.isWithinNearDistance {
                    matchedFullTextWithinNearDistance = true
                }
                if fullMatch.hasMultipleOccurrences || matchedFullTextSourceCount >= 2 {
                    matchedFullTextMultipleOccurrences = true
                }
                continue
            }

            guard allowPartialMatch, !partialTokens.isEmpty else {
                continue
            }

            var weightedMatchedCharacters = 0.0
            for token in partialTokens {
                if let proximityFactor = findProximityFactor(
                    of: token,
                    in: prepared,
                    checkTruncatedKanjiHiraganaBoundary: false,
                    checkTwoCharKanjiCompoundBoundary: checkTwoCharKanjiCompoundBoundary
                ) {
                    weightedMatchedCharacters += Double(token.count) * proximityFactor
                    matchedTokens.insert(token)
                }
            }

            if weightedMatchedCharacters > 0 {
                let denominator = weightedMatchedCharacters + configuration.partialMatchSaturationLength
                let saturationFactor = denominator > 0
                    ? (weightedMatchedCharacters / denominator)
                    : 0.0
                totalBoost += prepared.source.weight * configuration.partialMatchDiscount * saturationFactor
            }
        }

        let matchedPartialCharacters = matchedTokens.reduce(0) { $0 + $1.count }
        return BoostEvaluation(
            boost: min(totalBoost, configuration.maxBoost),
            matchedFullText: matchedFullText,
            matchedPartialCharacters: matchedPartialCharacters,
            totalPartialCharacters: totalPartialCharacters,
            matchedFullTextWithinNearDistance: matchedFullTextWithinNearDistance,
            matchedFullTextMultipleOccurrences: matchedFullTextMultipleOccurrences
        )
    }

    func computeBoost(
        for candidate: ConversionCandidate,
        preparedSources: [PreparedContextSource],
        fixedAlphanumericTerms: Set<String>,
        partialTokens: [String],
        allowPartialMatch: Bool
    ) -> Double {
        evaluateBoost(
            for: candidate.text,
            preparedSources: preparedSources,
            fixedAlphanumericTerms: fixedAlphanumericTerms,
            partialTokens: partialTokens,
            allowPartialMatch: allowPartialMatch
        ).boost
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

    private struct FullTextMatchDetail {
        let proximityFactor: Double
        let isWithinNearDistance: Bool
        let hasMultipleOccurrences: Bool
    }

    private func findFullTextMatch(
        of term: String,
        in prepared: PreparedContextSource,
        checkTruncatedKanjiHiraganaBoundary: Bool,
        checkTwoCharKanjiCompoundBoundary: Bool,
        nearDistanceThreshold: Int
    ) -> FullTextMatchDetail? {
        let source = prepared.source
        guard !term.isEmpty, !source.text.isEmpty, prepared.mayContain(term) else {
            return nil
        }

        let needsLeadingAsciiBoundary = term.unicodeScalars.first.map(Self.isAsciiAlphanumeric) ?? false
        let needsTrailingAsciiBoundary = term.unicodeScalars.last.map(Self.isAsciiAlphanumeric) ?? false
        let needsShortKatakanaBoundary = Self.isShortKatakanaTerm(term)
        let needsTruncatedStemBoundary = checkTruncatedKanjiHiraganaBoundary
            && Self.isMixedKanjiHiraganaEndingWithKanji(term)
        let needsTwoCharKanjiCompoundBoundary = checkTwoCharKanjiCompoundBoundary
            && Self.isTwoCharKanjiTerm(term)

        let searchBackwards = (source.proximity == .preferEnd)
        let options: String.CompareOptions = searchBackwards ? [.literal, .backwards] : .literal

        var searchRange = source.text.startIndex..<source.text.endIndex
        var firstMatchRange: Range<String.Index>?
        var hasMultipleOccurrences = false

        while searchRange.lowerBound < searchRange.upperBound {
            guard let matchRange = source.text.range(of: term, options: options, range: searchRange) else {
                break
            }

            let asciiOK = satisfiesAsciiBoundaries(
                matchRange,
                in: source.text,
                needsLeading: needsLeadingAsciiBoundary,
                needsTrailing: needsTrailingAsciiBoundary
            )
            let katakanaOK = !needsShortKatakanaBoundary
                || satisfiesKatakanaBoundaries(matchRange, in: source.text)
            let stemBoundaryOK = !needsTruncatedStemBoundary
                || satisfiesNonHiraganaFollowingBoundary(matchRange, in: source.text)
            let kanjiCompoundOK = !needsTwoCharKanjiCompoundBoundary
                || satisfiesTwoCharKanjiCompoundBoundary(matchRange, in: source.text)

            if asciiOK && katakanaOK && stemBoundaryOK && kanjiCompoundOK {
                if firstMatchRange == nil {
                    firstMatchRange = matchRange
                } else {
                    hasMultipleOccurrences = true
                    break
                }
            }

            if searchBackwards {
                let nextUpper = (firstMatchRange == matchRange)
                    ? matchRange.lowerBound
                    : (matchRange.upperBound > source.text.startIndex
                        ? source.text.index(before: matchRange.upperBound)
                        : source.text.startIndex)
                if nextUpper <= source.text.startIndex {
                    break
                }
                searchRange = source.text.startIndex..<nextUpper
            } else {
                let nextLower = (firstMatchRange == matchRange)
                    ? matchRange.upperBound
                    : (matchRange.lowerBound < source.text.endIndex
                        ? source.text.index(after: matchRange.lowerBound)
                        : source.text.endIndex)
                if nextLower >= source.text.endIndex {
                    break
                }
                searchRange = nextLower..<source.text.endIndex
            }
        }

        guard let matchedRange = firstMatchRange else {
            return nil
        }

        return FullTextMatchDetail(
            proximityFactor: proximityFactor(for: matchedRange, in: source),
            isWithinNearDistance: isWithinNearDistance(
                matchedRange,
                in: source,
                threshold: max(0, nearDistanceThreshold)
            ),
            hasMultipleOccurrences: hasMultipleOccurrences
        )
    }

    private func findProximityFactor(
        of term: String,
        in prepared: PreparedContextSource,
        checkTruncatedKanjiHiraganaBoundary: Bool,
        checkTwoCharKanjiCompoundBoundary: Bool = false
    ) -> Double? {
        let source = prepared.source
        guard !term.isEmpty, !source.text.isEmpty, prepared.mayContain(term) else {
            return nil
        }

        let needsLeadingAsciiBoundary = term.unicodeScalars.first.map(Self.isAsciiAlphanumeric) ?? false
        let needsTrailingAsciiBoundary = term.unicodeScalars.last.map(Self.isAsciiAlphanumeric) ?? false
        let needsShortKatakanaBoundary = Self.isShortKatakanaTerm(term)
        let needsTruncatedStemBoundary = checkTruncatedKanjiHiraganaBoundary
            && Self.isMixedKanjiHiraganaEndingWithKanji(term)
        let needsTwoCharKanjiCompoundBoundary = checkTwoCharKanjiCompoundBoundary
            && Self.isTwoCharKanjiTerm(term)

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
            let stemBoundaryOK = !needsTruncatedStemBoundary
                || satisfiesNonHiraganaFollowingBoundary(matchRange, in: source.text)
            let kanjiCompoundOK = !needsTwoCharKanjiCompoundBoundary
                || satisfiesTwoCharKanjiCompoundBoundary(matchRange, in: source.text)

            if asciiOK && katakanaOK && stemBoundaryOK && kanjiCompoundOK {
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

    /// 2 文字の漢字語（`々` 含む）かを判定する。
    internal static func isTwoCharKanjiTerm(_ term: String) -> Bool {
        var count = 0
        var hasKanji = false
        for scalar in term.unicodeScalars {
            count += 1
            if count > 2 {
                return false
            }
            if isKanji(scalar) {
                hasKanji = true
            } else if !isKanjiIterationMark(scalar) {
                return false
            }
        }
        return count == 2 && hasKanji
    }

    /// 2 文字漢字のマッチが 3 文字以上の漢字複合語・熟語の途中部分文字列に過ぎないかを検証する。
    /// - 直前が漢字（`[漢][AB]` の中間・末尾サブストリング、例: `国立大学` の `立大`・`大学`）は却下。
    /// - 直後が 2 文字以上連続する漢字（`[AB][漢][漢]` の 4 文字以上複合語先頭、例: `国立大学` の `国立`・`仕様設計` の `仕様`）も却下。
    /// - 固有名詞＋1 文字接尾漢字（例: `霞野市`・`汐見駅` のように直前が非漢字かつ直後 1 文字のみ漢字）は許可。
    private func satisfiesTwoCharKanjiCompoundBoundary(
        _ range: Range<String.Index>,
        in text: String
    ) -> Bool {
        if range.lowerBound > text.startIndex {
            let previousIndex = text.index(before: range.lowerBound)
            if let prevScalar = text[previousIndex].unicodeScalars.last,
               Self.isKanji(prevScalar) || Self.isKanjiIterationMark(prevScalar) {
                return false
            }
        }

        if range.upperBound < text.endIndex,
           let nextScalar = text[range.upperBound].unicodeScalars.first,
           Self.isKanji(nextScalar) || Self.isKanjiIterationMark(nextScalar) {
            let afterNextIndex = text.index(after: range.upperBound)
            if afterNextIndex < text.endIndex,
               let next2Scalar = text[afterNextIndex].unicodeScalars.first,
               Self.isKanji(next2Scalar) || Self.isKanjiIterationMark(next2Scalar) {
                return false
            }
        }

        return true
    }

    /// マッチ位置がカーソル近傍（`threshold` 文字以内）またはタイトル（`uniform`）であるかを判定する。
    private func isWithinNearDistance(
        _ range: Range<String.Index>,
        in source: ContextSource,
        threshold: Int
    ) -> Bool {
        switch source.proximity {
        case .uniform:
            return true
        case .preferEnd:
            var distance = 0
            var idx = range.upperBound
            while idx < source.text.endIndex {
                distance += 1
                if distance > threshold {
                    return false
                }
                idx = source.text.index(after: idx)
            }
            return true
        case .preferStart:
            var distance = 0
            var idx = source.text.startIndex
            while idx < range.lowerBound {
                distance += 1
                if distance > threshold {
                    return false
                }
                idx = source.text.index(after: idx)
            }
            return true
        }
    }

    /// 漢字とひらがなが混在し、かつ末尾が漢字で終わる語（例: `"繰り返"` のような送り仮名欠落語幹）かを判定する。
    private static func isMixedKanjiHiraganaEndingWithKanji(_ term: String) -> Bool {
        guard let lastScalar = term.unicodeScalars.last, isKanji(lastScalar) else {
            return false
        }
        var hasHiragana = false
        for scalar in term.unicodeScalars {
            if isHiragana(scalar) {
                hasHiragana = true
                break
            }
        }
        return hasHiragana
    }

    /// マッチ直後がひらがな（活用語尾・送り仮名続き）でないことを検証する。
    private func satisfiesNonHiraganaFollowingBoundary(
        _ range: Range<String.Index>,
        in text: String
    ) -> Bool {
        guard range.upperBound < text.endIndex else {
            return true
        }
        guard let nextScalar = text[range.upperBound].unicodeScalars.first else {
            return true
        }
        return !Self.isHiragana(nextScalar)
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

    // MARK: - 文字種プロファイル・末尾ひらがな抽出ヘルパー

    internal static func scriptProfile(of text: String) -> ScriptProfile {
        var contentCount = 0
        var hiraganaCount = 0
        for scalar in text.unicodeScalars {
            if isContentScalar(scalar)
                || isKanjiIterationMark(scalar)
                || isProlongedSoundMark(scalar) {
                contentCount += 1
            } else if isHiragana(scalar) {
                hiraganaCount += 1
            }
        }
        return ScriptProfile(
            contentCharCount: contentCount,
            hiraganaCharCount: hiraganaCount
        )
    }

    internal static func trailingHiraganaSuffix(of text: String) -> String {
        var splitIndex = text.endIndex
        while splitIndex > text.startIndex {
            let prevIndex = text.index(before: splitIndex)
            if isHiraganaCharacter(text[prevIndex]) {
                splitIndex = prevIndex
            } else {
                break
            }
        }
        if splitIndex == text.endIndex {
            return ""
        }
        return String(text[splitIndex...])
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
