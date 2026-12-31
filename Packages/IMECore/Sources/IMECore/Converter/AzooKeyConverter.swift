import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary
import SumiFujiStorage

/// `AzooKeyKanaKanjiConverter`（デフォルト辞書付き）をラップする変換アダプタ。
/// オプションで `ZenzaiConfiguration` を注入でき、モデル未配置や読み込み失敗時は通常の辞書変換へ安全にフォールバックする。
/// 機密入力欄（`InputContext.isSecureField == true`）では Zenzai を完全にバイパスし、文脈を一切渡さない。
public final class AzooKeyConverter: ClauseAwareConverter, ClauseDictionaryLookup, SegmentedCandidateProvidingConverter, @unchecked Sendable {
    /// 全文複数文節変換および `N_best` の既定候補上限。
    public static let defaultMaxCandidateCount = 10
    /// 単一文節変換および文節再変換（`reconvertClause`）の既定候補上限（9 件/ページ × 5 ページ）。
    public static let defaultClauseCandidateLimit = 45
    /// 軽量辞書ルックアップ時の `N_best` 上限（上流 `processResult` の BOS 連接あり上限 5 + 5 = 10 と整合）。
    internal static let maxDictionaryLookupNBest = 10
    /// Zenzai ON（`requestRichCandidates == false`）時の単文節マージで無条件保護する上位候補件数。
    internal static let defaultZenzaiProtectedPrimaryCount = 2
    /// Zenzai ON（`requestRichCandidates == true`）時の単文節マージで無条件保護する上位候補件数。
    internal static let richZenzaiProtectedPrimaryCount = 3
    /// Zenzai 用トピック文字列の最大文字数（`ZenzPromptBuilder` の上限 25 文字と整合）。
    internal static let maxTopicLength = 25
    /// 変換 1 回あたりに動的ユーザー辞書へ一時注入する最大ユーザー辞書エントリ数。
    internal static let maxUserDictionaryInjectedEntries = 32
    /// 読み 3 文字以上のユーザー辞書エントリ基準コスト。
    internal static let userDictionaryStandardCost: Float = -10.0
    /// 読み 1〜2 文字のユーザー辞書エントリ基準コスト（短読み日常語への干渉抑止）。
    internal static let userDictionaryShortReadingCost: Float = -11.5
    /// 同一読みに複数登録がある場合の 1 件あたり段階コスト差。
    internal static let userDictionarySameReadingStep: Float = -0.05
    /// ユーザー辞書エントリのコスト下限。
    internal static let userDictionaryMinimumCost: Float = -14.5

    /// 単体の全角括弧読みに対して `Space` 変換候補へ補完する対応半角括弧マッピング。
    internal static let standaloneBracketHalfWidthMap: [String: String] = [
        "（": "(",
        "）": ")",
        "｛": "{",
        "｝": "}",
    ]

    /// コンパイル時に Zenzai バックエンド（`Zenzai` / `ZenzaiCPU` Trait）が有効化されているか。
    public static var isZenzaiBackendCompiled: Bool {
        ZenzaiBackendAvailability.isCompiled
    }

    private let converter: KanaKanjiConverter
    private let baseOptions: ConvertRequestOptions
    private let dictionaryLookupBaseOptions: ConvertRequestOptions
    private let zenzaiConfiguration: ZenzaiConfiguration?
    private let dynamicKatakanaConfiguration: DynamicKatakanaVocabularyConfiguration
    private let userDictionaryProvider: (any UserDictionaryProviding)?
    private let clausePostProcessor: any ClausePostProcessor
    private let maxCandidateCount: Int
    private let clauseCandidateLimitValue: Int
    private let lock = NSLock()
    private var isZenzaiDisabledByRuntimeFailure = false

    public init(
        preloadDictionary: Bool = false,
        maxCandidateCount: Int = AzooKeyConverter.defaultMaxCandidateCount,
        clauseCandidateLimit: Int = AzooKeyConverter.defaultClauseCandidateLimit,
        zenzaiConfiguration: ZenzaiConfiguration? = nil,
        clausePostProcessor: any ClausePostProcessor = NoOpClausePostProcessor(),
        dynamicKatakanaConfiguration: DynamicKatakanaVocabularyConfiguration = .default,
        userDictionaryProvider: (any UserDictionaryProviding)? = nil
    ) {
        let clampedCount = max(1, maxCandidateCount)
        let clampedClauseLimit = max(1, clauseCandidateLimit)
        self.maxCandidateCount = clampedCount
        self.clauseCandidateLimitValue = clampedClauseLimit
        self.zenzaiConfiguration = zenzaiConfiguration
        self.dynamicKatakanaConfiguration = dynamicKatakanaConfiguration
        self.userDictionaryProvider = userDictionaryProvider
        self.clausePostProcessor = clausePostProcessor
        self.converter = KanaKanjiConverter.withDefaultDictionary(
            preloadDictionary: preloadDictionary
        )

        // 学習データをディスクへ書き出さず、メモリ完結の構成とする。
        let scratchDirectory = FileManager.default.temporaryDirectory
        self.baseOptions = ConvertRequestOptions(
            N_best: clampedCount,
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: false,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .nothing,
            maxMemoryCount: 0,
            shouldResetMemory: false,
            memoryDirectoryURL: scratchDirectory,
            sharedContainerURL: scratchDirectory,
            textReplacer: .empty,
            specialCandidateProviders: nil,
            zenzaiMode: .off,
            preloadDictionary: preloadDictionary,
            experimentalZenzaiPredictiveInput: false,
            typoCorrectionMode: .disabled,
            metadata: .init(versionString: "SumiFuji")
        )
        // 単文節軽量辞書ルックアップ専用オプション：
        // 特殊候補プロバイダ（日付・時刻・メール・Unicode・バージョン・数値）を空配列で明示停止し、
        // N_best は呼び出し時に必要最小幅（最大 maxDictionaryLookupNBest）へ抑えてラティス探索コストを圧縮する。
        self.dictionaryLookupBaseOptions = ConvertRequestOptions(
            N_best: min(clampedClauseLimit, Self.maxDictionaryLookupNBest),
            requireJapanesePrediction: .disabled,
            requireEnglishPrediction: .disabled,
            keyboardLanguage: .ja_JP,
            englishCandidateInRoman2KanaInput: false,
            fullWidthRomanCandidate: false,
            halfWidthKanaCandidate: false,
            learningType: .nothing,
            maxMemoryCount: 0,
            shouldResetMemory: false,
            memoryDirectoryURL: scratchDirectory,
            sharedContainerURL: scratchDirectory,
            textReplacer: .empty,
            specialCandidateProviders: [],
            zenzaiMode: .off,
            preloadDictionary: preloadDictionary,
            experimentalZenzaiPredictiveInput: false,
            typoCorrectionMode: .disabled,
            metadata: .init(versionString: "SumiFuji")
        )
    }

    /// 実行時のモデルロード失敗等によって Zenzai がフォールバック無効化されているか（診断・テスト用）。
    internal var isZenzaiDisabledForFallback: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isZenzaiDisabledByRuntimeFailure
    }

    /// `KanaKanjiConverter` 内部の Zenzai メモ化キャッシュを明示的に破棄する（ベンチマーク実測用）。
    internal func purgeZenzaiMemoizationCache() {
        lock.lock()
        defer { lock.unlock() }
        converter.purgeZenzaiMemoizationCache()
    }

    /// Zenzai のモデル読み込みおよび初回推論（Metal シェーダ初期化含む）を事前完了させる。
    /// - Returns: モデルのロードと初回推論に成功し Zenzai が利用可能になった場合は `true`、
    ///   Trait 未有効・モデル未配置・破損ファイル等でフォールバックされた場合は `false`。
    @discardableResult
    public func warmUpZenzai() -> Bool {
        guard ZenzaiBackendAvailability.isCompiled,
              let configuredURL = zenzaiConfiguration?.modelURL,
              ZenzaiModelLocator.isReadableModelFile(at: configuredURL) else {
            return false
        }

        lock.lock()
        defer { lock.unlock() }

        guard !isZenzaiDisabledByRuntimeFailure else {
            return false
        }

        let requestOptions = buildRequestOptions(
            for: .empty,
            isDisabledByRuntimeFailure: false
        )
        guard requestOptions.zenzaiMode != .off else {
            return false
        }

        _ = executeConversionLocked(reading: "きょう", options: requestOptions)
        let loadedSuccessfully = (converter.zenzStatus == "load \(configuredURL.absoluteString)")
        if !loadedSuccessfully {
            isZenzaiDisabledByRuntimeFailure = true
        }
        // ダミー推論のメモ化キャッシュを清掃し、実変換へ影響を残さない。
        converter.purgeZenzaiMemoizationCache()
        return loadedSuccessfully
    }

    public func convert(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> [ConversionCandidate] {
        let normalized = Self.normalizeSegments(segments)
        guard !normalized.isEmpty else {
            return []
        }

        let fullReading = normalized.joinedText
        let hasKanaSegment = normalized.contains { segment in
            if case .kana = segment { return true }
            return false
        }
        let hasAlphanumericSegment = normalized.contains { segment in
            if case .alphanumeric = segment { return true }
            return false
        }

        // 英字区間のみの場合は変換エンジンに通さずそのまま保持する。
        if !hasKanaSegment {
            return [ConversionCandidate(text: fullReading, reading: fullReading)]
        }

        // かな区間のみの場合は単一文節上限（clauseCandidateLimit）で全体を一括変換する。
        if !hasAlphanumericSegment {
            let safeContext = context.isSecureField ? .secure : context
            let texts = convertKanaTexts(
                fullReading,
                context: safeContext,
                maxCount: clauseCandidateLimitValue
            )
            let baseCandidates = buildCandidateList(
                from: texts,
                fallbackReading: fullReading,
                limit: clauseCandidateLimitValue
            )
            let prioritized = prioritizeSingleClauseUserDictionaryCandidates(
                in: baseCandidates,
                reading: fullReading,
                maxCount: clauseCandidateLimitValue,
                context: safeContext
            )
            return Self.supplementStandaloneBracketCandidates(
                in: prioritized,
                reading: fullReading
            )
        }

        // かな・英字混在の場合は英字区間を固定保持し、かな区間ごとに分割変換して合成する。
        return convertMixedSegments(normalized, fullReading: fullReading, context: context)
    }

    /// 初回一括変換を実行し、文節分割済み結果（＋オプトイン後処理フック適用済み）を返す。
    public func convertWithClauses(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> InitialConversionResult {
        let safeContext = context.isSecureField ? .secure : context
        let segmentedOutput = convertWithSegmentedCandidatesOutput(segments: segments, context: safeContext)
        let segmentedCandidates = segmentedOutput.candidates
        guard let primary = segmentedCandidates.first else {
            return InitialConversionResult(clauses: [], fullCandidates: [])
        }

        let fullCandidates = segmentedCandidates.map(\.candidate)
        var resolvedClauses = primary.clauses
        if resolvedClauses.count == 1, resolvedClauses[0].kind == .kana {
            var clauseCandidates: [ConversionCandidate]
            if segmentedOutput.usedZenzai, !safeContext.isSecureField {
                let dictionaryCandidates = lookupDictionaryCandidatesInternal(
                    reading: resolvedClauses[0].reading,
                    maxCount: clauseCandidateLimitValue,
                    allowUserDictionary: true
                )
                clauseCandidates = Self.mergeSupplementaryCandidates(
                    primary: fullCandidates,
                    supplementary: dictionaryCandidates,
                    reading: resolvedClauses[0].reading,
                    maxCount: clauseCandidateLimitValue,
                    protectedPrimaryCount: segmentedOutput.protectedPrimaryCount
                )
            } else {
                clauseCandidates = fullCandidates
            }
            resolvedClauses[0] = ClauseSegmenter.makeFallbackSingleClause(
                reading: resolvedClauses[0].reading,
                surface: resolvedClauses[0].originalSurface,
                fullCandidates: clauseCandidates
            )
        }

        let postProcessed = ClausePostProcessorRunner.apply(
            processor: clausePostProcessor,
            clauses: resolvedClauses,
            inputContext: safeContext,
            fullReading: primary.candidate.reading,
            dictionaryLookup: self
        )
        return InitialConversionResult(clauses: postProcessed, fullCandidates: fullCandidates)
    }

    /// 注目文節の単一かな読みを合成済み文脈で再変換する。
    /// Zenzai ON 時は Zenzai 上位保護枠（1〜2 件）の直後に軽量辞書専用セッション（`lookupDictionaryCandidates`）の
    /// 候補を重複排除して差し込み、その後ろへ Zenzai 側の残余候補を配置する。
    public func reconvertClause(
        reading: String,
        context: InputContext = .empty
    ) -> [ConversionCandidate] {
        guard !reading.isEmpty else {
            return []
        }

        let safeContext = context.isSecureField ? .secure : context
        let rawResult = convertKanaRawCandidatesWithZenzaiStatus(
            reading,
            context: safeContext,
            maxCount: clauseCandidateLimitValue
        )
        let primaryTexts: [String]
        if rawResult.candidates.isEmpty {
            primaryTexts = Self.fallbackFullTexts(for: reading, maxCount: clauseCandidateLimitValue)
        } else {
            primaryTexts = rawResult.candidates.map(\.text)
        }

        guard rawResult.usedZenzai else {
            let baseCandidates = buildCandidateList(
                from: primaryTexts,
                fallbackReading: reading,
                limit: clauseCandidateLimitValue
            )
            let prioritized = prioritizeSingleClauseUserDictionaryCandidates(
                in: baseCandidates,
                reading: reading,
                maxCount: clauseCandidateLimitValue,
                context: safeContext
            )
            return Self.supplementStandaloneBracketCandidates(
                in: prioritized,
                reading: reading
            )
        }

        let primaryCandidates = primaryTexts.map { ConversionCandidate(text: $0, reading: reading) }
        let dictionaryCandidates = lookupDictionaryCandidatesInternal(
            reading: reading,
            maxCount: clauseCandidateLimitValue,
            allowUserDictionary: !safeContext.isSecureField
        )
        let merged = Self.mergeSupplementaryCandidates(
            primary: primaryCandidates,
            supplementary: dictionaryCandidates,
            reading: reading,
            maxCount: clauseCandidateLimitValue,
            protectedPrimaryCount: baseZenzaiProtectedPrimaryCount
        )
        let prioritized = prioritizeSingleClauseUserDictionaryCandidates(
            in: merged,
            reading: reading,
            maxCount: clauseCandidateLimitValue,
            context: safeContext
        )
        return Self.supplementStandaloneBracketCandidates(
            in: prioritized,
            reading: reading
        )
    }

    /// プライマリ候補（Zenzai 結果等）の先頭 `protectedPrimaryCount` 件を保護した直後に
    /// 補助候補（軽量辞書候補等）を差し込み、その後ろへプライマリ残余候補を重複排除して結合する。
    /// - 保護枠内の候補順序（特に先頭の 1 位）は一切変更しない。
    /// - `maxCount` 上限内へ収めつつ、元の未変換読み `reading` および単体括弧の半角候補は上限到達時も欠落させない。
    internal static func mergeSupplementaryCandidates(
        primary: [ConversionCandidate],
        supplementary: [ConversionCandidate],
        reading: String,
        maxCount: Int,
        protectedPrimaryCount: Int = defaultZenzaiProtectedPrimaryCount
    ) -> [ConversionCandidate] {
        let effectiveLimit = max(1, maxCount)
        let protectedLimit = min(max(0, protectedPrimaryCount), effectiveLimit)
        var merged: [ConversionCandidate] = []
        merged.reserveCapacity(min(effectiveLimit + 2, primary.count + supplementary.count + 2))
        var seen = Set<String>()

        @discardableResult
        func appendCandidate(_ candidate: ConversionCandidate) -> Bool {
            guard !candidate.text.isEmpty, seen.insert(candidate.text).inserted else {
                return false
            }
            merged.append(ConversionCandidate(text: candidate.text, reading: reading))
            return true
        }

        // 1. プライマリ上位保護枠（ユーザー辞書完全一致枠＋Zenzai 上位候補）を一意件数ベースで保護する。
        var remainingPrimaryStart = primary.startIndex
        if protectedLimit > 0 {
            for index in primary.indices {
                remainingPrimaryStart = primary.index(after: index)
                if appendCandidate(primary[index]), merged.count >= protectedLimit {
                    break
                }
            }
        }

        // 2. 軽量辞書候補（BOS 連接ありの自然な順位）を保護枠直後へ差し込む。
        if merged.count < effectiveLimit {
            for candidate in supplementary {
                if appendCandidate(candidate), merged.count >= effectiveLimit {
                    break
                }
            }
        }

        // 3. プライマリ側の残余候補（特殊候補・動的カタカナ語等）を重複排除しつつ末尾へ救済する。
        if merged.count < effectiveLimit, remainingPrimaryStart < primary.endIndex {
            for candidate in primary[remainingPrimaryStart...] {
                if appendCandidate(candidate), merged.count >= effectiveLimit {
                    break
                }
            }
        }

        // 4. 上限到達時でも元の未変換読みおよび単体括弧の半角候補は必ず選択可能に保つ。
        if !reading.isEmpty, seen.insert(reading).inserted {
            merged.append(ConversionCandidate(text: reading, reading: reading))
        }
        if let halfWidthBracket = standaloneBracketHalfWidthMap[reading],
           seen.insert(halfWidthBracket).inserted {
            merged.append(ConversionCandidate(text: halfWidthBracket, reading: reading))
        }
        return merged
    }

    /// 読みが単体の全角括弧（`（` `）` `｛` `｝`）と完全一致する場合、対応する半角括弧候補を重複なく補完する。
    internal static func supplementStandaloneBracketCandidates(
        in candidates: [ConversionCandidate],
        reading: String
    ) -> [ConversionCandidate] {
        guard let halfWidthBracket = standaloneBracketHalfWidthMap[reading],
              !candidates.contains(where: { $0.text == halfWidthBracket }) else {
            return candidates
        }
        var supplemented = candidates
        supplemented.append(ConversionCandidate(text: halfWidthBracket, reading: reading))
        return supplemented
    }

    /// 読みが単体の全角括弧（`（` `）` `｛` `｝`）と完全一致する場合、文節不変条件を保ったまま対応する半角括弧の文節候補を重複なく補完する。
    internal static func supplementStandaloneBracketSegmentedCandidates(
        in candidates: [SegmentedCandidate],
        reading: String
    ) -> [SegmentedCandidate] {
        guard let halfWidthBracket = standaloneBracketHalfWidthMap[reading],
              !candidates.contains(where: { $0.candidate.text == halfWidthBracket }) else {
            return candidates
        }
        let bracketCandidate = ConversionCandidate(text: halfWidthBracket, reading: reading)
        let bracketClause = ConversionClause(
            reading: reading,
            originalSurface: halfWidthBracket,
            kind: .kana,
            candidates: [bracketCandidate],
            selectedIndex: 0,
            candidatesState: .initialOnly
        )
        var supplemented = candidates
        supplemented.append(SegmentedCandidate(candidate: bracketCandidate, clauses: [bracketClause]))
        return supplemented
    }

    /// 軽量辞書（Zenzai オフ・文脈なし）で単文節の同音候補を取得する（Step 3-3 / Phase 4B 後処理フック用）。
    public func lookupDictionaryCandidates(
        reading: String,
        maxCount: Int = 10
    ) -> [ConversionCandidate] {
        lookupDictionaryCandidatesInternal(
            reading: reading,
            maxCount: maxCount,
            allowUserDictionary: true
        )
    }

    private func lookupDictionaryCandidatesInternal(
        reading: String,
        maxCount: Int,
        allowUserDictionary: Bool
    ) -> [ConversionCandidate] {
        lookupDictionaryCandidatesWithMorphemesInternal(
            reading: reading,
            maxCount: maxCount,
            allowUserDictionary: allowUserDictionary
        ).map(\.candidate)
    }

    /// 軽量辞書（Zenzai オフ・文脈なし）で形態素品詞情報（CID/MID）付きの単文節同音候補を取得する。
    /// 専用の一時セッションで実行し、`stopComposition()` による Zenzai セッション終了呼び出しを回避する。
    public func lookupDictionaryCandidatesWithMorphemes(
        reading: String,
        maxCount: Int = 10
    ) -> [ClauseDictionaryCandidate] {
        lookupDictionaryCandidatesWithMorphemesInternal(
            reading: reading,
            maxCount: maxCount,
            allowUserDictionary: true
        )
    }

    internal func lookupDictionaryCandidatesWithMorphemesInternal(
        reading: String,
        maxCount: Int,
        allowUserDictionary: Bool
    ) -> [ClauseDictionaryCandidate] {
        guard !reading.isEmpty else {
            return []
        }
        let clampedMax = max(1, maxCount)
        let userElements = allowUserDictionary
            ? makeUserDictionaryElements(for: reading)
            : []

        lock.lock()
        let execution = executeDictionaryLookupLocked(
            reading: reading,
            maxCount: clampedMax,
            userDictionaryElements: userElements
        )
        lock.unlock()

        let rawCandidates = Self.extractFullInputCandidates(
            from: execution.mainResults,
            for: execution.composingText,
            maxCount: clampedMax
        )

        var results: [ClauseDictionaryCandidate] = []
        results.reserveCapacity(clampedMax + 1)
        var seen = Set<String>()

        if rawCandidates.isEmpty {
            let fallbackTexts = Self.fallbackFullTexts(for: reading, maxCount: clampedMax)
            for text in fallbackTexts where !text.isEmpty && seen.insert(text).inserted {
                results.append(
                    ClauseDictionaryCandidate(
                        candidate: ConversionCandidate(text: text, reading: reading),
                        morphemes: []
                    )
                )
                if results.count >= clampedMax {
                    break
                }
            }
        } else {
            for raw in rawCandidates {
                let text = raw.text
                guard !text.isEmpty, seen.insert(text).inserted else {
                    continue
                }
                let morphemes = raw.data.map { element in
                    ClauseMorphemeInfo(
                        word: element.word,
                        ruby: element.ruby,
                        lcid: element.lcid,
                        rcid: element.rcid,
                        mid: element.mid
                    )
                }
                results.append(
                    ClauseDictionaryCandidate(
                        candidate: ConversionCandidate(text: text, reading: reading),
                        morphemes: morphemes
                    )
                )
                if results.count >= clampedMax {
                    break
                }
            }
        }

        if allowUserDictionary {
            let exactMatches = makeUserDictionaryExactMatches(for: reading)
            results = Self.insertMissingExactUserDictionaryMorphemeCandidates(
                into: results,
                exactMatches: exactMatches,
                reading: reading,
                maxCount: clampedMax
            )
            seen = Set(results.map(\.text))
        }

        // 元の未変換文字列をフォールバック候補として選択可能に保つ（buildCandidateList と同一契約）。
        if seen.insert(reading).inserted {
            results.append(
                ClauseDictionaryCandidate(
                    candidate: ConversionCandidate(text: reading, reading: reading),
                    morphemes: []
                )
            )
        }

        return results
    }

    internal var candidateLimit: Int {
        maxCandidateCount
    }

    internal var clauseCandidateLimit: Int {
        clauseCandidateLimitValue
    }

    private var baseZenzaiProtectedPrimaryCount: Int {
        zenzaiConfiguration?.requestRichCandidates == true
            ? Self.richZenzaiProtectedPrimaryCount
            : Self.defaultZenzaiProtectedPrimaryCount
    }

    /// 単一かな読み全体と完全一致するユーザー辞書語を第 1 候補へ優先配置し、元の 1 位以降を直後へ保持する。
    /// 機密入力欄（`context.isSecureField == true`）では完全にバイパスする。
    internal func prioritizeSingleClauseUserDictionaryCandidates(
        in candidates: [ConversionCandidate],
        reading: String,
        maxCount: Int,
        context: InputContext
    ) -> [ConversionCandidate] {
        guard !context.isSecureField, !reading.isEmpty else {
            return candidates
        }
        let exactMatches = makeUserDictionaryExactMatches(for: reading)
        guard !exactMatches.isEmpty else {
            return candidates
        }
        return Self.prioritizeExactUserDictionaryCandidates(
            in: candidates,
            exactMatches: exactMatches,
            reading: reading,
            maxCount: maxCount
        )
    }

    /// 単一かな読み全体と完全一致するユーザー辞書語を単一文節の第 1 候補として先頭配置し、元の候補列を直後へ保持する。
    /// 機密入力欄（`context.isSecureField == true`）では完全にバイパスする。
    internal func prioritizeSingleClauseUserDictionarySegmentedCandidates(
        in candidates: [SegmentedCandidate],
        reading: String,
        maxCount: Int,
        context: InputContext
    ) -> [SegmentedCandidate] {
        guard !context.isSecureField, !reading.isEmpty else {
            return candidates
        }
        let exactMatches = makeUserDictionaryExactMatches(for: reading)
        guard !exactMatches.isEmpty else {
            return candidates
        }
        return Self.prioritizeExactUserDictionarySegmentedCandidates(
            in: candidates,
            exactMatches: exactMatches,
            reading: reading,
            maxCount: maxCount
        )
    }

    // MARK: - ユーザー辞書コスト・優先配置・補完ロジック（テストから直接検証可能）

    internal static func userDictionaryCost(readingLength: Int, sameReadingIndex: Int) -> Float {
        let base = readingLength >= 3 ? userDictionaryStandardCost : userDictionaryShortReadingCost
        let adjusted = base + userDictionarySameReadingStep * Float(max(0, sameReadingIndex))
        return max(userDictionaryMinimumCost, adjusted)
    }

    internal static func prioritizeExactUserDictionaryCandidates(
        in candidates: [ConversionCandidate],
        exactMatches: [UserDictionaryEntry],
        reading: String,
        maxCount: Int
    ) -> [ConversionCandidate] {
        guard !exactMatches.isEmpty, !reading.isEmpty else {
            return candidates
        }

        let effectiveLimit = max(1, maxCount)
        var result: [ConversionCandidate] = []
        result.reserveCapacity(min(effectiveLimit + 1, exactMatches.count + candidates.count + 1))
        var seen = Set<String>()

        // 完全一致するユーザー辞書語を登録順で先頭へ重複排除配置する。
        for entry in exactMatches {
            if result.count >= effectiveLimit {
                break
            }
            if !entry.word.isEmpty && seen.insert(entry.word).inserted {
                result.append(ConversionCandidate(text: entry.word, reading: reading))
            }
        }

        // 元の第 1 候補以降を直後へ順序維持のまま詰める。
        for candidate in candidates {
            if result.count >= effectiveLimit {
                break
            }
            if !candidate.text.isEmpty && seen.insert(candidate.text).inserted {
                result.append(ConversionCandidate(text: candidate.text, reading: reading))
            }
        }

        if seen.insert(reading).inserted {
            result.append(ConversionCandidate(text: reading, reading: reading))
        }
        return result
    }

    internal static func prioritizeExactUserDictionarySegmentedCandidates(
        in candidates: [SegmentedCandidate],
        exactMatches: [UserDictionaryEntry],
        reading: String,
        maxCount: Int
    ) -> [SegmentedCandidate] {
        guard !exactMatches.isEmpty, !reading.isEmpty else {
            return candidates
        }

        let effectiveLimit = max(1, maxCount)
        var result: [SegmentedCandidate] = []
        result.reserveCapacity(min(effectiveLimit + 1, exactMatches.count + candidates.count + 1))
        var seen = Set<String>()

        // 完全一致するユーザー辞書語を単一文節の第 1 候補群として登録順で先頭配置する。
        // 元のベース変換器が複数文節へ誤分割していた場合でも単一文節として救済する。
        for entry in exactMatches {
            if result.count >= effectiveLimit {
                break
            }
            if !entry.word.isEmpty && seen.insert(entry.word).inserted {
                let candidate = ConversionCandidate(text: entry.word, reading: reading)
                let clause = ConversionClause(
                    reading: reading,
                    originalSurface: entry.word,
                    kind: .kana,
                    candidates: [candidate],
                    selectedIndex: 0,
                    candidatesState: .initialOnly
                )
                result.append(SegmentedCandidate(candidate: candidate, clauses: [clause]))
            }
        }

        // 元の第 1 候補以降を直後へ順序維持のまま詰める。
        for segmented in candidates {
            if result.count >= effectiveLimit {
                break
            }
            if !segmented.candidate.text.isEmpty && seen.insert(segmented.candidate.text).inserted {
                result.append(segmented)
            }
        }

        if seen.insert(reading).inserted {
            let fallbackCandidate = ConversionCandidate(text: reading, reading: reading)
            let fallbackClause = ConversionClause(
                reading: reading,
                originalSurface: reading,
                kind: .kana,
                candidates: [fallbackCandidate],
                selectedIndex: 0,
                candidatesState: .initialOnly
            )
            result.append(SegmentedCandidate(candidate: fallbackCandidate, clauses: [fallbackClause]))
        }
        return result
    }

    internal static func insertMissingExactUserDictionaryMorphemeCandidates(
        into candidates: [ClauseDictionaryCandidate],
        exactMatches: [UserDictionaryEntry],
        reading: String,
        maxCount: Int
    ) -> [ClauseDictionaryCandidate] {
        guard !candidates.isEmpty, !exactMatches.isEmpty else {
            return candidates
        }

        let effectiveLimit = max(1, maxCount)
        let existingTexts = Set(candidates.map(\.text))
        let missing = exactMatches.filter { !existingTexts.contains($0.word) }
        guard !missing.isEmpty else {
            return candidates
        }

        var result: [ClauseDictionaryCandidate] = []
        result.reserveCapacity(min(effectiveLimit + 1, candidates.count + missing.count + 1))
        var seen = Set<String>()

        // 1 位は絶対に動かさない。
        let first = candidates[0]
        if !first.text.isEmpty && seen.insert(first.text).inserted {
            result.append(first)
        }

        // 漏れた完全一致ユーザー辞書語を品詞 CID/MID 付きで 2 位以降へ補完する。
        for entry in missing {
            if result.count >= effectiveLimit {
                break
            }
            if !entry.word.isEmpty && seen.insert(entry.word).inserted {
                let morpheme = ClauseMorphemeInfo(
                    word: entry.word,
                    ruby: entry.katakanaReading,
                    lcid: entry.partOfSpeech.cid,
                    rcid: entry.partOfSpeech.cid,
                    mid: entry.partOfSpeech.mid
                )
                result.append(
                    ClauseDictionaryCandidate(
                        candidate: ConversionCandidate(text: entry.word, reading: reading),
                        morphemes: [morpheme]
                    )
                )
            }
        }

        for candidate in candidates.dropFirst() {
            if result.count >= effectiveLimit {
                break
            }
            if !candidate.text.isEmpty && seen.insert(candidate.text).inserted {
                result.append(candidate)
            }
        }
        return result
    }

    /// 全文候補とそれぞれに対応する文節列・Zenzai 使用有無を生成する（`ContextRerankingConverter` のリランク連携用）。
    internal func convertWithSegmentedCandidatesOutput(
        segments: [CompositionSegment],
        context: InputContext
    ) -> SegmentedConversionOutput {
        let normalized = Self.normalizeSegments(segments)
        guard !normalized.isEmpty else {
            return SegmentedConversionOutput(candidates: [], usedZenzai: false)
        }

        let safeContext = context.isSecureField ? .secure : context
        let fullReading = normalized.joinedText
        let hasKanaSegment = normalized.contains { segment in
            if case .kana = segment { return true }
            return false
        }
        let hasAlphanumericSegment = normalized.contains { segment in
            if case .alphanumeric = segment { return true }
            return false
        }

        if !hasKanaSegment {
            let candidate = ConversionCandidate(text: fullReading, reading: fullReading)
            return SegmentedConversionOutput(
                candidates: [SegmentedCandidate(candidate: candidate, clauses: [.fixedAlphanumeric(fullReading)])],
                usedZenzai: false
            )
        }

        if !hasAlphanumericSegment {
            return convertKanaSegmentedCandidatesOutput(
                fullReading,
                context: safeContext,
                prioritizeExactUserDictionary: true,
                allowExpandedSingleClauseLimit: true
            )
        }

        return convertMixedSegmentedCandidatesOutput(normalized, fullReading: fullReading, context: safeContext)
    }

    // MARK: - Zenzai オプション構築（テストから直接検証可能な純粋ロジック）

    internal static func resolveZenzaiMode(
        configuration: ZenzaiConfiguration?,
        context: InputContext,
        isBackendCompiled: Bool = ZenzaiBackendAvailability.isCompiled,
        isDisabledByRuntimeFailure: Bool = false,
        fileExistsValidator: (URL) -> Bool = { ZenzaiModelLocator.isReadableModelFile(at: $0) }
    ) -> ConvertRequestOptions.ZenzaiMode {
        // 機密入力欄では最優先で Zenzai 文脈推論自体を完全にバイパスする。
        guard !context.isSecureField else {
            return .off
        }

        guard isBackendCompiled,
              !isDisabledByRuntimeFailure,
              let configuration,
              fileExistsValidator(configuration.modelURL) else {
            return .off
        }

        let leftSideContext = ContextTextExtractor.trimPreceding(
            context.precedingText,
            maxLength: configuration.maxLeftContextLength,
            alignToSentenceBoundary: true
        )

        let versionDependentMode: ConvertRequestOptions.ZenzaiVersionDependentMode
        switch configuration.modelVersion {
        case .v2:
            versionDependentMode = .v2(
                .init(
                    profile: configuration.profile,
                    leftSideContext: leftSideContext,
                    maxLeftSideContextLength: configuration.maxLeftContextLength
                )
            )
        case .v3:
            let rightSideContext: String?
            if configuration.enableRightSideContext
                && (!context.isHistoryFallback || context.hasSessionFollowingContext) {
                rightSideContext = ContextTextExtractor.trimFollowing(
                    context.followingText,
                    maxLength: configuration.maxRightContextLength
                )
            } else {
                rightSideContext = nil
            }

            let topic: String?
            if configuration.enableWindowTitleAsTopic {
                topic = ContextTextExtractor.trimWindowTitle(
                    context.windowTitle,
                    maxLength: maxTopicLength
                )
            } else {
                topic = nil
            }

            versionDependentMode = .v3(
                .init(
                    profile: configuration.profile,
                    topic: topic,
                    style: configuration.style,
                    preference: configuration.preference,
                    leftSideContext: leftSideContext,
                    rightSideContext: rightSideContext,
                    maxLeftSideContextLength: configuration.maxLeftContextLength,
                    maxRightSideContextLength: configuration.maxRightContextLength,
                    enableAlignmentSeparator: configuration.enableAlignmentSeparator
                )
            )
        }

        return .on(
            weight: configuration.modelURL,
            inferenceLimit: configuration.inferenceLimit,
            requestRichCandidates: configuration.requestRichCandidates,
            personalizationMode: nil,
            versionDependentMode: versionDependentMode
        )
    }

    internal func makeRequestOptions(for context: InputContext) -> ConvertRequestOptions {
        lock.lock()
        let disabled = isZenzaiDisabledByRuntimeFailure
        lock.unlock()
        return buildRequestOptions(for: context, isDisabledByRuntimeFailure: disabled)
    }

    private func buildRequestOptions(
        for context: InputContext,
        isDisabledByRuntimeFailure: Bool
    ) -> ConvertRequestOptions {
        var options = baseOptions
        options.zenzaiMode = Self.resolveZenzaiMode(
            configuration: zenzaiConfiguration,
            context: context,
            isDisabledByRuntimeFailure: isDisabledByRuntimeFailure
        )
        return options
    }

    // MARK: - 内部変換処理

    private enum ResolvedSegment {
        case fixed(String)
        case kanaCandidates([String])

        var primaryText: String {
            switch self {
            case .fixed(let value):
                return value
            case .kanaCandidates(let candidates):
                return candidates.first ?? ""
            }
        }
    }

    private func convertMixedSegments(
        _ segments: [CompositionSegment],
        fullReading: String,
        context: InputContext
    ) -> [ConversionCandidate] {
        var accumulatedPrefix = ""
        let resolvedSegments: [ResolvedSegment] = segments.map { segment in
            switch segment {
            case .alphanumeric(let text):
                if !context.isSecureField {
                    accumulatedPrefix += text
                }
                return .fixed(text)
            case .kana(let reading):
                let segmentContext = Self.segmentContext(
                    baseContext: context,
                    accumulatedPrefix: accumulatedPrefix
                )
                let candidates = convertKanaTexts(reading, context: segmentContext)
                let resolved = candidates.isEmpty ? [reading] : candidates
                if !context.isSecureField {
                    accumulatedPrefix += resolved.first ?? reading
                }
                return .kanaCandidates(resolved)
            }
        }

        var combinedTexts: [String] = []
        var seen = Set<String>()

        func appendIfUnique(_ text: String) {
            guard !text.isEmpty, seen.insert(text).inserted else {
                return
            }
            combinedTexts.append(text)
        }

        // 第1候補: 各かな区間の第1候補と固定英字区間を連結する。
        let baseParts = resolvedSegments.map(\.primaryText)
        appendIfUnique(baseParts.joined())

        // 第2候補以降: 各かな区間の代替候補を1区間ずつ差し替えて候補数爆発を防ぎつつ生成する。
        let maxAlternativesPerSegment = max(1, min(5, maxCandidateCount))
        for (segmentIndex, resolved) in resolvedSegments.enumerated() {
            guard case .kanaCandidates(let candidates) = resolved, candidates.count > 1 else {
                continue
            }
            let alternativeLimit = min(candidates.count, maxAlternativesPerSegment)
            for candidateIndex in 1..<alternativeLimit {
                if combinedTexts.count >= maxCandidateCount {
                    break
                }
                var parts = baseParts
                parts[segmentIndex] = candidates[candidateIndex]
                appendIfUnique(parts.joined())
            }
            if combinedTexts.count >= maxCandidateCount {
                break
            }
        }

        return buildCandidateList(from: combinedTexts, fallbackReading: fullReading)
    }

    private static func segmentContext(
        baseContext: InputContext,
        accumulatedPrefix: String
    ) -> InputContext {
        if baseContext.isSecureField {
            return .secure
        }
        guard !accumulatedPrefix.isEmpty else {
            return baseContext
        }
        let mergedPreceding = (baseContext.precedingText ?? "") + accumulatedPrefix
        return InputContext(
            appName: baseContext.appName,
            bundleIdentifier: baseContext.bundleIdentifier,
            windowTitle: baseContext.windowTitle,
            precedingText: mergedPreceding,
            followingText: baseContext.followingText,
            isSecureField: false,
            isHistoryFallback: baseContext.isHistoryFallback,
            hasSessionFollowingContext: baseContext.hasSessionFollowingContext
        )
    }

    internal static func consumedCharacterCount(of composingCount: ComposingCount) -> Int? {
        switch composingCount {
        case .inputCount(let count), .surfaceCount(let count):
            guard count >= 0 else {
                return nil
            }
            return count
        case .composite(let lhs, let rhs):
            guard let leftCount = consumedCharacterCount(of: lhs),
                  let rightCount = consumedCharacterCount(of: rhs) else {
                return nil
            }
            let (sum, overflow) = leftCount.addingReportingOverflow(rightCount)
            return overflow ? nil : sum
        }
    }

    /// 候補が `composingText` の入力読み全体を過不足なく消費しているかを判定する。
    internal static func consumesEntireInput(
        _ composingCount: ComposingCount,
        for composingText: ComposingText
    ) -> Bool {
        guard !composingText.isEmpty else {
            return false
        }

        let targetCount = composingText.convertTarget.count
        let isIdentityDirectInput = composingText.input.count == targetCount
            && composingText.input.allSatisfy { element in
                guard element.inputStyle == .direct else {
                    return false
                }
                if case .character = element.piece {
                    return true
                }
                return false
            }

        if isIdentityDirectInput {
            return consumedCharacterCount(of: composingCount) == targetCount
        }

        var remaining = composingText
        guard applyComposingCountSafely(composingCount, to: &remaining) else {
            return false
        }
        return remaining.isEmpty && remaining.input.isEmpty
    }

    /// 変換結果から入力読み全体を消費する `Candidate`（`data` 付き）のみを元順位のまま抽出する。
    internal static func extractFullInputCandidates(
        from candidates: [Candidate],
        for composingText: ComposingText,
        maxCount: Int
    ) -> [Candidate] {
        let clampedMaxCount = max(1, maxCount)
        var filtered: [Candidate] = []
        var seen = Set<String>()

        for candidate in candidates {
            guard candidate.inputable,
                  consumesEntireInput(candidate.composingCount, for: composingText) else {
                continue
            }
            let text = candidate.text
            guard !text.isEmpty, seen.insert(text).inserted else {
                continue
            }
            filtered.append(candidate)
            if filtered.count >= clampedMaxCount {
                break
            }
        }
        return filtered
    }

    /// 変換結果から入力読み全体を消費する候補テキストのみを元順位のまま抽出する。
    /// 全読みカバー候補が 1 件も存在しない場合は、後半欠落を防ぐため元の読みおよび全角カタカナへ安全にフォールバックする。
    internal static func extractFullInputCandidateTexts(
        from candidates: [Candidate],
        for composingText: ComposingText,
        fallbackReading: String,
        maxCount: Int
    ) -> [String] {
        let clampedMaxCount = max(1, maxCount)
        let filtered = extractFullInputCandidates(
            from: candidates,
            for: composingText,
            maxCount: clampedMaxCount
        )
        if filtered.isEmpty {
            return fallbackFullTexts(for: fallbackReading, maxCount: clampedMaxCount)
        }
        return filtered.map(\.text)
    }

    internal static func fallbackFullTexts(for reading: String, maxCount: Int) -> [String] {
        guard !reading.isEmpty else {
            return []
        }
        let clampedMaxCount = max(1, maxCount)
        var results: [String] = [reading]
        if clampedMaxCount > 1 {
            let katakana = CharacterTransformer.toFullWidthKatakana(reading)
            if !katakana.isEmpty && katakana != reading {
                results.append(katakana)
            }
        }
        return results
    }

    private static func applyComposingCountSafely(
        _ composingCount: ComposingCount,
        to remaining: inout ComposingText
    ) -> Bool {
        switch composingCount {
        case .inputCount(let count):
            guard count >= 0, count <= remaining.input.count else {
                return false
            }
            if count > 0 {
                remaining.prefixComplete(composingCount: .inputCount(count))
            }
            return true
        case .surfaceCount(let count):
            guard count >= 0, count <= remaining.convertTarget.count else {
                return false
            }
            if count > 0 {
                remaining.prefixComplete(composingCount: .surfaceCount(count))
            }
            return true
        case .composite(let lhs, let rhs):
            return applyComposingCountSafely(lhs, to: &remaining)
                && applyComposingCountSafely(rhs, to: &remaining)
        }
    }

    private func convertKanaRawCandidates(
        _ reading: String,
        context: InputContext,
        maxCount: Int
    ) -> [Candidate] {
        convertKanaRawCandidatesWithZenzaiStatus(reading, context: context, maxCount: maxCount).candidates
    }

    private struct DynamicDictionaryEntryKey: Hashable {
        let word: String
        let katakanaReading: String
    }

    private func makeUserDictionaryExactMatches(for reading: String) -> [UserDictionaryEntry] {
        guard let userDictionaryProvider, !reading.isEmpty else {
            return []
        }
        let index = userDictionaryProvider.currentIndex()
        guard !index.isEmpty else {
            return []
        }
        let katakanaInput = CharacterTransformer.toFullWidthKatakana(
            reading.precomposedStringWithCanonicalMapping
        )
        return index.exactMatches(forKatakanaReading: katakanaInput)
    }

    private func makeUserDictionaryElements(for reading: String) -> [DicdataElement] {
        guard let userDictionaryProvider, !reading.isEmpty else {
            return []
        }
        let index = userDictionaryProvider.currentIndex()
        guard !index.isEmpty else {
            return []
        }
        let katakanaInput = CharacterTransformer.toFullWidthKatakana(
            reading.precomposedStringWithCanonicalMapping
        )
        let matches = index.matchingEntries(
            forKatakanaReading: katakanaInput,
            maxCount: Self.maxUserDictionaryInjectedEntries
        )
        guard !matches.isEmpty else {
            return []
        }
        return matches.map { match in
            let entry = match.entry
            let cost = Self.userDictionaryCost(
                readingLength: entry.katakanaReading.count,
                sameReadingIndex: match.sameReadingIndex
            )
            return DicdataElement(
                word: entry.word,
                ruby: entry.katakanaReading,
                cid: entry.partOfSpeech.cid,
                mid: entry.partOfSpeech.mid,
                value: PValue(cost)
            )
        }
    }

    /// ユーザー辞書（最大 32 件）と周囲文脈由来動的カタカナ辞書（最大 16 件）を統合構築する。
    /// 同一 `(word, katakanaReading)` 重複時はユーザー辞書側を優先し、機密入力欄では常に空配列を返す。
    internal func buildCombinedDynamicElements(
        for reading: String,
        context safeContext: InputContext
    ) -> [DicdataElement] {
        guard !safeContext.isSecureField, !reading.isEmpty else {
            return []
        }

        let userElements = makeUserDictionaryElements(for: reading)
        let katakanaEntries: [DynamicKatakanaEntry]
        if dynamicKatakanaConfiguration.isEnabled {
            katakanaEntries = ContextKatakanaExtractor.extractMatching(
                from: safeContext,
                forReading: reading,
                configuration: dynamicKatakanaConfiguration
            )
        } else {
            katakanaEntries = []
        }

        if userElements.isEmpty && katakanaEntries.isEmpty {
            return []
        }
        if katakanaEntries.isEmpty {
            return userElements
        }

        var combined: [DicdataElement] = []
        combined.reserveCapacity(userElements.count + katakanaEntries.count)
        var seenUserKeys = Set<DynamicDictionaryEntryKey>()
        seenUserKeys.reserveCapacity(userElements.count)

        for element in userElements {
            combined.append(element)
            seenUserKeys.insert(
                DynamicDictionaryEntryKey(word: element.word, katakanaReading: element.ruby)
            )
        }

        for entry in katakanaEntries {
            let key = DynamicDictionaryEntryKey(
                word: entry.word,
                katakanaReading: entry.katakanaReading
            )
            guard !seenUserKeys.contains(key) else {
                continue
            }
            combined.append(
                DicdataElement(
                    word: entry.word,
                    ruby: entry.katakanaReading,
                    cid: CIDData.固有名詞.cid,
                    mid: MIDData.一般.mid,
                    value: PValue(entry.value)
                )
            )
        }
        return combined
    }

    private func convertKanaRawCandidatesWithZenzaiStatus(
        _ reading: String,
        context: InputContext,
        maxCount: Int
    ) -> (candidates: [Candidate], usedZenzai: Bool) {
        guard !reading.isEmpty else {
            return ([], false)
        }

        let safeContext = context.isSecureField ? .secure : context
        let dynamicElements = buildCombinedDynamicElements(for: reading, context: safeContext)

        lock.lock()
        defer { lock.unlock() }

        let injectedDynamicDictionary = !dynamicElements.isEmpty
        if injectedDynamicDictionary {
            converter.importDynamicUserDictionary(dynamicElements)
        }
        defer {
            if injectedDynamicDictionary {
                converter.importDynamicUserDictionary([])
            }
        }

        let requestOptions = buildRequestOptions(
            for: safeContext,
            isDisabledByRuntimeFailure: isZenzaiDisabledByRuntimeFailure
        )
        let requestedZenzai = (requestOptions.zenzaiMode != .off)
        var usedZenzai = requestedZenzai

        var execution = executeConversionLocked(reading: reading, options: requestOptions)

        // 破損モデル等で Zenzai ロードに失敗した場合は通常変換へ完全フォールバックする。
        // AzooKeyKanaKanjiConverter の `processResult` は `zenzaiMode.enabled == true` のまま
        // だと先頭5件のソートを省略するため、`.off` で再変換して通常候補順を保証する。
        if requestedZenzai,
           let configuredURL = zenzaiConfiguration?.modelURL,
           converter.zenzStatus != "load \(configuredURL.absoluteString)" {
            isZenzaiDisabledByRuntimeFailure = true
            usedZenzai = false
            execution = executeConversionLocked(reading: reading, options: baseOptions)
        }

        let candidates = Self.extractFullInputCandidates(
            from: execution.result.mainResults,
            for: execution.composingText,
            maxCount: max(1, maxCount)
        )
        return (candidates, usedZenzai)
    }

    private func convertKanaTexts(
        _ reading: String,
        context: InputContext,
        maxCount: Int? = nil
    ) -> [String] {
        let effectiveMaxCount = max(1, maxCount ?? maxCandidateCount)
        let rawCandidates = convertKanaRawCandidates(
            reading,
            context: context,
            maxCount: effectiveMaxCount
        )
        if rawCandidates.isEmpty {
            return Self.fallbackFullTexts(for: reading, maxCount: effectiveMaxCount)
        }
        return rawCandidates.map(\.text)
    }

    private func convertKanaSegmentedCandidatesOutput(
        _ reading: String,
        context: InputContext,
        prioritizeExactUserDictionary: Bool = false,
        allowExpandedSingleClauseLimit: Bool = false
    ) -> SegmentedConversionOutput {
        let exactMatches: [UserDictionaryEntry]
        if prioritizeExactUserDictionary, !context.isSecureField, !reading.isEmpty {
            exactMatches = makeUserDictionaryExactMatches(for: reading)
        } else {
            exactMatches = []
        }
        let uniqueExactUserDictCount = Set(exactMatches.map(\.word).filter { !$0.isEmpty }).count

        let fetchLimit = allowExpandedSingleClauseLimit
            ? max(maxCandidateCount, clauseCandidateLimitValue)
            : maxCandidateCount
        let rawResult = convertKanaRawCandidatesWithZenzaiStatus(
            reading,
            context: context,
            maxCount: fetchLimit
        )
        let rawCandidates = rawResult.candidates
        let protectedPrimaryCount = rawResult.usedZenzai
            ? (baseZenzaiProtectedPrimaryCount + uniqueExactUserDictCount)
            : 0
        var results: [SegmentedCandidate] = []
        var seen = Set<String>()

        if rawCandidates.isEmpty {
            let effectiveLimit = allowExpandedSingleClauseLimit ? clauseCandidateLimitValue : maxCandidateCount
            let fallbackTexts = Self.fallbackFullTexts(for: reading, maxCount: effectiveLimit)
            for text in fallbackTexts where seen.insert(text).inserted {
                let conversionCandidate = ConversionCandidate(text: text, reading: reading)
                let clause = ConversionClause(
                    reading: reading,
                    originalSurface: text,
                    kind: .kana,
                    candidates: [conversionCandidate],
                    selectedIndex: 0,
                    candidatesState: .initialOnly
                )
                results.append(SegmentedCandidate(candidate: conversionCandidate, clauses: [clause]))
            }
            let prioritizedResults = !exactMatches.isEmpty
                ? Self.prioritizeExactUserDictionarySegmentedCandidates(
                    in: results,
                    exactMatches: exactMatches,
                    reading: reading,
                    maxCount: effectiveLimit
                )
                : results
            let finalResults = prioritizeExactUserDictionary
                ? Self.supplementStandaloneBracketSegmentedCandidates(
                    in: prioritizedResults,
                    reading: reading
                )
                : prioritizedResults
            return SegmentedConversionOutput(
                candidates: finalResults,
                usedZenzai: rawResult.usedZenzai,
                protectedPrimaryCount: protectedPrimaryCount
            )
        }

        // 先頭候補の文節数から単一文節／複数文節を判定し、複数文節時は maxCandidateCount（10）で打ち切る。
        var effectiveLimit = maxCandidateCount
        var determinedLimit = false

        for raw in rawCandidates {
            guard !raw.text.isEmpty, seen.insert(raw.text).inserted else {
                continue
            }
            let conversionCandidate = ConversionCandidate(text: raw.text, reading: reading)
            let clauses = ClauseSegmenter.segment(candidate: raw, inputReading: reading)
            if !determinedLimit {
                determinedLimit = true
                if allowExpandedSingleClauseLimit, (clauses.count == 1 || uniqueExactUserDictCount > 0) {
                    effectiveLimit = clauseCandidateLimitValue
                }
            }
            results.append(SegmentedCandidate(candidate: conversionCandidate, clauses: clauses))
            if results.count >= effectiveLimit {
                break
            }
        }

        if !reading.isEmpty, seen.insert(reading).inserted {
            let fallbackCandidate = ConversionCandidate(text: reading, reading: reading)
            let fallbackClause = ConversionClause(
                reading: reading,
                originalSurface: reading,
                kind: .kana,
                candidates: [fallbackCandidate],
                selectedIndex: 0,
                candidatesState: .initialOnly
            )
            results.append(SegmentedCandidate(candidate: fallbackCandidate, clauses: [fallbackClause]))
        }

        let prioritizedResults = !exactMatches.isEmpty
            ? Self.prioritizeExactUserDictionarySegmentedCandidates(
                in: results,
                exactMatches: exactMatches,
                reading: reading,
                maxCount: effectiveLimit
            )
            : results
        let finalResults = prioritizeExactUserDictionary
            ? Self.supplementStandaloneBracketSegmentedCandidates(
                in: prioritizedResults,
                reading: reading
            )
            : prioritizedResults
        return SegmentedConversionOutput(
            candidates: finalResults,
            usedZenzai: rawResult.usedZenzai,
            protectedPrimaryCount: protectedPrimaryCount
        )
    }

    private enum ResolvedSegmentedPart {
        case fixed(ConversionClause)
        case kana(reading: String, candidates: [SegmentedCandidate])

        var primaryClauses: [ConversionClause] {
            switch self {
            case .fixed(let clause):
                return [clause]
            case .kana(let reading, let candidates):
                if let first = candidates.first {
                    return first.clauses
                }
                return [ConversionClause(reading: reading, originalSurface: reading, kind: .kana)]
            }
        }

        var primaryText: String {
            switch self {
            case .fixed(let clause):
                return clause.surface
            case .kana(let reading, let candidates):
                return candidates.first?.candidate.text ?? reading
            }
        }
    }

    private func convertMixedSegmentedCandidatesOutput(
        _ segments: [CompositionSegment],
        fullReading: String,
        context: InputContext
    ) -> SegmentedConversionOutput {
        var accumulatedPrefix = ""
        var anyUsedZenzai = false
        let resolvedParts: [ResolvedSegmentedPart] = segments.map { segment in
            switch segment {
            case .alphanumeric(let text):
                if !context.isSecureField {
                    accumulatedPrefix += text
                }
                return .fixed(.fixedAlphanumeric(text))
            case .kana(let reading):
                let segmentContext = Self.segmentContext(
                    baseContext: context,
                    accumulatedPrefix: accumulatedPrefix
                )
                let segmentedOutput = convertKanaSegmentedCandidatesOutput(reading, context: segmentContext)
                if segmentedOutput.usedZenzai {
                    anyUsedZenzai = true
                }
                if !context.isSecureField {
                    accumulatedPrefix += segmentedOutput.candidates.first?.candidate.text ?? reading
                }
                return .kana(reading: reading, candidates: segmentedOutput.candidates)
            }
        }

        var results: [SegmentedCandidate] = []
        var seen = Set<String>()

        func appendIfUnique(text: String, clauses: [ConversionClause]) {
            guard !text.isEmpty, seen.insert(text).inserted else {
                return
            }
            results.append(
                SegmentedCandidate(
                    candidate: ConversionCandidate(text: text, reading: fullReading),
                    clauses: clauses
                )
            )
        }

        let baseParts = resolvedParts.map(\.primaryText)
        let baseClauseGroups = resolvedParts.map(\.primaryClauses)
        appendIfUnique(text: baseParts.joined(), clauses: baseClauseGroups.flatMap { $0 })

        let maxAlternativesPerSegment = max(1, min(5, maxCandidateCount))
        for (segmentIndex, resolved) in resolvedParts.enumerated() {
            guard case .kana(_, let candidates) = resolved, candidates.count > 1 else {
                continue
            }
            let alternativeLimit = min(candidates.count, maxAlternativesPerSegment)
            for candidateIndex in 1..<alternativeLimit {
                if results.count >= maxCandidateCount {
                    break
                }
                var parts = baseParts
                parts[segmentIndex] = candidates[candidateIndex].candidate.text
                var clauseGroups = baseClauseGroups
                clauseGroups[segmentIndex] = candidates[candidateIndex].clauses
                appendIfUnique(text: parts.joined(), clauses: clauseGroups.flatMap { $0 })
            }
            if results.count >= maxCandidateCount {
                break
            }
        }

        if !fullReading.isEmpty, seen.insert(fullReading).inserted {
            let fallbackClauses: [ConversionClause] = segments.map { segment in
                switch segment {
                case .alphanumeric(let text):
                    return .fixedAlphanumeric(text)
                case .kana(let reading):
                    return ConversionClause(reading: reading, originalSurface: reading, kind: .kana)
                }
            }
            appendIfUnique(text: fullReading, clauses: fallbackClauses)
        }

        return SegmentedConversionOutput(candidates: results, usedZenzai: anyUsedZenzai)
    }

    private func executeDictionaryLookupLocked(
        reading: String,
        maxCount: Int,
        userDictionaryElements: [DicdataElement]
    ) -> (mainResults: [Candidate], composingText: ComposingText) {
        let injectedUserDictionary = !userDictionaryElements.isEmpty
        if injectedUserDictionary {
            converter.importDynamicUserDictionary(userDictionaryElements)
        }
        defer {
            if injectedUserDictionary {
                converter.importDynamicUserDictionary([])
            }
        }

        var options = dictionaryLookupBaseOptions
        options.N_best = min(max(1, maxCount), Self.maxDictionaryLookupNBest)
        var composingText = ComposingText()
        composingText.insertAtCursorPosition(reading, inputStyle: .direct)

        let sessionID = converter.createSession()
        defer {
            converter.removeSession(sessionID)
        }

        let mainResults: [Candidate]
        do {
            let result = try converter.withSession(sessionID) {
                converter.requestCandidates(composingText, options: options)
            }
            mainResults = result.mainResults
        } catch {
            mainResults = []
        }
        return (mainResults, composingText)
    }

    private func executeConversionLocked(
        reading: String,
        options: ConvertRequestOptions
    ) -> (result: ConversionResult, composingText: ComposingText) {
        converter.stopComposition()
        var composingText = ComposingText()
        composingText.insertAtCursorPosition(reading, inputStyle: .direct)
        let result = converter.requestCandidates(composingText, options: options)
        converter.stopComposition()
        return (result, composingText)
    }

    private func buildCandidateList(
        from texts: [String],
        fallbackReading: String,
        limit: Int? = nil
    ) -> [ConversionCandidate] {
        let effectiveLimit = max(1, limit ?? maxCandidateCount)
        var candidates: [ConversionCandidate] = []
        var seen = Set<String>()

        for text in texts {
            guard !text.isEmpty, seen.insert(text).inserted else {
                continue
            }
            candidates.append(ConversionCandidate(text: text, reading: fallbackReading))
            if candidates.count >= effectiveLimit {
                break
            }
        }

        // 元の未変換文字列をフォールバック候補として選択可能に保つ。
        if !fallbackReading.isEmpty, seen.insert(fallbackReading).inserted {
            candidates.append(ConversionCandidate(text: fallbackReading, reading: fallbackReading))
        }

        return candidates
    }

    private static func normalizeSegments(_ segments: [CompositionSegment]) -> [CompositionSegment] {
        var result: [CompositionSegment] = []
        for segment in segments where !segment.isEmpty {
            switch segment {
            case .kana(let text):
                result.appendKana(text)
            case .alphanumeric(let text):
                result.appendAlphanumeric(text)
            }
        }
        return result
    }
}
