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
    /// リランキングのスコア評価対象とする先頭候補数の上限（超過分は元順序のまま末尾へ連結）。
    public let maxRerankCandidateCount: Int

    /// リランカー側で走査する直前テキスト（および履歴）のデフォルト最大文字数。
    /// `ContextTextExtractor.defaultMaxPrecedingLength` とは独立させ、話題ドリフトと走査コスト増を抑止する。
    public static let defaultMaxPrecedingScanLength = 300
    /// リランキングのデフォルト評価対象件数（1 ページ目 1〜9 位に到達可能な 12 位までを完全カバーしつつ計算負荷を抑制）。
    public static let defaultMaxRerankCandidateCount = 15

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
        maxPrecedingScanLength: Int = ContextRerankingConfiguration.defaultMaxPrecedingScanLength,
        maxFollowingScanLength: Int = ContextTextExtractor.defaultMaxFollowingLength,
        maxWindowTitleScanLength: Int = ContextTextExtractor.defaultMaxWindowTitleLength,
        partialMatchSaturationLength: Double = 2.5,
        maxRerankCandidateCount: Int = ContextRerankingConfiguration.defaultMaxRerankCandidateCount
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
        self.maxRerankCandidateCount = max(1, maxRerankCandidateCount)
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

    /// 注目文節の単一かな読みを再変換する。
    /// ベース変換器が `ClauseAwareConverter`（`AzooKeyConverter` 等）の場合は
    /// ベースの `reconvertClause`（Zenzai ON 時の軽量辞書補完付き）を経由したうえで文脈リランクする。
    public func reconvertClause(
        reading: String,
        context: InputContext = .empty
    ) -> [ConversionCandidate] {
        guard !reading.isEmpty else {
            return []
        }
        let safeContext = context.isSecureField ? .secure : context
        let baseCandidates: [ConversionCandidate]
        if let clauseAware = base as? any ClauseAwareConverter {
            baseCandidates = clauseAware.reconvertClause(reading: reading, context: safeContext)
        } else {
            baseCandidates = base.convert(segments: [.kana(reading)], context: safeContext)
        }
        return rerankCandidates(baseCandidates, segments: [.kana(reading)], context: safeContext)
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
            let segmentedOutput = segmentedProvider.convertWithSegmentedCandidatesOutput(
                segments: segments,
                context: safeContext
            )
            let segmentedCandidates = segmentedOutput.candidates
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
                let limit = max(1, segmentedProvider.clauseCandidateLimit)
                let clauseCandidates: [ConversionCandidate]
                if segmentedOutput.usedZenzai, !safeContext.isSecureField, let dictionaryLookup {
                    let dictionaryCandidates = dictionaryLookup.lookupDictionaryCandidates(
                        reading: topClauses[0].reading,
                        maxCount: limit
                    )
                    clauseCandidates = AzooKeyConverter.mergeSupplementaryCandidates(
                        primary: rerankedCandidates,
                        supplementary: dictionaryCandidates,
                        reading: topClauses[0].reading,
                        maxCount: limit,
                        protectedPrimaryCount: segmentedOutput.protectedPrimaryCount
                    )
                } else {
                    clauseCandidates = rerankedCandidates
                }
                // 単一かな完全一致のユーザー辞書優先配置は前段の `convertWithSegmentedCandidatesOutput` で完了しているため、
                // ここでは重複配置せずリランク済み先頭表記と単文節候補列の整合のみを保つ。
                topClauses[0] = ClauseSegmenter.makeFallbackSingleClause(
                    reading: topClauses[0].reading,
                    surface: topClauses[0].originalSurface,
                    fullCandidates: clauseCandidates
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
        let rerankLimit = min(baseCandidates.count, configuration.maxRerankCandidateCount)
        guard !context.isSecureField, rerankLimit > 1 else {
            return Array(baseCandidates.indices)
        }

        let scorer = ContextLexicalScorer(configuration: configuration)
        let preparedSources = scorer.prepareContextSources(from: context)
        guard !preparedSources.isEmpty else {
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

        // 先頭 rerankLimit 件のみ内容語トークンを1回だけ抽出し、1位以外の未変換読み・自動付与全文カタカナを識別する。
        let targetCandidates = baseCandidates.prefix(rerankLimit)
        var candidateTokens: [[String]] = []
        candidateTokens.reserveCapacity(rerankLimit)
        var isNonPrimaryFallbackFlags: [Bool] = []
        isNonPrimaryFallbackFlags.reserveCapacity(rerankLimit)

        for (index, candidate) in targetCandidates.enumerated() {
            let isNonPrimaryFallback = index > 0 && (
                (!fullReading.isEmpty && candidate.text == fullReading)
                    || (!fullKatakana.isEmpty && candidate.text == fullKatakana)
            )
            isNonPrimaryFallbackFlags.append(isNonPrimaryFallback)
            candidateTokens.append(
                scorer.extractContentTokens(from: candidate.text, excluding: fixedAlphanumericTerms)
            )
        }

        // 全実質候補に共通する内容語トークンは識別力を持たず飽和・maxBoost を圧迫するため、部分一致から除外する。
        let sharedTokens = scorer.computeSharedContentTokens(
            candidateTokens: candidateTokens,
            isNonPrimaryFallbackFlags: isNonPrimaryFallbackFlags
        )

        var scoredCandidates: [ScoredCandidate] = []
        scoredCandidates.reserveCapacity(rerankLimit)
        var anyBoostApplied = false

        for (index, candidate) in targetCandidates.enumerated() {
            let effectiveTokens: [String]
            if isNonPrimaryFallbackFlags[index] {
                // 1位以外の未変換読み・全文カタカナ候補は全文一致のみ許可し、読点分割等による部分一致逆転を防ぐ。
                effectiveTokens = []
            } else if sharedTokens.isEmpty {
                effectiveTokens = candidateTokens[index]
            } else {
                effectiveTokens = candidateTokens[index].filter { !sharedTokens.contains($0) }
            }

            let boost = scorer.computeBoost(
                for: candidate,
                preparedSources: preparedSources,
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

        var resultIndices = scoredCandidates.map(\.originalIndex)
        if rerankLimit < baseCandidates.count {
            resultIndices.append(contentsOf: rerankLimit..<baseCandidates.count)
        }
        return resultIndices
    }

    private struct ScoredCandidate {
        let candidate: ConversionCandidate
        let originalIndex: Int
        let score: Double
    }
}
