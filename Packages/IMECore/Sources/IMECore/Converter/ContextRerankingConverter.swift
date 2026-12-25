import Foundation

/// 軽量文脈リランカーの重み・上限キャップ・フィルタ条件を定義する設定値。
public struct ContextRerankingConfiguration: Equatable, Hashable, Sendable {
    /// カーソル直前テキスト（Accessibility 取得）に一致した際の基準重み。
    public let precedingTextWeight: Double
    /// カーソル直後テキスト（Accessibility 取得）に一致した際の基準重み。
    public let followingTextWeight: Double
    /// ウィンドウタイトルに一致した際の基準重み。
    public let windowTitleWeight: Double
    /// 確定履歴バッファ（フォールバック文脈）に一致した際の基準重み。
    public let historyFallbackWeight: Double
    /// ベース変換器の元順位 1 ランクあたりの減点幅。
    public let rankPenaltyStep: Double
    /// 全文脈ソース合算後の最大ブースト量（ベース変換器の大きな順位差を壊さないための上限）。
    public let maxBoost: Double
    /// 候補全体ではなく抽出した内容語トークンのみ一致した際の割引率。
    public let partialMatchDiscount: Double
    /// 部分一致の有理飽和式 `M / (M + K)` における固定基準文字数 `K`（文長非依存スケール）。
    public let partialMatchSaturationLength: Double
    /// カーソルから最も遠い位置で一致した際の近接係数下限（0.0〜1.0）。
    public let proximityFloorRatio: Double
    /// 文脈照合の対象とする語の最小文字数。
    public let minimumTermLength: Int
    /// リランカー側で走査する直前テキスト（および履歴）の防御的最大文字数。
    public let maxPrecedingScanLength: Int
    /// リランカー側で走査する直後テキストの防御的最大文字数。
    public let maxFollowingScanLength: Int
    /// リランカー側で走査するウィンドウタイトルの防御的最大文字数。
    public let maxWindowTitleScanLength: Int

    /// デフォルト設定（カーソル直前 > カーソル直後 > ウィンドウタイトル > 確定履歴バッファ）。
    public static let `default` = ContextRerankingConfiguration()

    public init(
        precedingTextWeight: Double = 3.4,
        followingTextWeight: Double = 2.6,
        windowTitleWeight: Double = 2.2,
        historyFallbackWeight: Double = 1.6,
        rankPenaltyStep: Double = 1.0,
        maxBoost: Double = 3.6,
        partialMatchDiscount: Double = 0.85,
        proximityFloorRatio: Double = 0.90,
        minimumTermLength: Int = 2,
        maxPrecedingScanLength: Int = ContextTextExtractor.defaultMaxPrecedingLength,
        maxFollowingScanLength: Int = ContextTextExtractor.defaultMaxFollowingLength,
        maxWindowTitleScanLength: Int = ContextTextExtractor.defaultMaxWindowTitleLength,
        partialMatchSaturationLength: Double = 2.5
    ) {
        self.precedingTextWeight = max(0, precedingTextWeight)
        self.followingTextWeight = max(0, followingTextWeight)
        self.windowTitleWeight = max(0, windowTitleWeight)
        self.historyFallbackWeight = max(0, historyFallbackWeight)
        self.rankPenaltyStep = max(0, rankPenaltyStep)
        self.maxBoost = max(0, maxBoost)
        self.partialMatchDiscount = min(max(0, partialMatchDiscount), 1.0)
        self.partialMatchSaturationLength = max(0, partialMatchSaturationLength)
        self.proximityFloorRatio = min(max(0, proximityFloorRatio), 1.0)
        self.minimumTermLength = max(1, minimumTermLength)
        self.maxPrecedingScanLength = max(0, maxPrecedingScanLength)
        self.maxFollowingScanLength = max(0, maxFollowingScanLength)
        self.maxWindowTitleScanLength = max(0, maxWindowTitleScanLength)
    }
}

/// 任意の `ContextAwareConverter` をラップし、`InputContext` に基づく軽量リランキングを行うデコレータ。
/// - 機密入力欄（`InputContext.isSecureField == true`）では文脈解析を完全にスキップする。
/// - 取得文脈はメモリ上の一時処理のみで使用し、キャッシュ・ディスク保存・ログ出力は一切行わない。
/// - 同スコア時はベース変換器の元の順序を維持する安定ソートを行う。
public struct ContextRerankingConverter: ClauseAwareConverter, Sendable {
    private let base: any ContextAwareConverter
    public let configuration: ContextRerankingConfiguration
    private let clausePostProcessor: any ClausePostProcessor
    private let dictionaryLookup: (any ClauseDictionaryLookup)?

    public init(
        base: any ContextAwareConverter,
        configuration: ContextRerankingConfiguration = .default,
        clausePostProcessor: any ClausePostProcessor = NoOpClausePostProcessor(),
        dictionaryLookup: (any ClauseDictionaryLookup)? = nil
    ) {
        self.base = base
        self.configuration = configuration
        self.clausePostProcessor = clausePostProcessor
        self.dictionaryLookup = dictionaryLookup ?? (base as? any ClauseDictionaryLookup)
    }

    public func convert(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> [ConversionCandidate] {
        let baseCandidates = base.convert(segments: segments, context: context)
        return rerankCandidates(baseCandidates, segments: segments, context: context)
    }

    /// 初回一括変換を実行し、リランク後の 1 位候補の文節境界を保持したうえで
    /// オプトインの文節後処理フック（`ClausePostProcessor`）を適用する。
    /// 機密入力欄（`context.isSecureField == true`）ではリランキングおよび後処理フックを完全にバイパスする。
    public func convertWithClauses(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> InitialConversionResult {
        let safeContext = context.isSecureField ? .secure : context
        let fullReading = segments.joinedText
        guard !fullReading.isEmpty else {
            return InitialConversionResult(clauses: [], fullCandidates: [])
        }

        if let segmentedProvider = base as? any SegmentedCandidateProvidingConverter {
            let segmentedCandidates = segmentedProvider.convertWithSegmentedCandidates(
                segments: segments,
                context: safeContext
            )
            guard !segmentedCandidates.isEmpty else {
                return InitialConversionResult(clauses: [], fullCandidates: [])
            }

            let baseCandidates = segmentedCandidates.map(\.candidate)
            let orderedIndices = rerankedIndices(
                for: baseCandidates,
                segments: segments,
                context: safeContext
            )
            let rerankedCandidates = orderedIndices.map { segmentedCandidates[$0].candidate }
            guard let topIndex = orderedIndices.first else {
                return InitialConversionResult(clauses: [], fullCandidates: rerankedCandidates)
            }

            var topClauses = segmentedCandidates[topIndex].clauses
            if topClauses.count == 1, topClauses[0].kind == .kana {
                topClauses[0] = ClauseSegmenter.makeFallbackSingleClause(
                    reading: topClauses[0].reading,
                    surface: topClauses[0].originalSurface,
                    fullCandidates: rerankedCandidates
                )
            }

            let postProcessed = ClausePostProcessorRunner.apply(
                processor: clausePostProcessor,
                clauses: topClauses,
                inputContext: safeContext,
                fullReading: fullReading,
                dictionaryLookup: dictionaryLookup
            )
            return InitialConversionResult(clauses: postProcessed, fullCandidates: rerankedCandidates)
        }

        let baseResult = base.convertWithClausesFallback(segments: segments, context: safeContext)
        let rerankedFull = rerankCandidates(
            baseResult.fullCandidates,
            segments: segments,
            context: safeContext
        )
        var resolvedClauses = baseResult.clauses
        if resolvedClauses.count == 1, resolvedClauses[0].kind == .kana, !rerankedFull.isEmpty {
            resolvedClauses[0] = ClauseSegmenter.makeFallbackSingleClause(
                reading: resolvedClauses[0].reading,
                surface: rerankedFull[0].text,
                fullCandidates: rerankedFull
            )
        }

        let postProcessed = ClausePostProcessorRunner.apply(
            processor: clausePostProcessor,
            clauses: resolvedClauses,
            inputContext: safeContext,
            fullReading: fullReading,
            dictionaryLookup: dictionaryLookup
        )
        return InitialConversionResult(clauses: postProcessed, fullCandidates: rerankedFull)
    }

    private func rerankCandidates(
        _ baseCandidates: [ConversionCandidate],
        segments: [CompositionSegment],
        context: InputContext
    ) -> [ConversionCandidate] {
        let orderedIndices = rerankedIndices(for: baseCandidates, segments: segments, context: context)
        return orderedIndices.map { baseCandidates[$0] }
    }

    private func rerankedIndices(
        for baseCandidates: [ConversionCandidate],
        segments: [CompositionSegment],
        context: InputContext
    ) -> [Int] {
        // 機密入力欄、または並べ替え対象が 0〜1 件のときは文脈解析を一切行わずそのまま返す。
        guard !context.isSecureField, baseCandidates.count > 1 else {
            return Array(baseCandidates.indices)
        }

        let sources = buildContextSources(from: context)
        guard !sources.isEmpty else {
            return Array(baseCandidates.indices)
        }

        // Shift 一時英数などで全候補に共通固定される英字区間は、部分一致の誤加点対象から除外する。
        let fixedAlphanumericTerms = Set(
            segments.compactMap { segment -> String? in
                if case .alphanumeric(let text) = segment, !text.isEmpty {
                    return text
                }
                return nil
            }
        )

        let fullReading = segments.joinedText
        let fullKatakana = fullReading.isEmpty
            ? ""
            : CharacterTransformer.toFullWidthKatakana(fullReading)

        // 各候補の内容語トークンを1回だけ抽出し、1位以外の未変換読み・自動付与全文カタカナを識別する。
        var candidateTokens: [[String]] = []
        candidateTokens.reserveCapacity(baseCandidates.count)
        var isNonPrimaryFallbackFlags: [Bool] = []
        isNonPrimaryFallbackFlags.reserveCapacity(baseCandidates.count)

        for (index, candidate) in baseCandidates.enumerated() {
            let isNonPrimaryFallback = index > 0 && (
                (!fullReading.isEmpty && candidate.text == fullReading)
                    || (!fullKatakana.isEmpty && candidate.text == fullKatakana)
            )
            isNonPrimaryFallbackFlags.append(isNonPrimaryFallback)
            candidateTokens.append(
                extractContentTokens(from: candidate.text, excluding: fixedAlphanumericTerms)
            )
        }

        // 全実質候補に共通する内容語トークンは識別力を持たず飽和・maxBoost を圧迫するため、部分一致から除外する。
        let sharedTokens = computeSharedContentTokens(
            candidateTokens: candidateTokens,
            isNonPrimaryFallbackFlags: isNonPrimaryFallbackFlags
        )

        var scoredCandidates: [ScoredCandidate] = []
        scoredCandidates.reserveCapacity(baseCandidates.count)
        var anyBoostApplied = false

        for (index, candidate) in baseCandidates.enumerated() {
            let effectiveTokens: [String]
            if isNonPrimaryFallbackFlags[index] {
                // 1位以外の未変換読み・全文カタカナ候補は全文一致のみ許可し、読点分割等による部分一致逆転を防ぐ。
                effectiveTokens = []
            } else if sharedTokens.isEmpty {
                effectiveTokens = candidateTokens[index]
            } else {
                effectiveTokens = candidateTokens[index].filter { !sharedTokens.contains($0) }
            }

            let boost = computeBoost(
                for: candidate,
                sources: sources,
                fixedAlphanumericTerms: fixedAlphanumericTerms,
                partialTokens: effectiveTokens,
                allowPartialMatch: !isNonPrimaryFallbackFlags[index]
            )
            if boost > 0 {
                anyBoostApplied = true
            }
            let baseScore = -Double(index) * configuration.rankPenaltyStep
            scoredCandidates.append(
                ScoredCandidate(
                    candidate: candidate,
                    originalIndex: index,
                    score: baseScore + boost
                )
            )
        }

        guard anyBoostApplied else {
            return Array(baseCandidates.indices)
        }

        scoredCandidates.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.originalIndex < rhs.originalIndex
        }

        return scoredCandidates.map(\.originalIndex)
    }

    // MARK: - 内部型

    private enum ProximityDirection {
        /// カーソル直前テキスト・確定履歴など、末尾（直近）ほど高く評価する。
        case preferEnd
        /// カーソル直後テキストなど、先頭（カーソル近傍）ほど高く評価する。
        case preferStart
        /// ウィンドウタイトルなど、出現位置によらず一律で評価する。
        case uniform
    }

    private struct ContextSource {
        let text: String
        let weight: Double
        let proximity: ProximityDirection
    }

    private struct ScoredCandidate {
        let candidate: ConversionCandidate
        let originalIndex: Int
        let score: Double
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

    // MARK: - 文脈ソース構築

    private func buildContextSources(from context: InputContext) -> [ContextSource] {
        var sources: [ContextSource] = []
        sources.reserveCapacity(3)

        if let preceding = ContextTextExtractor.trimPreceding(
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
    private func computeSharedContentTokens(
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

    private func computeBoost(
        for candidate: ConversionCandidate,
        sources: [ContextSource],
        fixedAlphanumericTerms: Set<String>,
        partialTokens: [String],
        allowPartialMatch: Bool
    ) -> Double {
        let text = candidate.text
        guard !text.isEmpty, configuration.maxBoost > 0 else {
            return 0
        }

        let canMatchFullText = !fixedAlphanumericTerms.contains(text) && isEligibleTerm(text)
        var totalBoost = 0.0

        for source in sources {
            if canMatchFullText, let proximityFactor = findProximityFactor(of: text, in: source) {
                totalBoost += source.weight * proximityFactor
                continue
            }

            guard allowPartialMatch, !partialTokens.isEmpty else {
                continue
            }

            var weightedMatchedCharacters = 0.0
            for token in partialTokens {
                if let proximityFactor = findProximityFactor(of: token, in: source) {
                    weightedMatchedCharacters += Double(token.count) * proximityFactor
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

        return min(totalBoost, configuration.maxBoost)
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

    // MARK: - 適格語フィルタと内容語トークン抽出

    private func isEligibleTerm(_ term: String) -> Bool {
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

    private func extractContentTokens(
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

    private static func isLanguageScalar(_ scalar: UnicodeScalar) -> Bool {
        isKanji(scalar)
            || isKanjiIterationMark(scalar)
            || isKatakana(scalar)
            || isProlongedSoundMark(scalar)
            || isHiragana(scalar)
            || isAsciiAlphanumeric(scalar)
            || isFullWidthAlphanumeric(scalar)
    }

    private static func isContentScalar(_ scalar: UnicodeScalar) -> Bool {
        isKanji(scalar)
            || isKatakana(scalar)
            || isAsciiLetter(scalar)
            || isFullWidthLetter(scalar)
    }

    private static func isKanji(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2EBEF).contains(v)
    }

    private static func isKanjiIterationMark(_ scalar: UnicodeScalar) -> Bool {
        scalar.value == 0x3005
    }

    private static func isKatakana(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30A1...0x30FA).contains(v)
            || (0x31F0...0x31FF).contains(v)
            || (0xFF66...0xFF9F).contains(v)
    }

    private static func isProlongedSoundMark(_ scalar: UnicodeScalar) -> Bool {
        scalar.value == 0x30FC || scalar.value == 0xFF70
    }

    private static func isHiragana(_ scalar: UnicodeScalar) -> Bool {
        (0x3041...0x3096).contains(scalar.value)
    }

    private static func isAsciiLetter(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
    }

    private static func isAsciiDigit(_ scalar: UnicodeScalar) -> Bool {
        (0x0030...0x0039).contains(scalar.value)
    }

    private static func isAsciiAlphanumeric(_ scalar: UnicodeScalar) -> Bool {
        isAsciiLetter(scalar) || isAsciiDigit(scalar)
    }

    private static func isFullWidthLetter(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0xFF21...0xFF3A).contains(v) || (0xFF41...0xFF5A).contains(v)
    }

    private static func isFullWidthDigit(_ scalar: UnicodeScalar) -> Bool {
        (0xFF10...0xFF19).contains(scalar.value)
    }

    private static func isFullWidthAlphanumeric(_ scalar: UnicodeScalar) -> Bool {
        isFullWidthLetter(scalar) || isFullWidthDigit(scalar)
    }
}
