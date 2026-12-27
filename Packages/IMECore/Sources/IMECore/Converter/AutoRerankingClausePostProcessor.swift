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
    /// 2 文字内容語トークンのみの部分一致時に適用する最小ブースト閾値（`nil` 時は `minimumPromotionBoost` を共用）。
    public let minimumTwoCharPartialPromotionBoost: Double?
    /// 部分一致時に要求する差分内容語トークンの最小カバー率（0.0〜1.0）。
    public let minimumContentTokenCoverage: Double
    /// 自動付与全文カタカナ候補の全文完全一致を許可する最小文字数。
    public let minimumFullKatakanaLength: Int
    /// 外部の確定履歴フォールバック（`isHistoryFallback == true`）由来ソースを差し替え根拠に含めるか。
    public let allowHistoryFallbackOnly: Bool
    /// 最高ブーストで複数候補が同点となった場合に差し替えを見送るか。
    public let requireUniqueTopCandidate: Bool
    /// 混ぜ書き・ひらがな崩れ候補および元 1 位トークン分断サブトークンの昇格を禁止するか（ガード ①）。
    public let rejectMixedScriptDegradation: Bool
    /// 非サ変名詞への不自然なサ変結合候補の昇格を禁止するか（ガード ②-b）。
    public let rejectUnnaturalSahenCombination: Bool

    /// 自動文節リランカー専用の直前テキスト最大走査文字数（`ContextRerankingConfiguration.default` の 300 文字とは独立）。
    public static let defaultMaxPrecedingScanLength = ContextTextExtractor.defaultMaxPrecedingLength
    /// 自動文節リランカー専用の距離減衰下限（2,000 文字窓での遠距離話題ドリフト抑止用）。
    public static let defaultProximityFloorRatio: Double = 0.50
    /// 2 文字内容語トークンのみの部分一致に対するデフォルト最小ブースト閾値（一般 2 文字漢語の誤上書き抑止用）。
    public static let defaultMinimumTwoCharPartialPromotionBoost: Double = 2.2
    /// 自動文節リランカー用の既定文脈スコアリング設定（走査幅 2,000 文字・距離減衰下限 0.50）。
    public static let defaultRerankingConfiguration = ContextRerankingConfiguration(
        proximityFloorRatio: defaultProximityFloorRatio,
        maxPrecedingScanLength: defaultMaxPrecedingScanLength
    )

    /// 過補正防止を最優先した本番既定設定（Phase 4B 確定パラメータ）。
    public static let `default` = AutoRerankingClausePostProcessorConfiguration()

    public init(
        rerankingConfiguration: ContextRerankingConfiguration = AutoRerankingClausePostProcessorConfiguration.defaultRerankingConfiguration,
        minCoreReadingLength: Int = 3,
        maxCoreReadingLength: Int = 12,
        maxDictionaryLookupsPerSentence: Int = 8,
        dictionaryCandidateLimit: Int = 6,
        maxDictionaryRank: Int = 5,
        minimumPromotionBoost: Double = 1.0,
        minimumContentTokenCoverage: Double = 0.50,
        minimumFullKatakanaLength: Int = 3,
        allowHistoryFallbackOnly: Bool = false,
        requireUniqueTopCandidate: Bool = true,
        minimumTwoCharPartialPromotionBoost: Double? = AutoRerankingClausePostProcessorConfiguration.defaultMinimumTwoCharPartialPromotionBoost,
        rejectMixedScriptDegradation: Bool = true,
        rejectUnnaturalSahenCombination: Bool = true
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
        self.minimumTwoCharPartialPromotionBoost = minimumTwoCharPartialPromotionBoost.map { max(0, $0) }
        self.rejectMixedScriptDegradation = rejectMixedScriptDegradation
        self.rejectUnnaturalSahenCombination = rejectUnnaturalSahenCombination
    }
}

/// 初回一括変換→文節分割の直後に、軽量辞書（Zenzai オフ）で同音候補を補完し、
/// 文脈と高確度一致した候補がある場合のみ 1 位を自動差し替えする `ClausePostProcessor` 具象実装。
/// - 機密入力欄（`InputContext.isSecureField == true`）および文脈ソース空時は辞書引きを一切行わず即座に無変更返却する。
/// - 元の Zenzai 1 位（`originalSurface`）は必ず第 2 候補（インデックス 1）として保持し、即座に戻せる安全性を維持する。
/// - 取得文脈および一時インデックスはメモリ上の一時処理のみで使用し、キャッシュ・ディスク保存・ログ出力は一切行わない。
public struct AutoRerankingClausePostProcessor: ClausePostProcessor, Equatable, Hashable, Sendable {
    /// 文節末尾から一時分離・復元する句読点・終端記号の集合。
    private static let trailingPunctuationCharacters: Set<Character> = ["、", "。", "！", "？"]
    /// 文節途中に残存した場合に分断リスクとみなしてスキップする句読点の集合。
    private static let internalPunctuationCharacters: Set<Character> = ["、", "。"]
    /// 同点タイ判定用の浮動小数点許容誤差。
    private static let tieTolerance: Double = 1e-9

    /// IPADic のサ変接続名詞 CID（`ClauseSegmenter.sahenNounCID` と同一）。
    private static let sahenNounCID = 1283
    /// IPADic の非サ変名詞（一般名詞・形容動詞語幹・固有名詞・人名・組織・地名・数等）の CID 帯。
    private static let nonSahenNounCIDRange = 1284...1296
    /// IPADic の動詞・非自立動詞・接尾動詞 CID 帯。
    private static let verbCIDRange = 561...1280
    /// IPADic の助動詞 CID 帯。
    private static let auxiliaryVerbCIDRange = 369...554
    /// IPADic の連語（境界またぎ融合要素）MID。
    private static let collocationMID = 17

    /// サ変動詞の代表的な活用語尾プレフィックス（表層フォールバック・形態素判定共用）。
    private static let sahenEndingPrefixes: [String] = [
        "している", "していた", "していて", "しています", "していました",
        "していない", "してる", "してた",
        "される", "された", "されて", "されない", "されます", "されました", "され",
        "しない", "します", "しました", "しよう", "すれば", "せず", "し得る", "しうる",
        "して", "した", "する",
    ]
    /// 形態素レベルでサ変動詞活用の開始とみなす表層語（`prev` のサ変接続可否を検証対象にする）。
    private static let sahenVerbMorphemeWords: Set<String> = [
        "し", "して", "した", "する", "され", "される", "された",
        "せず", "せ", "す", "しろ", "せよ", "しよう", "しない", "します",
    ]

    /// 元 1 位が全ひらがなの純機能語・補助動詞・接続表現である場合に辞書引きを事前スキップする集合。
    /// ひらがな落ちした自立語（固有名詞・和語名詞等）を誤遮断しないよう純機能表現のみに厳密限定する。
    private static let pureFunctionHiraganaClauses: Set<String> = [
        "している", "していた", "していて", "しています", "していました", "していない", "していなかった",
        "ている", "ていた", "ていて", "ています", "ていました", "ていない",
        "てしまう", "てしまった", "てしまって", "てしまいます",
        "ておく", "ておいた", "てくる", "てきた", "ていく", "ていった",
        "について", "についての", "については", "についても",
        "における", "において", "によって", "により", "による",
        "として", "としては", "としても", "としての",
        "ことである", "ことで", "ことが", "ことを", "ことは", "ことも",
        "という", "といった", "ように", "ような", "ようで", "ようだ",
        "ために", "ための", "ためにも",
        "られる", "られた", "られて", "られている", "られていた",
        "される", "された", "されて", "されている", "されていた",
        "ならない", "なければ", "なければならない", "なかった",
        "だった", "である", "であり", "であった", "だろう", "でしょう",
        "かもしれない", "かもしれません",
        "ところ", "ところに", "ところが",
        "それから", "しかし", "ただし", "そして", "または", "あるいは", "および", "ならびに",
        "ながら", "ながらの", "ながらも", "ばかり", "ばかりで",
        "だけ", "だけで", "だけではなく", "のみならず", "くらい", "ぐらい",
    ]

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
        let preparedSources = scorer.prepareContextSources(
            from: context.inputContext,
            includeHistoryFallback: configuration.allowHistoryFallbackOnly
        )
        // 文脈が空、または内容語（漢字・カタカナ・英字）を 1 文字も含まない場合は辞書引き 0 回で即返却
        guard !preparedSources.isEmpty,
              preparedSources.contains(where: \.hasContentCharacters) else {
            return clauses
        }

        // 2. 全文節を軽量事前検査し、辞書引き対象のみ抽出する（内容語を含む文節を優先して上限枠を配分）
        var preparedTargets: [PreparedClauseTarget] = []
        preparedTargets.reserveCapacity(clauses.count)

        for (index, clause) in clauses.enumerated() {
            if let target = prepareClauseTarget(
                clause,
                clauseIndex: index,
                preparedSources: preparedSources,
                scorer: scorer
            ) {
                preparedTargets.append(target)
            }
        }

        guard !preparedTargets.isEmpty else {
            return clauses
        }

        // 上限枠を超える場合は、内容語を含む文節を優先（各グループ内は元の文節出現順を維持）
        let orderedTargets: [PreparedClauseTarget]
        if preparedTargets.count > configuration.maxDictionaryLookupsPerSentence {
            let contentPriority = preparedTargets.filter { $0.originalProfile.contentCharCount > 0 }
            let hiraganaOnly = preparedTargets.filter { $0.originalProfile.contentCharCount == 0 }
            orderedTargets = contentPriority + hiraganaOnly
        } else {
            orderedTargets = preparedTargets
        }

        var result = clauses
        var lookupCount = 0
        // 同一文内の重複読みキャッシュ（メソッドローカル揮発性・非永続）
        var lookupCache: [String: [ClauseDictionaryCandidate]] = [:]

        for target in orderedTargets {
            let dictionaryCandidates: [ClauseDictionaryCandidate]
            if let cached = lookupCache[target.coreReading] {
                dictionaryCandidates = cached
            } else {
                guard lookupCount < configuration.maxDictionaryLookupsPerSentence else {
                    continue
                }
                lookupCount += 1
                let fetched = dictionaryLookup.lookupDictionaryCandidatesWithMorphemes(
                    reading: target.coreReading,
                    maxCount: configuration.dictionaryCandidateLimit
                )
                lookupCache[target.coreReading] = fetched
                dictionaryCandidates = fetched
            }

            guard !dictionaryCandidates.isEmpty else {
                continue
            }

            if let processed = evaluatePreparedClause(
                target,
                dictionaryCandidates: dictionaryCandidates,
                preparedSources: preparedSources,
                scorer: scorer
            ) {
                result[target.clauseIndex] = processed
            }
        }

        return result
    }

    // MARK: - 文節単位の事前検査・評価

    private struct PreparedClauseTarget {
        let clauseIndex: Int
        let clause: ConversionClause
        let coreReading: String
        let trailingPunctuation: String
        let coreOriginalSurface: String
        let originalTokens: [String]
        let originalProfile: ContextLexicalScorer.ScriptProfile
        let originalTrailingHiragana: String
    }

    private func prepareClauseTarget(
        _ clause: ConversionClause,
        clauseIndex: Int,
        preparedSources: [ContextLexicalScorer.PreparedContextSource],
        scorer: ContextLexicalScorer
    ) -> PreparedClauseTarget? {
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
        // コア読みに ASCII 英数字を含む文節は英字読み・大小文字混在ノイズを抑止するためスキップ
        guard !coreReading.unicodeScalars.contains(where: ContextLexicalScorer.isAsciiAlphanumeric) else {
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

        let originalProfile = ContextLexicalScorer.scriptProfile(of: coreOriginalSurface)
        // 元 1 位が純機能語・補助動詞のひらがな文節であれば辞書引き前にスキップ
        if originalProfile.contentCharCount == 0,
           Self.pureFunctionHiraganaClauses.contains(coreOriginalSurface) {
            return nil
        }

        // ガード 1: 元の Zenzai 1 位自体が既に文脈と一致している場合は辞書引き自体をスキップ
        let originalTokens = scorer.extractContentTokens(from: coreOriginalSurface, excluding: [])
        let originalEvaluation = scorer.evaluateBoost(
            for: coreOriginalSurface,
            preparedSources: preparedSources,
            fixedAlphanumericTerms: [],
            partialTokens: originalTokens,
            allowPartialMatch: true,
            checkTruncatedKanjiHiraganaBoundary: true,
            checkTwoCharKanjiCompoundBoundary: true
        )
        guard originalEvaluation.boost <= 0 else {
            return nil
        }

        let originalTrailingHiragana = ContextLexicalScorer.trailingHiraganaSuffix(of: coreOriginalSurface)
        return PreparedClauseTarget(
            clauseIndex: clauseIndex,
            clause: clause,
            coreReading: coreReading,
            trailingPunctuation: trailingPunctuation,
            coreOriginalSurface: coreOriginalSurface,
            originalTokens: originalTokens,
            originalProfile: originalProfile,
            originalTrailingHiragana: originalTrailingHiragana
        )
    }

    private func evaluatePreparedClause(
        _ target: PreparedClauseTarget,
        dictionaryCandidates: [ClauseDictionaryCandidate],
        preparedSources: [ContextLexicalScorer.PreparedContextSource],
        scorer: ContextLexicalScorer
    ) -> ConversionClause? {
        let fullKatakanaOfCore = CharacterTransformer.toFullWidthKatakana(target.coreReading)
        let originalTokenSet = Set(target.originalTokens)
        let originalHasSahenEnding = Self.hasSahenEndingPrefix(target.originalTrailingHiragana)

        // 評価対象となる上位候補を重複排除しつつスコアリング
        var seenCores = Set<String>([target.coreOriginalSurface])
        var bestCandidateCore: String?
        var bestBoost: Double = 0
        var hasTieForBest = false

        let rankedSlice = dictionaryCandidates.prefix(configuration.maxDictionaryRank)
        for dictCandidate in rankedSlice {
            let candidateCore = dictCandidate.text
            guard !candidateCore.isEmpty,
                  seenCores.insert(candidateCore).inserted else {
                continue
            }

            // ガード 2: 未変換読み・ひらがなのみ候補・ASCII 大小文字差のみ候補・内容語 1 文字以下候補を除外
            if candidateCore == target.coreReading
                || Self.isHiraganaOrNeutralOnly(candidateCore)
                || Self.isAsciiCaseOnlyDifference(target.coreOriginalSurface, candidateCore) {
                continue
            }

            let candidateProfile = ContextLexicalScorer.scriptProfile(of: candidateCore)
            // 内容語文字が 1 文字以下の候補（例: 全ひらがな→1文字漢字+ひらがな）は誤昇格リスクが高いため除外
            guard candidateProfile.contentCharCount >= 2 else {
                continue
            }

            // ガード ①-a: 混ぜ書き・ひらがな崩れ禁止（元 1 位より内容語が減少し、かつひらがな増加する劣化候補を却下）
            if configuration.rejectMixedScriptDegradation,
               candidateProfile.contentCharCount < target.originalProfile.contentCharCount,
               candidateProfile.hiraganaCharCount > target.originalProfile.hiraganaCharCount {
                continue
            }

            let isFullKatakana = !fullKatakanaOfCore.isEmpty && candidateCore == fullKatakanaOfCore
            if isFullKatakana && candidateCore.count < configuration.minimumFullKatakanaLength {
                continue
            }

            // ガード ②-b（形態素 CID）: 非サ変名詞への不自然なサ変結合候補（例: 仕様＋して）を却下
            if configuration.rejectUnnaturalSahenCombination,
               Self.hasUnnaturalSahenCombination(morphemes: dictCandidate.morphemes) {
                continue
            }

            // ガード 3, ①-b & 5: 既存境界チェック継承＋元 1 位との共通トークンおよび分断サブトークン除外
            var candidateTokens = scorer.extractContentTokens(
                from: candidateCore,
                excluding: originalTokenSet
            )
            if configuration.rejectMixedScriptDegradation, !target.originalTokens.isEmpty {
                candidateTokens = candidateTokens.filter { token in
                    !target.originalTokens.contains { originalToken in
                        originalToken.contains(token)
                    }
                }
            }

            let evaluation = scorer.evaluateBoost(
                for: candidateCore,
                preparedSources: preparedSources,
                fixedAlphanumericTerms: [],
                partialTokens: candidateTokens,
                allowPartialMatch: !isFullKatakana,
                checkTruncatedKanjiHiraganaBoundary: true,
                checkTwoCharKanjiCompoundBoundary: true
            )

            // ガード 6: 高確度スコア閾値チェック（元 1 位は 0 のため boost == boostDelta）
            guard evaluation.boost >= configuration.minimumPromotionBoost else {
                continue
            }

            let candidateTrailingHiragana = ContextLexicalScorer.trailingHiraganaSuffix(of: candidateCore)

            // 任意ガード: 2 文字内容語の部分一致および 2 文字漢字の遠方単発全文一致に対する追加ブースト閾値
            if let twoCharMinBoost = configuration.minimumTwoCharPartialPromotionBoost {
                let isWeakTwoCharPartial = !evaluation.matchedFullText
                    && evaluation.matchedPartialCharacters <= 2
                let isDistantSingleTwoCharKanjiFullMatch = evaluation.matchedFullText
                    && candidateProfile.contentCharCount <= 2
                    && candidateTrailingHiragana.count <= 1
                    && Self.hasKanjiContentOnly(candidateCore)
                    && !evaluation.matchedFullTextWithinNearDistance
                    && !evaluation.matchedFullTextMultipleOccurrences
                if (isWeakTwoCharPartial || isDistantSingleTwoCharKanjiFullMatch),
                   evaluation.boost < twoCharMinBoost {
                    continue
                }
            }

            // ガード ②-a（旧ガード 4 強化）: 末尾連続ひらがな列（付属語・活用語尾）の厳密整合チェック
            // 例外許可は以下 2 件のみ：
            //   1) 3 文字以上カタカナ固有名詞の全文一致（例: 毛得る → ケール）
            //   2) 元 1 位が全ひらがな（内容語 0 文字）から内容語全文一致へ復元される場合
            //      （3 文字以上内容語、または 2 文字内容語の場合は近傍 300 文字以内／タイトル／複数回出現に限定）
            let isFullHiraganaToContentFullMatch: Bool
            if target.originalProfile.contentCharCount == 0 && evaluation.matchedFullText {
                if candidateProfile.contentCharCount >= 3 {
                    isFullHiraganaToContentFullMatch = true
                } else if candidateProfile.contentCharCount == 2 {
                    isFullHiraganaToContentFullMatch = evaluation.matchedFullTextWithinNearDistance
                        || evaluation.matchedFullTextMultipleOccurrences
                } else {
                    isFullHiraganaToContentFullMatch = false
                }
            } else {
                isFullHiraganaToContentFullMatch = false
            }
            if !target.originalTrailingHiragana.isEmpty,
               !(isFullKatakana && evaluation.matchedFullText),
               !isFullHiraganaToContentFullMatch {
                let exactTailMatch = (candidateTrailingHiragana == target.originalTrailingHiragana)
                let restoredContentSuffixMatch = !candidateTrailingHiragana.isEmpty
                    && target.originalTrailingHiragana.hasSuffix(candidateTrailingHiragana)
                    && candidateProfile.contentCharCount > target.originalProfile.contentCharCount
                guard exactTailMatch || restoredContentSuffixMatch else {
                    continue
                }
            }

            // ガード ②-b（表層フォールバック）: 形態素情報がないスタブ等でも、
            // サ変活用語尾文節への「語幹名詞のみの部分一致（活用形なし）」による誤昇格を抑止する。
            if configuration.rejectUnnaturalSahenCombination,
               dictCandidate.morphemes.isEmpty,
               !evaluation.matchedFullText,
               originalHasSahenEnding || Self.hasSahenEndingPrefix(candidateTrailingHiragana) {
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
        let promotedSurface = promotedCore + target.trailingPunctuation
        let restoredCandidates = dictionaryCandidates.compactMap { dictCandidate -> ConversionCandidate? in
            guard !dictCandidate.text.isEmpty else {
                return nil
            }
            return ConversionCandidate(
                text: dictCandidate.text + target.trailingPunctuation,
                reading: target.clause.reading
            )
        }
        return target.clause.replacingPrimarySurfaceWithAutoRerank(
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

    internal static func hasSahenEndingPrefix(_ trailingHiragana: String) -> Bool {
        guard !trailingHiragana.isEmpty else {
            return false
        }
        return sahenEndingPrefixes.contains { trailingHiragana.hasPrefix($0) }
    }

    /// 形態素列内に「非サ変名詞（一般名詞・固有名詞等）＋サ変動詞語尾」の不自然な結合が含まれるかを判定する。
    internal static func hasUnnaturalSahenCombination(morphemes: [ClauseMorphemeInfo]) -> Bool {
        guard morphemes.count >= 2 else {
            return false
        }

        for index in 0..<(morphemes.count - 1) {
            let prev = morphemes[index]
            let next = morphemes[index + 1]

            guard isSahenVerbContinuation(next) else {
                continue
            }
            // 直前がサ変接続名詞（1283）や動詞・連語であれば自然な接続
            if prev.rcid == sahenNounCID || verbCIDRange.contains(prev.rcid) || prev.mid == collocationMID {
                continue
            }
            // 非サ変名詞（一般名詞 1285・固有名詞 1288...1293・数 1295 等）の直後にサ変語尾が続く場合は不自然結合
            if nonSahenNounCIDRange.contains(prev.rcid) {
                return true
            }
        }

        return false
    }

    private static func isSahenVerbContinuation(_ morpheme: ClauseMorphemeInfo) -> Bool {
        let isVerbOrAuxCID = verbCIDRange.contains(morpheme.lcid)
            || auxiliaryVerbCIDRange.contains(morpheme.lcid)
        guard isVerbOrAuxCID else {
            return false
        }
        if sahenVerbMorphemeWords.contains(morpheme.word) {
            return true
        }
        return sahenEndingPrefixes.contains { morpheme.word.hasPrefix($0) }
    }

    private static func isHiraganaOrNeutralOnly(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if ContextLexicalScorer.isContentScalar(scalar) {
                return false
            }
        }
        return true
    }

    /// テキスト内の内容語文字が漢字（`々` 含む）のみで構成され、少なくとも 1 文字の漢字を含むかを判定する。
    internal static func hasKanjiContentOnly(_ text: String) -> Bool {
        var hasKanji = false
        for scalar in text.unicodeScalars {
            if ContextLexicalScorer.isKanji(scalar) {
                hasKanji = true
            } else if ContextLexicalScorer.isKanjiIterationMark(scalar) {
                continue
            } else if ContextLexicalScorer.isContentScalar(scalar)
                || ContextLexicalScorer.isProlongedSoundMark(scalar) {
                return false
            }
        }
        return hasKanji
    }

    /// 2 つの文字列が ASCII 英字の大小文字差のみ（それ以外のスカラは完全一致）で異なるかを判定する。
    internal static func isAsciiCaseOnlyDifference(_ lhs: String, _ rhs: String) -> Bool {
        guard lhs != rhs else {
            return false
        }
        let lhsScalars = lhs.unicodeScalars
        let rhsScalars = rhs.unicodeScalars
        guard lhsScalars.count == rhsScalars.count else {
            return false
        }
        var hasAsciiCaseDiff = false
        for (l, r) in zip(lhsScalars, rhsScalars) {
            if l == r {
                continue
            }
            if ContextLexicalScorer.isAsciiLetter(l),
               ContextLexicalScorer.isAsciiLetter(r),
               asciiLowercasedValue(l) == asciiLowercasedValue(r) {
                hasAsciiCaseDiff = true
                continue
            }
            return false
        }
        return hasAsciiCaseDiff
    }

    private static func asciiLowercasedValue(_ scalar: UnicodeScalar) -> UInt32 {
        let v = scalar.value
        if (0x0041...0x005A).contains(v) {
            return v + 32
        }
        return v
    }
}
