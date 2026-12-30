import Foundation
import Testing
@testable import IMECore

/// 文節分割診断の実行モード。
private enum ClauseAuditMode: String, Sendable {
    case zenzai
    case hybrid

    static func resolve(rawValue: String?) throws -> ClauseAuditMode {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return .zenzai
        }
        guard let mode = ClauseAuditMode(rawValue: trimmed.lowercased()) else {
            throw ClauseSegmentationAuditError.invalidAuditMode(trimmed)
        }
        return mode
    }
}

/// 文節分割診断で発生するエラー。
private enum ClauseSegmentationAuditError: Error, CustomStringConvertible, Sendable {
    case invalidAuditMode(String)
    case zenzaiUnavailable(isCompiled: Bool, hasModel: Bool)
    case zenzaiWarmupFailed(modelFileName: String)
    case zenzaiFellBack(caseID: String)

    var description: String {
        switch self {
        case .invalidAuditMode(let raw):
            return "SUMIFUJI_CLAUSE_AUDIT_MODE の指定が不正です: \"\(raw)\"（zenzai または hybrid を指定してください）"
        case .zenzaiUnavailable(let isCompiled, let hasModel):
            return "Zenzai を利用できません（isCompiled=\(isCompiled), hasModel=\(hasModel)）。--traits Zenzai と GGUF モデル配置を確認してください。"
        case .zenzaiWarmupFailed(let modelFileName):
            return "Zenzai モデルのウォームアップに失敗しました（model=\(modelFileName)）。"
        case .zenzaiFellBack(let caseID):
            return "ケース \(caseID) の変換中に Zenzai がフォールバック無効化されました。"
        }
    }
}

/// 1 文節分のダンプ情報。
private struct ClauseAuditClauseRecord: Codable, Equatable, Sendable {
    let reading: String
    let surface: String
    let originalSurface: String
    let kind: String
    let candidatesState: String

    init(clause: ConversionClause) {
        self.reading = clause.reading
        self.surface = clause.surface
        self.originalSurface = clause.originalSurface
        switch clause.kind {
        case .kana:
            self.kind = "kana"
        case .alphanumeric:
            self.kind = "alphanumeric"
        }
        switch clause.candidatesState {
        case .initialOnly:
            self.candidatesState = "initialOnly"
        case .loading:
            self.candidatesState = "loading"
        case .loaded:
            self.candidatesState = "loaded"
        }
    }
}

/// 1 問分の文節分割ダンプ情報。
private struct ClauseAuditCaseRecord: Codable, Equatable, Sendable {
    let id: String
    let category: String
    let reading: String
    let expected: String
    let fullCandidatesTop1: String?
    let fullCandidatesCount: Int
    let clauses: [ClauseAuditClauseRecord]
}

/// 文節分割診断レポート JSON（`Scripts/eval/audit_clauses.py` 入力用）。
/// モデルやデータセットはファイル名のみ保持し、個人ディレクトリを含むフルパスは記録しない。
private struct ClauseAuditReport: Codable, Equatable, Sendable {
    let datasetFileName: String
    let datasetCaseCount: Int
    let mode: String
    let zenzaiModelFileName: String
    let zenzaiRichCandidates: Bool
    let zenzaiInferenceLimit: Int
    let zenzaiRightSideContext: Bool
    let zenzaiIsCPUOnly: Bool
    let cases: [ClauseAuditCaseRecord]
}

@Suite("文節分割の事前診断ダンプテスト（SUMIFUJI_AUDIT_CLAUSES=1 指定時のみ実行）")
struct ClauseSegmentationAuditTests {
    static let auditEnabledEnvKey = "SUMIFUJI_AUDIT_CLAUSES"
    static let auditModeEnvKey = "SUMIFUJI_CLAUSE_AUDIT_MODE"
    static let defaultOutputFileName = "clause_audit.json"

    static var isAuditEnabled: Bool {
        ProcessInfo.processInfo.environment[auditEnabledEnvKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    private static func resolveAuditDatasetURL(
        environment: [String: String]
    ) -> URL {
        let hasExplicitDataset =
            !(environment[EvalDatasetExporter.datasetEnvKey]?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(environment[EvalDatasetExporter.datasetPathEnvKey]?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasExplicitDataset {
            return EvalDatasetExporter.resolveDatasetURL(environment: environment)
        }
        return EvalDatasetExporter.defaultEvalDirectoryURL()
            .appendingPathComponent("eval_dataset_wiki_300.json", isDirectory: false)
            .standardizedFileURL
    }

    private static func resolveAuditOutputDirectoryURL(
        environment: [String: String]
    ) -> URL {
        let hasExplicitOutputDir =
            !(environment[EvalDatasetExporter.outputDirEnvKey]?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasExplicitOutputDir {
            return EvalDatasetExporter.resolveOutputDirectoryURL(environment: environment)
        }
        return EvalDatasetExporter.defaultEvalDirectoryURL()
            .appendingPathComponent("outputs", isDirectory: true)
            .appendingPathComponent("step3_clause_audit_wiki300", isDirectory: true)
            .standardizedFileURL
    }

    @Test(
        "eval_dataset_wiki_300.json 全問を convertWithClauses で変換し文節診断 JSON を書き出す",
        .enabled(if: ClauseSegmentationAuditTests.isAuditEnabled)
    )
    func dumpsClauseSegmentationAuditJSON() throws {
        let environment = ProcessInfo.processInfo.environment
        let mode = try ClauseAuditMode.resolve(rawValue: environment[Self.auditModeEnvKey])
        let datasetURL = Self.resolveAuditDatasetURL(environment: environment)
        let outputDirURL = Self.resolveAuditOutputDirectoryURL(environment: environment)

        let entries = try EvalDatasetExporter.loadDataset(from: datasetURL)
        #expect(!entries.isEmpty, "診断データセットが空です: \(datasetURL.lastPathComponent)")

        let isZenzaiCompiled = ZenzaiBackendAvailability.isCompiled
        let resolvedModelURL = try EvalDatasetExporter.resolveModelURL(environment: environment)
        guard isZenzaiCompiled, let modelURL = resolvedModelURL else {
            throw ClauseSegmentationAuditError.zenzaiUnavailable(
                isCompiled: isZenzaiCompiled,
                hasModel: resolvedModelURL != nil
            )
        }

        let zenzaiOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: environment)
        let zenzaiConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            inferenceLimit: zenzaiOverrides.inferenceLimit,
            requestRichCandidates: zenzaiOverrides.requestRichCandidates,
            enableRightSideContext: zenzaiOverrides.enableRightSideContext
        )
        let baseZenzai = AzooKeyConverter(
            preloadDictionary: true,
            zenzaiConfiguration: zenzaiConfig
        )
        guard baseZenzai.warmUpZenzai() else {
            throw ClauseSegmentationAuditError.zenzaiWarmupFailed(
                modelFileName: modelURL.lastPathComponent
            )
        }

        let converter: any ClauseAwareConverter
        switch mode {
        case .zenzai:
            converter = baseZenzai
        case .hybrid:
            converter = ContextRerankingConverter(base: baseZenzai)
        }

        var records: [ClauseAuditCaseRecord] = []
        records.reserveCapacity(entries.count)

        for entry in entries {
            baseZenzai.purgeZenzaiMemoizationCache()
            let result = converter.convertWithClauses(
                segments: [.kana(entry.reading)],
                context: entry.makeInputContext()
            )
            guard !baseZenzai.isZenzaiDisabledForFallback else {
                throw ClauseSegmentationAuditError.zenzaiFellBack(caseID: entry.id)
            }

            records.append(
                ClauseAuditCaseRecord(
                    id: entry.id,
                    category: entry.category,
                    reading: entry.reading,
                    expected: entry.expected,
                    fullCandidatesTop1: result.fullCandidates.first?.text,
                    fullCandidatesCount: result.fullCandidates.count,
                    clauses: result.clauses.map(ClauseAuditClauseRecord.init(clause:))
                )
            )
        }

        #expect(records.count == entries.count)

        let report = ClauseAuditReport(
            datasetFileName: datasetURL.lastPathComponent,
            datasetCaseCount: records.count,
            mode: mode.rawValue,
            zenzaiModelFileName: modelURL.lastPathComponent,
            zenzaiRichCandidates: zenzaiConfig.requestRichCandidates,
            zenzaiInferenceLimit: zenzaiConfig.inferenceLimit,
            zenzaiRightSideContext: zenzaiConfig.enableRightSideContext,
            zenzaiIsCPUOnly: ZenzaiBackendAvailability.isCPUOnly,
            cases: records
        )

        try FileManager.default.createDirectory(at: outputDirURL, withIntermediateDirectories: true)
        let outputURL = outputDirURL
            .appendingPathComponent(Self.defaultOutputFileName, isDirectory: false)
            .standardizedFileURL
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        try data.write(to: outputURL, options: .atomic)

        print(
            "=== Clause Segmentation Audit Dumped ===\n"
                + "dataset=\(report.datasetFileName) (\(report.datasetCaseCount) cases) | "
                + "mode=\(report.mode) | "
                + "model=\(report.zenzaiModelFileName) | "
                + "enableRightSideContext=\(report.zenzaiRightSideContext) | "
                + "inferenceLimit=\(report.zenzaiInferenceLimit) | "
                + "richCandidates=\(report.zenzaiRichCandidates) | "
                + "output=\(outputURL.lastPathComponent)"
        )
    }

    // MARK: - Step 3-3 軽量辞書 Oracle カバレッジ & ガード脱落内訳診断（SUMIFUJI_DIAGNOSE_ORACLE=1 時のみ実行）

    static let oracleDiagEnabledEnvKey = "SUMIFUJI_DIAGNOSE_ORACLE"

    static var isOracleDiagEnabled: Bool {
        ProcessInfo.processInfo.environment[oracleDiagEnabledEnvKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    private struct OracleWrongClauseRecord: Codable, Sendable {
        let caseID: String
        let category: String
        let caseClass: String
        let clauseIndex: Int
        let totalClauses: Int
        let clauseReading: String
        let coreReading: String
        let coreReadingLength: Int
        let trailingPunctuation: String
        let originalSurface: String
        let coreOriginalSurface: String
        let expectedSurface: String
        let coreExpectedSurface: String
        let dictionaryRank: Int?
        let dictionaryTop5: [String]
        let originalBoost: Double
        let expectedBoost: Double
        let expectedMatchedFullText: Bool
        let expectedCoverage: Double
        let primaryDropReason: String
        let allFailedGuards: [String]
        let actualPostProcessorSurface: String
        let actualWasAutoReranked: Bool
    }

    private struct OracleWrongCaseSummary: Codable, Sendable {
        let id: String
        let category: String
        let reading: String
        let expected: String
        let offPrediction: String
        let caseClass: String
        let wrongClauseCount: Int
        let hasAdjacentMultiClauseSpan: Bool
        let clausesSurfaceJoined: String
    }

    private struct OracleDiagnosisReport: Codable, Sendable {
        let datasetFileName: String
        let totalCases: Int
        let offCorrectCount: Int
        let offWrongCount: Int
        let singleClauseFixableCount: Int
        let multiIndependentClauseFixableCount: Int
        let multiAdjacentOrBoundaryMismatchCount: Int
        let wrongCases: [OracleWrongCaseSummary]
        let evaluatedWrongClauses: [OracleWrongClauseRecord]
    }

    private struct AlignedWrongClause {
        let clauseIndex: Int
        let expectedSurface: String
    }

    private enum CaseErrorStructure {
        case singleClause(clauseIndex: Int, expectedSurface: String)
        case multiIndependent([AlignedWrongClause])
        case multiAdjacentOrBoundary(independentClauses: [AlignedWrongClause])

        var label: String {
            switch self {
            case .singleClause:
                return "single_clause_exact_fixable"
            case .multiIndependent:
                return "multi_clause_independent"
            case .multiAdjacentOrBoundary:
                return "multi_clause_adjacent_or_boundary_mismatch"
            }
        }
    }

    /// 誤答文の文節列と `expected` を照合し、構造分類と個別誤答文節（期待表記）を厳密に特定する。
    private static func alignWrongClauses(
        clauses: [ConversionClause],
        expected: String
    ) -> CaseErrorStructure {
        let surfaces = clauses.map(\.originalSurface)
        let joined = surfaces.joined()

        // 末尾句点のみ採点基準に合わせて整合を取る
        var alignedExpected = expected
        if joined.hasSuffix("。") && !alignedExpected.hasSuffix("。") {
            alignedExpected += "。"
        } else if !joined.hasSuffix("。") && alignedExpected.hasSuffix("。") {
            alignedExpected = EvalDatasetExporter.normalizeTrailingPeriod(alignedExpected)
        }

        // 1. 単一文節差し替えで全文完全一致するかを全インデックスで厳密検査
        var singleMatches: [(index: Int, expectedSurface: String, lenDiff: Int)] = []
        for i in 0..<surfaces.count {
            let prefix = surfaces[0..<i].joined()
            let suffix = surfaces[(i + 1)..<surfaces.count].joined()
            guard alignedExpected.hasPrefix(prefix),
                  alignedExpected.hasSuffix(suffix),
                  prefix.count + suffix.count <= alignedExpected.count else {
                continue
            }
            let middle = String(alignedExpected.dropFirst(prefix.count).dropLast(suffix.count))
            guard !middle.isEmpty, middle != surfaces[i] else {
                continue
            }
            let lenDiff = abs(middle.count - surfaces[i].count)
            singleMatches.append((i, middle, lenDiff))
        }
        if let best = singleMatches.min(by: { $0.lenDiff < $1.lenDiff }) {
            return .singleClause(clauseIndex: best.index, expectedSurface: best.expectedSurface)
        }

        // 2. DP で文節と alignedExpected の最適アライメント（一致文節数・一致文字数を最大化）を算出
        let expChars = Array(alignedExpected)
        let n = surfaces.count
        let m = expChars.count
        let negInf = -1_000_000

        struct DPState {
            var matchedClauses: Int
            var matchedChars: Int
            var prevPos: Int
            var isExactMatch: Bool
        }

        var dp = Array(
            repeating: Array(
                repeating: DPState(matchedClauses: negInf, matchedChars: negInf, prevPos: -1, isExactMatch: false),
                count: m + 1
            ),
            count: n + 1
        )
        dp[0][0] = DPState(matchedClauses: 0, matchedChars: 0, prevPos: 0, isExactMatch: true)

        func isBetter(_ lhs: (Int, Int), than rhs: (Int, Int)) -> Bool {
            if lhs.0 != rhs.0 { return lhs.0 > rhs.0 }
            return lhs.1 > rhs.1
        }

        for i in 0..<n {
            let surfChars = Array(surfaces[i])
            let surfLen = surfChars.count
            for pos in 0...m {
                let cur = dp[i][pos]
                guard cur.matchedClauses > negInf / 2 else { continue }

                // (a) 文節完全一致遷移
                if pos + surfLen <= m {
                    var matches = true
                    for k in 0..<surfLen where expChars[pos + k] != surfChars[k] {
                        matches = false
                        break
                    }
                    if matches {
                        let cand = (cur.matchedClauses + 1, cur.matchedChars + surfLen)
                        let existing = (dp[i + 1][pos + surfLen].matchedClauses, dp[i + 1][pos + surfLen].matchedChars)
                        if isBetter(cand, than: existing) {
                            dp[i + 1][pos + surfLen] = DPState(
                                matchedClauses: cand.0,
                                matchedChars: cand.1,
                                prevPos: pos,
                                isExactMatch: true
                            )
                        }
                    }
                }

                // (b) 不一致文節として 0..残り任意文字数を消費（境界ズレ対応）
                for nextPos in pos...m {
                    let cand = (cur.matchedClauses, cur.matchedChars)
                    let existing = (dp[i + 1][nextPos].matchedClauses, dp[i + 1][nextPos].matchedChars)
                    if isBetter(cand, than: existing) {
                        dp[i + 1][nextPos] = DPState(
                            matchedClauses: cand.0,
                            matchedChars: cand.1,
                            prevPos: pos,
                            isExactMatch: false
                        )
                    }
                }
            }
        }

        // バックトラックして各文節の対応範囲と一致可否を復元
        var matchedFlags = Array(repeating: false, count: n)
        var ranges = Array(repeating: (0, 0), count: n)
        var curPos = m
        for i in stride(from: n - 1, through: 0, by: -1) {
            let st = dp[i + 1][curPos]
            let prev = max(0, st.prevPos)
            matchedFlags[i] = st.isExactMatch
            ranges[i] = (prev, curPos)
            curPos = prev
        }

        // 連続不一致区間があるか判定しつつ、前後が確定した独立誤答文節を抽出
        var hasAdjacentMismatch = false
        var independent: [AlignedWrongClause] = []
        var i = 0
        while i < n {
            if matchedFlags[i] {
                i += 1
                continue
            }
            var j = i
            while j + 1 < n && !matchedFlags[j + 1] {
                j += 1
            }
            if i == j {
                let (start, end) = ranges[i]
                let expectedSub = String(expChars[start..<end])
                if !expectedSub.isEmpty && expectedSub != surfaces[i] {
                    independent.append(AlignedWrongClause(clauseIndex: i, expectedSurface: expectedSub))
                } else {
                    hasAdjacentMismatch = true
                }
            } else {
                hasAdjacentMismatch = true
            }
            i = j + 1
        }

        if !hasAdjacentMismatch && !independent.isEmpty {
            return .multiIndependent(independent)
        }
        return .multiAdjacentOrBoundary(independentClauses: independent)
    }

    private static func diagnoseWrongClause(
        entry: EvalDatasetEntry,
        caseClass: String,
        clauses: [ConversionClause],
        clauseIndex: Int,
        expectedSurface: String,
        lookup: any ClauseDictionaryLookup,
        postProcessor: AutoRerankingClausePostProcessor
    ) -> OracleWrongClauseRecord {
        let config = postProcessor.configuration
        let scorer = ContextLexicalScorer(configuration: config.rerankingConfiguration)
        let context = entry.makeInputContext()
        let sources = scorer.buildContextSources(
            from: context,
            includeHistoryFallback: config.allowHistoryFallbackOnly
        )

        let clause = clauses[clauseIndex]
        let (coreReading, trailingPunct) = AutoRerankingClausePostProcessor.splitTrailingPunctuation(clause.reading)
        let coreOriginalSurface: String
        let trailingMatchesOriginal: Bool
        if trailingPunct.isEmpty {
            coreOriginalSurface = clause.originalSurface
            trailingMatchesOriginal = !coreOriginalSurface.isEmpty
        } else if clause.originalSurface.hasSuffix(trailingPunct) {
            coreOriginalSurface = String(clause.originalSurface.dropLast(trailingPunct.count))
            trailingMatchesOriginal = !coreOriginalSurface.isEmpty
        } else {
            coreOriginalSurface = clause.originalSurface
            trailingMatchesOriginal = false
        }

        let coreExpectedSurface: String
        if !trailingPunct.isEmpty && expectedSurface.hasSuffix(trailingPunct) {
            coreExpectedSurface = String(expectedSurface.dropLast(trailingPunct.count))
        } else {
            let (strippedExp, _) = AutoRerankingClausePostProcessor.splitTrailingPunctuation(expectedSurface)
            coreExpectedSurface = strippedExp.isEmpty ? expectedSurface : strippedExp
        }

        // 軽量辞書（最大 20 件）で同音候補を引く
        let dictCandidates = coreReading.isEmpty
            ? []
            : lookup.lookupDictionaryCandidates(reading: coreReading, maxCount: 20)
        let dictTexts = dictCandidates.map(\.text)
        let dictionaryRank = dictTexts.firstIndex(of: coreExpectedSurface).map { $0 + 1 }

        // originalBoost と expectedBoost を本番と同一の ContextLexicalScorer で算出
        let originalTokens = scorer.extractContentTokens(from: coreOriginalSurface, excluding: [])
        let originalEval = scorer.evaluateBoost(
            for: coreOriginalSurface,
            sources: sources,
            fixedAlphanumericTerms: [],
            partialTokens: originalTokens,
            allowPartialMatch: true
        )

        let fullKatakanaOfCore = CharacterTransformer.toFullWidthKatakana(coreReading)
        let isExpectedFullKatakana = !fullKatakanaOfCore.isEmpty && coreExpectedSurface == fullKatakanaOfCore
        let expectedTokens = scorer.extractContentTokens(
            from: coreExpectedSurface,
            excluding: Set(originalTokens)
        )
        let expectedEval = scorer.evaluateBoost(
            for: coreExpectedSurface,
            sources: sources,
            fixedAlphanumericTerms: [],
            partialTokens: expectedTokens,
            allowPartialMatch: !isExpectedFullKatakana
        )

        // 本番の AutoRerankingClausePostProcessor を実走して実際の出力も確認
        let postProcessed = postProcessor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: context,
                fullReading: entry.reading,
                dictionaryLookup: lookup
            )
        )
        let actualClause = postProcessed[clauseIndex]

        // 現行ガードの違反リスト（独立評価）と最初の脱落理由（パイプライン順）を算出
        var failedGuards: [String] = []
        if sources.isEmpty { failedGuards.append("context_empty") }
        if clause.kind != .kana { failedGuards.append("non_kana") }
        if coreReading.count < config.minCoreReadingLength { failedGuards.append("reading_too_short") }
        if coreReading.count > config.maxCoreReadingLength { failedGuards.append("reading_too_long") }
        if coreReading.contains("、") || coreReading.contains("。") { failedGuards.append("internal_punctuation") }
        if !trailingMatchesOriginal { failedGuards.append("trailing_punct_mismatch") }
        if originalEval.boost > 0 { failedGuards.append("original_already_matched") }

        // 1 文あたり辞書引きキャップ超過判定（この文節より前に何文節が辞書引き対象だったか）
        var priorLookups = 0
        for idx in 0..<clauseIndex {
            let c = clauses[idx]
            guard c.kind == .kana else { continue }
            let (cr, tp) = AutoRerankingClausePostProcessor.splitTrailingPunctuation(c.reading)
            guard cr.count >= config.minCoreReadingLength,
                  cr.count <= config.maxCoreReadingLength,
                  !cr.contains("、"), !cr.contains("。") else { continue }
            let co: String
            if tp.isEmpty {
                co = c.originalSurface
            } else if c.originalSurface.hasSuffix(tp) {
                co = String(c.originalSurface.dropLast(tp.count))
            } else {
                continue
            }
            guard !co.isEmpty else { continue }
            let ot = scorer.extractContentTokens(from: co, excluding: [])
            let oe = scorer.evaluateBoost(
                for: co,
                sources: sources,
                fixedAlphanumericTerms: [],
                partialTokens: ot,
                allowPartialMatch: true
            )
            if oe.boost <= 0 {
                priorLookups += 1
            }
        }
        if priorLookups >= config.maxDictionaryLookupsPerSentence {
            failedGuards.append("lookup_cap_exceeded")
        }

        if let rank = dictionaryRank {
            if rank > config.maxDictionaryRank {
                failedGuards.append("rank_over_5")
            }
        } else {
            failedGuards.append("not_in_dict_top20")
        }

        let isHiraganaOrNeutralOnly = !coreExpectedSurface.unicodeScalars.contains(where: ContextLexicalScorer.isContentScalar)
        if coreExpectedSurface == coreReading || isHiraganaOrNeutralOnly {
            failedGuards.append("hiragana_or_reading_only")
        }
        if isExpectedFullKatakana && coreExpectedSurface.count < config.minimumFullKatakanaLength {
            failedGuards.append("short_full_katakana")
        }
        if expectedEval.boost <= 0 {
            failedGuards.append("no_context_match")
        } else if expectedEval.boost < config.minimumPromotionBoost {
            failedGuards.append("boost_below_threshold")
        }

        let originalLastHiragana: Character? = coreOriginalSurface.last.flatMap {
            ContextLexicalScorer.isHiraganaCharacter($0) ? $0 : nil
        }
        if let requiredLast = originalLastHiragana,
           !expectedEval.matchedFullText,
           coreExpectedSurface.last != requiredLast {
            failedGuards.append("trailing_hiragana_mismatch")
        }
        if expectedEval.contentTokenCoverage < config.minimumContentTokenCoverage {
            failedGuards.append("coverage_below_threshold")
        }

        let primaryReason: String
        if actualClause.surface == expectedSurface {
            primaryReason = "passed_and_promoted"
        } else if let first = failedGuards.first {
            primaryReason = first
        } else {
            primaryReason = "lost_or_tied_to_other_candidate"
        }

        return OracleWrongClauseRecord(
            caseID: entry.id,
            category: entry.category,
            caseClass: caseClass,
            clauseIndex: clauseIndex,
            totalClauses: clauses.count,
            clauseReading: clause.reading,
            coreReading: coreReading,
            coreReadingLength: coreReading.count,
            trailingPunctuation: trailingPunct,
            originalSurface: clause.originalSurface,
            coreOriginalSurface: coreOriginalSurface,
            expectedSurface: expectedSurface,
            coreExpectedSurface: coreExpectedSurface,
            dictionaryRank: dictionaryRank,
            dictionaryTop5: Array(dictTexts.prefix(5)),
            originalBoost: originalEval.boost,
            expectedBoost: expectedEval.boost,
            expectedMatchedFullText: expectedEval.matchedFullText,
            expectedCoverage: expectedEval.contentTokenCoverage,
            primaryDropReason: primaryReason,
            allFailedGuards: failedGuards,
            actualPostProcessorSurface: actualClause.surface,
            actualWasAutoReranked: actualClause.wasAutoReranked
        )
    }

    @Test(
        "誤答ケースの軽量辞書 Oracle カバレッジとガード脱落内訳を診断 JSON へ書き出す",
        .enabled(if: ClauseSegmentationAuditTests.isOracleDiagEnabled)
    )
    func diagnosesOracleCoverageAndGuardDropoffs() throws {
        let environment = ProcessInfo.processInfo.environment
        let isZenzaiCompiled = ZenzaiBackendAvailability.isCompiled
        let resolvedModelURL = try EvalDatasetExporter.resolveModelURL(environment: environment)
        guard isZenzaiCompiled, let modelURL = resolvedModelURL else {
            throw ClauseSegmentationAuditError.zenzaiUnavailable(
                isCompiled: isZenzaiCompiled,
                hasModel: resolvedModelURL != nil
            )
        }

        let zenzaiOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: environment)
        let zenzaiConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            inferenceLimit: zenzaiOverrides.inferenceLimit,
            requestRichCandidates: zenzaiOverrides.requestRichCandidates,
            enableRightSideContext: zenzaiOverrides.enableRightSideContext
        )
        let baseZenzai = AzooKeyConverter(
            preloadDictionary: true,
            zenzaiConfiguration: zenzaiConfig
        )
        guard baseZenzai.warmUpZenzai() else {
            throw ClauseSegmentationAuditError.zenzaiWarmupFailed(
                modelFileName: modelURL.lastPathComponent
            )
        }
        let offConverter = ContextRerankingConverter(
            base: baseZenzai,
            clausePostProcessor: NoOpClausePostProcessor()
        )
        let postProcessor = AutoRerankingClausePostProcessor()

        let evalDir = EvalDatasetExporter.defaultEvalDirectoryURL()
        let outputDir = evalDir
            .appendingPathComponent("outputs", isDirectory: true)
            .appendingPathComponent("step3_3_oracle_diag", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let targets: [(name: String, url: URL)] = [
            ("wiki300", evalDir.appendingPathComponent("eval_dataset_wiki_300.json")),
            ("eval36", evalDir.appendingPathComponent("eval_dataset.json")),
        ]

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        for target in targets {
            let entries = try EvalDatasetExporter.loadDataset(from: target.url)
            var offCorrect = 0
            var singleFixable = 0
            var multiIndep = 0
            var multiAdj = 0
            var wrongCaseSummaries: [OracleWrongCaseSummary] = []
            var wrongClauseRecords: [OracleWrongClauseRecord] = []

            for entry in entries {
                baseZenzai.purgeZenzaiMemoizationCache()
                let result = offConverter.convertWithClauses(
                    segments: [.kana(entry.reading)],
                    context: entry.makeInputContext()
                )
                guard !baseZenzai.isZenzaiDisabledForFallback else {
                    throw ClauseSegmentationAuditError.zenzaiFellBack(caseID: entry.id)
                }

                let joinedSurface = result.clauses.map(\.originalSurface).joined()
                let normPred = EvalDatasetExporter.normalizeTrailingPeriod(joinedSurface)
                let normExp = EvalDatasetExporter.normalizeTrailingPeriod(entry.expected)
                if normPred == normExp {
                    offCorrect += 1
                    continue
                }

                let structure = Self.alignWrongClauses(
                    clauses: result.clauses,
                    expected: entry.expected
                )
                let targetsToInspect: [AlignedWrongClause]
                let hasAdj: Bool
                switch structure {
                case .singleClause(let idx, let expSurf):
                    singleFixable += 1
                    targetsToInspect = [AlignedWrongClause(clauseIndex: idx, expectedSurface: expSurf)]
                    hasAdj = false
                case .multiIndependent(let list):
                    multiIndep += 1
                    targetsToInspect = list
                    hasAdj = false
                case .multiAdjacentOrBoundary(let list):
                    multiAdj += 1
                    targetsToInspect = list
                    hasAdj = true
                }

                wrongCaseSummaries.append(
                    OracleWrongCaseSummary(
                        id: entry.id,
                        category: entry.category,
                        reading: entry.reading,
                        expected: entry.expected,
                        offPrediction: joinedSurface,
                        caseClass: structure.label,
                        wrongClauseCount: targetsToInspect.count,
                        hasAdjacentMultiClauseSpan: hasAdj,
                        clausesSurfaceJoined: result.clauses.map(\.originalSurface).joined(separator: " | ")
                    )
                )

                for item in targetsToInspect {
                    wrongClauseRecords.append(
                        Self.diagnoseWrongClause(
                            entry: entry,
                            caseClass: structure.label,
                            clauses: result.clauses,
                            clauseIndex: item.clauseIndex,
                            expectedSurface: item.expectedSurface,
                            lookup: baseZenzai,
                            postProcessor: postProcessor
                        )
                    )
                }
            }

            let report = OracleDiagnosisReport(
                datasetFileName: target.url.lastPathComponent,
                totalCases: entries.count,
                offCorrectCount: offCorrect,
                offWrongCount: entries.count - offCorrect,
                singleClauseFixableCount: singleFixable,
                multiIndependentClauseFixableCount: multiIndep,
                multiAdjacentOrBoundaryMismatchCount: multiAdj,
                wrongCases: wrongCaseSummaries,
                evaluatedWrongClauses: wrongClauseRecords
            )
            let outURL = outputDir.appendingPathComponent("oracle_\(target.name).json")
            try encoder.encode(report).write(to: outURL, options: .atomic)
            print(
                "=== Oracle Diag [\(target.name)] === total=\(report.totalCases) | "
                    + "offWrong=\(report.offWrongCount) | "
                    + "singleFixable=\(singleFixable), multiIndep=\(multiIndep), multiAdjOrBoundary=\(multiAdj) | "
                    + "evaluatedClauses=\(wrongClauseRecords.count) | out=\(outURL.lastPathComponent)"
            )
        }
    }

    // MARK: - 数文節チャンク逐次変換シミュレーション（SUMIFUJI_SIMULATE_CHUNKS=1 時のみ実行）

    static let chunkSimEnabledEnvKey = "SUMIFUJI_SIMULATE_CHUNKS"

    static var isChunkSimEnabled: Bool {
        ProcessInfo.processInfo.environment[chunkSimEnabledEnvKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    private struct ChunkSimRunMetrics: Codable, Sendable {
        let scenario: String
        let mode: String
        let chunkSize: Int
        let keepFollowingContext: Bool
        let totalSentences: Int
        let totalChunks: Int
        let meanChunkReadingLength: Double
        let top1ExactSentences: Int
        let top1ExactRate: Double
        let substantiveCandidateCount: EvalSubstantiveCandidateDistribution
        let exactlyOneRate: Double
        let latencyMs: EvalLatencyMetrics
        let triggeredChunkCount: Int
        let triggeredClauseCount: Int
    }

    private struct ChunkSimReport: Codable, Sendable {
        let datasetFileName: String
        let zenzaiModelFileName: String
        let zenzaiRightSideContext: Bool
        let zenzaiRichCandidates: Bool
        let zenzaiInferenceLimit: Int
        let runs: [ChunkSimRunMetrics]
    }

    private static func makeChunkReadings(from clauseReadings: [String], chunkSize: Int) -> [String] {
        guard !clauseReadings.isEmpty else { return [] }
        let step = max(1, chunkSize)
        var chunks: [String] = []
        var idx = 0
        while idx < clauseReadings.count {
            let end = min(idx + step, clauseReadings.count)
            chunks.append(clauseReadings[idx..<end].joined())
            idx = end
        }
        return chunks
    }

    private static func durationMs(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1_000.0 + Double(c.attoseconds) / 1_000_000_000_000_000.0
    }

    @Test(
        "Wikipedia 300問で数文節チャンク逐次変換（zenzai vs hybrid vs hybrid+Step3-3）をシミュレートする",
        .enabled(if: ClauseSegmentationAuditTests.isChunkSimEnabled)
    )
    func simulatesIncrementalChunkConversionOnWiki300() throws {
        let environment = ProcessInfo.processInfo.environment
        let isZenzaiCompiled = ZenzaiBackendAvailability.isCompiled
        let resolvedModelURL = try EvalDatasetExporter.resolveModelURL(environment: environment)
        guard isZenzaiCompiled, let modelURL = resolvedModelURL else {
            throw ClauseSegmentationAuditError.zenzaiUnavailable(
                isCompiled: isZenzaiCompiled,
                hasModel: resolvedModelURL != nil
            )
        }

        let zenzaiOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: environment)
        let zenzaiConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            inferenceLimit: zenzaiOverrides.inferenceLimit,
            requestRichCandidates: zenzaiOverrides.requestRichCandidates,
            enableRightSideContext: zenzaiOverrides.enableRightSideContext
        )
        let baseZenzai = AzooKeyConverter(
            preloadDictionary: true,
            zenzaiConfiguration: zenzaiConfig
        )
        guard baseZenzai.warmUpZenzai() else {
            throw ClauseSegmentationAuditError.zenzaiWarmupFailed(
                modelFileName: modelURL.lastPathComponent
            )
        }

        let hybridConverter = ContextRerankingConverter(
            base: baseZenzai,
            clausePostProcessor: NoOpClausePostProcessor()
        )
        let hybridStep33Converter = ContextRerankingConverter(
            base: baseZenzai,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        let evalDir = EvalDatasetExporter.defaultEvalDirectoryURL()
        let datasetURL = evalDir.appendingPathComponent("eval_dataset_wiki_300.json")
        let entries = try EvalDatasetExporter.loadDataset(from: datasetURL)
        #expect(entries.count == 300)

        // 300 問の文節境界を clause_audit.json から取得（不在時は convertWithClauses から生成）
        var clauseReadingsByID: [String: [String]] = [:]
        let auditJSONURL = evalDir
            .appendingPathComponent("outputs", isDirectory: true)
            .appendingPathComponent("step3_clause_audit_wiki300", isDirectory: true)
            .appendingPathComponent("clause_audit.json")
        if let auditData = try? Data(contentsOf: auditJSONURL),
           let auditReport = try? JSONDecoder().decode(ClauseAuditReport.self, from: auditData),
           auditReport.cases.count == entries.count {
            for item in auditReport.cases {
                clauseReadingsByID[item.id] = item.clauses.map(\.reading)
            }
        } else {
            for entry in entries {
                baseZenzai.purgeZenzaiMemoizationCache()
                let res = hybridConverter.convertWithClauses(
                    segments: [.kana(entry.reading)],
                    context: entry.makeInputContext()
                )
                clauseReadingsByID[entry.id] = res.clauses.map(\.reading)
            }
        }

        let outputDir = evalDir
            .appendingPathComponent("outputs", isDirectory: true)
            .appendingPathComponent("step3_chunk_sim", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        enum SimMode: String {
            case zenzai
            case hybrid
            case hybridStep33 = "hybrid_step3_3"
        }

        struct SimPlan {
            let scenario: String
            let chunkSize: Int
            let keepFollowing: Bool
            let modes: [SimMode]
        }

        let plans: [SimPlan] = [
            SimPlan(scenario: "chunk2_new", chunkSize: 2, keepFollowing: false, modes: [.zenzai, .hybrid, .hybridStep33]),
            SimPlan(scenario: "chunk2_edit", chunkSize: 2, keepFollowing: true, modes: [.zenzai, .hybrid, .hybridStep33]),
            SimPlan(scenario: "chunk1_new", chunkSize: 1, keepFollowing: false, modes: [.zenzai, .hybrid]),
        ]

        let clock = ContinuousClock()
        var allMetrics: [ChunkSimRunMetrics] = []

        for plan in plans {
            for simMode in plan.modes {
                var predictionLines: [String] = []
                predictionLines.reserveCapacity(entries.count)
                var chunkLatenciesMs: [Double] = []
                var totalChunks = 0
                var totalChunkReadingChars = 0
                var exactCount = 0
                var cZero = 0
                var cOne = 0
                var cTwoThree = 0
                var cFourPlus = 0
                var subTotal = 0
                var subMax = 0
                var triggeredChunkCount = 0
                var triggeredClauseCount = 0

                for entry in entries {
                    let clauseReadings = clauseReadingsByID[entry.id] ?? [entry.reading]
                    let chunks = Self.makeChunkReadings(from: clauseReadings, chunkSize: plan.chunkSize)
                    var committed = ""

                    for chunkReading in chunks {
                        totalChunks += 1
                        totalChunkReadingChars += chunkReading.count

                        let chunkContext = InputContext(
                            windowTitle: entry.title,
                            precedingText: entry.preceding + committed,
                            followingText: plan.keepFollowing ? entry.following : nil,
                            isSecureField: false,
                            isHistoryFallback: false
                        )

                        baseZenzai.purgeZenzaiMemoizationCache()

                        let candidates: [ConversionCandidate]
                        let chosenText: String
                        switch simMode {
                        case .zenzai:
                            let start = clock.now
                            candidates = baseZenzai.convert(
                                segments: [.kana(chunkReading)],
                                context: chunkContext
                            )
                            chunkLatenciesMs.append(Self.durationMs(start.duration(to: clock.now)))
                            chosenText = candidates.first?.text ?? chunkReading
                        case .hybrid:
                            let start = clock.now
                            candidates = hybridConverter.convert(
                                segments: [.kana(chunkReading)],
                                context: chunkContext
                            )
                            chunkLatenciesMs.append(Self.durationMs(start.duration(to: clock.now)))
                            chosenText = candidates.first?.text ?? chunkReading
                        case .hybridStep33:
                            let start = clock.now
                            let clauseRes = hybridStep33Converter.convertWithClauses(
                                segments: [.kana(chunkReading)],
                                context: chunkContext
                            )
                            chunkLatenciesMs.append(Self.durationMs(start.duration(to: clock.now)))
                            candidates = clauseRes.fullCandidates
                            let joined = clauseRes.clauses.map(\.surface).joined()
                            chosenText = joined.isEmpty ? (candidates.first?.text ?? chunkReading) : joined
                            let rerankedInChunk = clauseRes.clauses.filter(\.wasAutoReranked).count
                            if rerankedInChunk > 0 {
                                triggeredChunkCount += 1
                                triggeredClauseCount += rerankedInChunk
                            }
                        }

                        guard !baseZenzai.isZenzaiDisabledForFallback else {
                            throw ClauseSegmentationAuditError.zenzaiFellBack(caseID: entry.id)
                        }

                        committed += chosenText

                        let subCount = EvalDatasetExporter.countSubstantiveCandidates(
                            candidates,
                            reading: chunkReading
                        )
                        subTotal += subCount
                        if subCount > subMax { subMax = subCount }
                        switch subCount {
                        case 0: cZero += 1
                        case 1: cOne += 1
                        case 2...3: cTwoThree += 1
                        default: cFourPlus += 1
                        }
                    }

                    let sanitized = EvalDatasetExporter.sanitizeSingleLine(committed, fallback: entry.reading)
                    predictionLines.append(sanitized)

                    let normPred = EvalDatasetExporter.normalizeTrailingPeriod(sanitized)
                    let normExp = EvalDatasetExporter.normalizeTrailingPeriod(entry.expected)
                    if normPred == normExp {
                        exactCount += 1
                    }
                }

                let textOut = predictionLines.joined(separator: "\n") + "\n"
                let fileName = "\(plan.scenario)_\(simMode.rawValue).txt"
                try Data(textOut.utf8).write(
                    to: outputDir.appendingPathComponent(fileName),
                    options: .atomic
                )

                let subDist = EvalSubstantiveCandidateDistribution(
                    zero: cZero,
                    exactlyOne: cOne,
                    twoToThree: cTwoThree,
                    fourOrMore: cFourPlus,
                    mean: totalChunks > 0 ? Double(subTotal) / Double(totalChunks) : 0,
                    max: subMax
                )
                let lat = EvalDatasetExporter.computeLatencyMetrics(
                    samplesMs: chunkLatenciesMs,
                    warmupSkipCount: 3
                )
                let runMetric = ChunkSimRunMetrics(
                    scenario: plan.scenario,
                    mode: simMode.rawValue,
                    chunkSize: plan.chunkSize,
                    keepFollowingContext: plan.keepFollowing,
                    totalSentences: entries.count,
                    totalChunks: totalChunks,
                    meanChunkReadingLength: totalChunks > 0 ? Double(totalChunkReadingChars) / Double(totalChunks) : 0,
                    top1ExactSentences: exactCount,
                    top1ExactRate: entries.isEmpty ? 0 : Double(exactCount) / Double(entries.count),
                    substantiveCandidateCount: subDist,
                    exactlyOneRate: totalChunks > 0 ? Double(cOne) / Double(totalChunks) : 0,
                    latencyMs: lat,
                    triggeredChunkCount: triggeredChunkCount,
                    triggeredClauseCount: triggeredClauseCount
                )
                allMetrics.append(runMetric)
                print(
                    String(
                        format: "[%@] %-14s | Exact=%d/%d (%.1f%%) | chunks=%d (avgLen=%.2f) | cand1Only=%.1f%% (mean=%.2f) | lat=%.2f/%.2f/%.2f ms | trig=%d(%d)",
                        plan.scenario,
                        (simMode.rawValue as NSString).utf8String ?? "",
                        exactCount,
                        entries.count,
                        runMetric.top1ExactRate * 100.0,
                        totalChunks,
                        runMetric.meanChunkReadingLength,
                        runMetric.exactlyOneRate * 100.0,
                        subDist.mean,
                        lat.meanMs,
                        lat.p50Ms,
                        lat.p95Ms,
                        triggeredChunkCount,
                        triggeredClauseCount
                    )
                )
            }
        }

        let report = ChunkSimReport(
            datasetFileName: datasetURL.lastPathComponent,
            zenzaiModelFileName: modelURL.lastPathComponent,
            zenzaiRightSideContext: zenzaiConfig.enableRightSideContext,
            zenzaiRichCandidates: zenzaiConfig.requestRichCandidates,
            zenzaiInferenceLimit: zenzaiConfig.inferenceLimit,
            runs: allMetrics
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(
            to: outputDir.appendingPathComponent("chunk_sim_metrics.json"),
            options: .atomic
        )
    }
}
