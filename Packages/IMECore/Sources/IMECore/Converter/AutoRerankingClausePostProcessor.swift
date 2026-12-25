import Foundation

/// 文節ごとの軽量辞書補完＋自動リランク補正（`AutoRerankingClausePostProcessor`）の動作パラメータ。
public struct AutoRerankingClausePostProcessorConfiguration: Equatable, Hashable, Sendable {
    /// 文脈スコアリングに用いる基準設定。
    public let rerankingConfiguration: ContextRerankingConfiguration
    /// 末尾句読点分離後のコア読み最小文字数（1〜2 文字の助詞・短機能語を除外）。
    public let minCoreReadingLength: Int
    /// 末尾句読点分離後のコア読み最大文字数（極端に長い連文節での誤分割・コスト増を除外）。
    public let maxCoreReadingLength: Int
    /// 1 文あたりに軽量辞書ルックアップを実行する最大文節数（スパイク防止キャップ）。
    public let maxDictionaryLookupsPerSentence: Int
    /// 軽量辞書から取得する候補数の上限。
    public let dictionaryCandidateLimit: Int
    /// 自動差し替え評価の対象とする軽量辞書候補の最大順位（1 始まり）。
    public let maxDictionaryRank: Int
    /// 自動差し替えを発火させる最小文脈ブースト閾値（元 1 位ブースト 0 必須のため実質スコア差）。
    public let minimumPromotionBoost: Double
    /// 部分一致時に要求する差分内容語トークンの最小カバー率（0.0〜1.0）。
    public let minimumContentTokenCoverage: Double
    /// 自動付与全文カタカナ候補の全文完全一致を許可する最小文字数。
    public let minimumFullKatakanaLength: Int
    /// 外部の確定履歴フォールバック（`isHistoryFallback == true`）由来ソースを差し替え根拠に含めるか。
    public let allowHistoryFallbackOnly: Bool
    /// 最高ブーストで複数候補が同点となった場合に差し替えを見送るか。
    public let requireUniqueTopCandidate: Bool

    /// 過補正防止を最優先したデフォルト設定。
    public static let `default` = AutoRerankingClausePostProcessorConfiguration()

    public init(
        rerankingConfiguration: ContextRerankingConfiguration = .default,
        minCoreReadingLength: Int = 3,
        maxCoreReadingLength: Int = 12,
        maxDictionaryLookupsPerSentence: Int = 8,
        dictionaryCandidateLimit: Int = 8,
        maxDictionaryRank: Int = 5,
        minimumPromotionBoost: Double = 1.0,
        minimumContentTokenCoverage: Double = 0.50,
        minimumFullKatakanaLength: Int = 3,
        allowHistoryFallbackOnly: Bool = false,
        requireUniqueTopCandidate: Bool = true
    ) {
        self.rerankingConfiguration = rerankingConfiguration
        let normalizedMinLength = max(1, minCoreReadingLength)
        self.minCoreReadingLength = normalizedMinLength
        self.maxCoreReadingLength = max(normalizedMinLength, maxCoreReadingLength)
        self.maxDictionaryLookupsPerSentence = max(0, maxDictionaryLookupsPerSentence)
        let normalizedDictLimit = max(1, dictionaryCandidateLimit)
        self.dictionaryCandidateLimit = normalizedDictLimit
        self.maxDictionaryRank = min(max(1, maxDictionaryRank), normalizedDictLimit)
        self.minimumPromotionBoost = max(0, minimumPromotionBoost)
        self.minimumContentTokenCoverage = min(max(0, minimumContentTokenCoverage), 1.0)
        self.minimumFullKatakanaLength = max(1, minimumFullKatakanaLength)
        self.allowHistoryFallbackOnly = allowHistoryFallbackOnly
        self.requireUniqueTopCandidate = requireUniqueTopCandidate
    }
}

/// 初回一括変換→文節分割の直後に、軽量辞書（Zenzai オフ）で同音候補を補完し、
/// 文脈と高確度一致した候補がある場合のみ 1 位を自動差し替えする `ClausePostProcessor` 具象実装。
/// - 機密入力欄（`InputContext.isSecureField == true`）および文脈ソース空時は辞書引きを一切行わず即座に無変更返却する。
/// - 元の Zenzai 1 位（`originalSurface`）は必ず第 2 候補（インデックス 1）として保持し、即座に戻せる安全性を維持する。
/// - 取得文脈はメモリ上の一時処理のみで使用し、キャッシュ・ディスク保存・ログ出力は一切行わない。
public struct AutoRerankingClausePostProcessor: ClausePostProcessor, Equatable, Hashable, Sendable {
    /// 文節末尾から一時分離・復元する句読点・終端記号の集合。
    private static let trailingPunctuationCharacters: Set<Character> = ["、", "。", "！", "？"]
    /// 文節途中に残存した場合に分断リスクとみなしてスキップする句読点の集合。
    private static let internalPunctuationCharacters: Set<Character> = ["、", "。"]
    /// 同点タイ判定用の浮動小数点許容誤差。
    private static let tieTolerance: Double = 1e-9

    public let configuration: AutoRerankingClausePostProcessorConfiguration

    public init(configuration: AutoRerankingClausePostProcessorConfiguration = .default) {
        self.configuration = configuration
    }

    public func process(
        clauses: [ConversionClause],
        context: ClausePostProcessingContext
    ) -> [ConversionClause] {
        // 1. セッション単位の事前スキップ（機密入力欄・空文節・ルックアップ未設定・キャップ 0 は +0ms で即返却）
        guard !context.inputContext.isSecureField,
              !clauses.isEmpty,
              let dictionaryLookup = context.dictionaryLookup,
              configuration.maxDictionaryLookupsPerSentence > 0 else {
            return clauses
        }

        let scorer = ContextLexicalScorer(configuration: configuration.rerankingConfiguration)
        let sources = scorer.buildContextSources(
            from: context.inputContext,
            includeHistoryFallback: configuration.allowHistoryFallbackOnly
        )
        guard !sources.isEmpty else {
            return clauses
        }

        var result: [ConversionClause] = []
        result.reserveCapacity(clauses.count)
        var lookupCount = 0

        for clause in clauses {
            guard lookupCount < configuration.maxDictionaryLookupsPerSentence else {
                result.append(clause)
                continue
            }

            guard let processed = processSingleClause(
                clause,
                sources: sources,
                scorer: scorer,
                dictionaryLookup: dictionaryLookup,
                didLookupDictionary: &lookupCount
            ) else {
                result.append(clause)
                continue
            }

            result.append(processed)
        }

        return result
    }

    // MARK: - 文節単位の処理

    private func processSingleClause(
        _ clause: ConversionClause,
        sources: [ContextLexicalScorer.ContextSource],
        scorer: ContextLexicalScorer,
        dictionaryLookup: any ClauseDictionaryLookup,
        didLookupDictionary lookupCount: inout Int
    ) -> ConversionClause? {
        // 固定英字文節は対象外
        guard clause.kind == .kana else {
            return nil
        }

        // 末尾句読点の分離と整合性チェック
        let (coreReading, trailingPunctuation) = Self.splitTrailingPunctuation(clause.reading)
        guard coreReading.count >= configuration.minCoreReadingLength,
              coreReading.count <= configuration.maxCoreReadingLength else {
            return nil
        }
        // 文節途中に句読点が残る場合は軽量辞書での誤分割リスクを避けてスキップ
        guard !coreReading.contains(where: { Self.internalPunctuationCharacters.contains($0) }) else {
            return nil
        }

        let coreOriginalSurface: String
        if trailingPunctuation.isEmpty {
            coreOriginalSurface = clause.originalSurface
        } else {
            guard clause.originalSurface.hasSuffix(trailingPunctuation) else {
                return nil
            }
            coreOriginalSurface = String(clause.originalSurface.dropLast(trailingPunctuation.count))
        }
        guard !coreOriginalSurface.isEmpty else {
            return nil
        }

        // ガード 1: 元の Zenzai 1 位自体が既に文脈と一致している場合は辞書引き自体をスキップ
        let originalTokens = scorer.extractContentTokens(from: coreOriginalSurface, excluding: [])
        let originalEvaluation = scorer.evaluateBoost(
            for: coreOriginalSurface,
            sources: sources,
            fixedAlphanumericTerms: [],
            partialTokens: originalTokens,
            allowPartialMatch: true
        )
        guard originalEvaluation.boost <= 0 else {
            return nil
        }

        // 軽量辞書（Zenzai オフ）で同音候補を補完
        lookupCount += 1
        let dictionaryCandidates = dictionaryLookup.lookupDictionaryCandidates(
            reading: coreReading,
            maxCount: configuration.dictionaryCandidateLimit
        )
        guard !dictionaryCandidates.isEmpty else {
            return nil
        }

        let fullKatakanaOfCore = CharacterTransformer.toFullWidthKatakana(coreReading)
        let originalTokenSet = Set(originalTokens)
        let originalLastHiragana: Character? = coreOriginalSurface.last.flatMap {
            ContextLexicalScorer.isHiraganaCharacter($0) ? $0 : nil
        }

        // 評価対象となる上位候補を重複排除しつつスコアリング
        var seenCores = Set<String>([coreOriginalSurface])
        var bestCandidateCore: String?
        var bestBoost: Double = 0
        var hasTieForBest = false

        let rankedSlice = dictionaryCandidates.prefix(configuration.maxDictionaryRank)
        for candidate in rankedSlice {
            let candidateCore = candidate.text
            guard !candidateCore.isEmpty,
                  seenCores.insert(candidateCore).inserted else {
                continue
            }

            // ガード 2: 未変換読み・ひらがなのみ候補を除外
            if candidateCore == coreReading || Self.isHiraganaOrNeutralOnly(candidateCore) {
                continue
            }

            let isFullKatakana = !fullKatakanaOfCore.isEmpty && candidateCore == fullKatakanaOfCore
            if isFullKatakana && candidateCore.count < configuration.minimumFullKatakanaLength {
                continue
            }

            // ガード 3 & 5: 既存境界チェック継承＋元 1 位との共通トークン除外
            let candidateTokens = scorer.extractContentTokens(
                from: candidateCore,
                excluding: originalTokenSet
            )
            let evaluation = scorer.evaluateBoost(
                for: candidateCore,
                sources: sources,
                fixedAlphanumericTerms: [],
                partialTokens: candidateTokens,
                allowPartialMatch: !isFullKatakana
            )

            // ガード 6: 高確度スコア閾値チェック（元 1 位は 0 のため boost == boostDelta）
            guard evaluation.boost >= configuration.minimumPromotionBoost else {
                continue
            }

            // ガード 4: 末尾ひらがな（付属語・活用語尾）の整合性チェック（全文完全一致のみ例外許可）
            if let requiredLastHiragana = originalLastHiragana,
               !evaluation.matchedFullText,
               candidateCore.last != requiredLastHiragana {
                continue
            }

            // ガード 5: 差分内容語トークンのカバー率チェック（全文完全一致は 1.0）
            guard evaluation.contentTokenCoverage >= configuration.minimumContentTokenCoverage else {
                continue
            }

            if bestCandidateCore == nil || evaluation.boost > bestBoost + Self.tieTolerance {
                bestCandidateCore = candidateCore
                bestBoost = evaluation.boost
                hasTieForBest = false
            } else if abs(evaluation.boost - bestBoost) <= Self.tieTolerance {
                hasTieForBest = true
            }
        }

        // ガード 7: 同点タイ時は安全側へ倒して差し替えを見送る
        guard let promotedCore = bestCandidateCore,
              !(configuration.requireUniqueTopCandidate && hasTieForBest) else {
            return nil
        }

        // 末尾句読点を復元し、元の originalSurface を必ず第 2 候補へ保持して差し替える
        let promotedSurface = promotedCore + trailingPunctuation
        let restoredCandidates = dictionaryCandidates.compactMap { candidate -> ConversionCandidate? in
            guard !candidate.text.isEmpty else {
                return nil
            }
            return ConversionCandidate(
                text: candidate.text + trailingPunctuation,
                reading: clause.reading
            )
        }
        return clause.replacingPrimarySurfaceWithAutoRerank(
            promotedSurface,
            additionalCandidates: restoredCandidates
        )
    }

    // MARK: - ヘルパー

    internal static func splitTrailingPunctuation(_ text: String) -> (core: String, trailing: String) {
        var splitIndex = text.endIndex
        while splitIndex > text.startIndex {
            let prevIndex = text.index(before: splitIndex)
            if trailingPunctuationCharacters.contains(text[prevIndex]) {
                splitIndex = prevIndex
            } else {
                break
            }
        }
        if splitIndex == text.endIndex {
            return (text, "")
        }
        return (String(text[..<splitIndex]), String(text[splitIndex...]))
    }

    private static func isHiraganaOrNeutralOnly(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if ContextLexicalScorer.isContentScalar(scalar) {
                return false
            }
        }
        return true
    }
}
