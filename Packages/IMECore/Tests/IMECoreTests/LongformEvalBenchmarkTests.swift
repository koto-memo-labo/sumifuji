import Foundation
import Testing
@testable import IMECore

// MARK: - 汎用連続長文データセットスキーマ

/// 連続長文ベンチマーク用の汎用データセット（将来的に青空文庫等の外部コーパスも同一形式で読み込み可能）。
struct LongformEvalDataset: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let name: String
    let description: String?
    let documents: [LongformEvalDocument]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case name
        case description
        case documents
    }

    var totalSentenceCount: Int {
        documents.reduce(0) { $0 + $1.sentences.count }
    }
}

/// 1 ドキュメント（記事・章・節）を表すモデル。
struct LongformEvalDocument: Codable, Equatable, Sendable {
    let id: String
    let genre: String
    let title: String
    let sentences: [LongformEvalSentence]
}

/// ドキュメント内の 1 文を表すモデル。
struct LongformEvalSentence: Codable, Equatable, Sendable {
    let id: String
    let reading: String
    let expected: String
    let targetTerms: [String]?

    enum CodingKeys: String, CodingKey {
        case id
        case reading
        case expected
        case targetTerms = "target_terms"
    }
}

// MARK: - 連続長文評価条件・結果モデル

/// 比較対象の 3 条件。
enum LongformConditionID: String, CaseIterable, Codable, Sendable {
    /// 条件 A: 文脈なし・リランカー OFF
    case condANoContext = "cond_a_no_context"
    /// 条件 B: 連続文脈あり・リランカー OFF（現在の KotoType 既定）
    case condBContextOff = "cond_b_context_off"
    /// 条件 C: 連続文脈あり・リランカー ON（AutoRerankingClausePostProcessor）
    case condCContextOn = "cond_c_context_on"

    var usesContext: Bool {
        switch self {
        case .condANoContext:
            return false
        case .condBContextOff, .condCContextOn:
            return true
        }
    }

    var enablesAutoRerank: Bool {
        self == .condCContextOn
    }
}

struct LongformClauseRecord: Codable, Equatable, Sendable {
    let reading: String
    let surface: String
    let originalSurface: String
    let wasAutoReranked: Bool
    let secondCandidateMatchesOriginal: Bool?

    enum CodingKeys: String, CodingKey {
        case reading
        case surface
        case originalSurface = "original_surface"
        case wasAutoReranked = "was_auto_reranked"
        case secondCandidateMatchesOriginal = "second_candidate_matches_original"
    }
}

struct LongformSentenceRunRecord: Codable, Equatable, Sendable {
    let id: String
    let docId: String
    let genre: String
    let sentenceIndex: Int
    let precedingLength: Int
    let windowTitleLength: Int
    let reading: String
    let expected: String
    let targetTerms: [String]
    let prediction: String
    let latencyMs: Double
    let readingInvariantPassed: Bool
    let clauses: [LongformClauseRecord]

    enum CodingKeys: String, CodingKey {
        case id
        case docId = "doc_id"
        case genre
        case sentenceIndex = "sentence_index"
        case precedingLength = "preceding_length"
        case windowTitleLength = "window_title_length"
        case reading
        case expected
        case targetTerms = "target_terms"
        case prediction
        case latencyMs = "latency_ms"
        case readingInvariantPassed = "reading_invariant_passed"
        case clauses
    }
}

struct LongformConditionRunReport: Codable, Equatable, Sendable {
    let conditionId: String
    let usesContext: Bool
    let enablesAutoRerank: Bool
    let totalSentences: Int
    let totalClauses: Int
    let triggeredSentenceCount: Int
    let triggeredClauseCount: Int
    let readingInvariantPassCount: Int
    let secondCandidateOriginalPassCount: Int
    let latencyMs: EvalLatencyMetrics
    let sentences: [LongformSentenceRunRecord]

    enum CodingKeys: String, CodingKey {
        case conditionId = "condition_id"
        case usesContext = "uses_context"
        case enablesAutoRerank = "enables_auto_rerank"
        case totalSentences = "total_sentences"
        case totalClauses = "total_clauses"
        case triggeredSentenceCount = "triggered_sentence_count"
        case triggeredClauseCount = "triggered_clause_count"
        case readingInvariantPassCount = "reading_invariant_pass_count"
        case secondCandidateOriginalPassCount = "second_candidate_original_pass_count"
        case latencyMs = "latency_ms"
        case sentences
    }
}

struct LongformOracleWrongClauseRecord: Codable, Equatable, Sendable {
    let sentenceId: String
    let docId: String
    let genre: String
    let caseClass: String
    let clauseIndex: Int
    let totalClauses: Int
    let clauseReading: String
    let coreReading: String
    let originalSurface: String
    let coreOriginalSurface: String
    let expectedSurface: String
    let coreExpectedSurface: String
    let dictionaryRank: Int?
    let inTop5: Bool
    let inTop20: Bool
    let dictionaryTop5: [String]
    let originalBoost: Double
    let expectedBoost: Double
    let expectedCoverage: Double
    let primaryDropReason: String
    let allFailedGuards: [String]
    let condCSurface: String
    let condCWasAutoReranked: Bool

    enum CodingKeys: String, CodingKey {
        case sentenceId = "sentence_id"
        case docId = "doc_id"
        case genre
        case caseClass = "case_class"
        case clauseIndex = "clause_index"
        case totalClauses = "total_clauses"
        case clauseReading = "clause_reading"
        case coreReading = "core_reading"
        case originalSurface = "original_surface"
        case coreOriginalSurface = "core_original_surface"
        case expectedSurface = "expected_surface"
        case coreExpectedSurface = "core_expected_surface"
        case dictionaryRank = "dictionary_rank"
        case inTop5 = "in_top5"
        case inTop20 = "in_top20"
        case dictionaryTop5 = "dictionary_top5"
        case originalBoost = "original_boost"
        case expectedBoost = "expected_boost"
        case expectedCoverage = "expected_coverage"
        case primaryDropReason = "primary_drop_reason"
        case allFailedGuards = "all_failed_guards"
        case condCSurface = "cond_c_surface"
        case condCWasAutoReranked = "cond_c_was_auto_reranked"
    }
}

struct LongformOracleReport: Codable, Equatable, Sendable {
    let totalSentences: Int
    let condBCorrectCount: Int
    let condBWrongCount: Int
    let singleClauseFixableCount: Int
    let multiIndependentClauseFixableCount: Int
    let multiAdjacentOrBoundaryMismatchCount: Int
    let evaluatedWrongClauseCount: Int
    let inTop5Count: Int
    let inTop20Count: Int
    let wrongClauses: [LongformOracleWrongClauseRecord]

    enum CodingKeys: String, CodingKey {
        case totalSentences = "total_sentences"
        case condBCorrectCount = "cond_b_correct_count"
        case condBWrongCount = "cond_b_wrong_count"
        case singleClauseFixableCount = "single_clause_fixable_count"
        case multiIndependentClauseFixableCount = "multi_independent_clause_fixable_count"
        case multiAdjacentOrBoundaryMismatchCount = "multi_adjacent_or_boundary_mismatch_count"
        case evaluatedWrongClauseCount = "evaluated_wrong_clause_count"
        case inTop5Count = "in_top5_count"
        case inTop20Count = "in_top20_count"
        case wrongClauses = "wrong_clauses"
    }
}

struct LongformBenchmarkReport: Codable, Equatable, Sendable {
    let datasetFileName: String
    let datasetName: String
    let documentCount: Int
    let totalSentenceCount: Int
    let historyWindowMaxCharacters: Int
    let zenzaiModelFileName: String
    let zenzaiInferenceLimit: Int
    let zenzaiRichCandidates: Bool
    let zenzaiRightSideContext: Bool
    let zenzaiMaxLeftContextLength: Int
    let zenzaiIsCPUOnly: Bool
    let dynamicKatakanaEnabled: Bool?
    let dynamicKatakanaIncludeTitle: Bool?
    let dynamicKatakanaMinLength: Int?
    let dynamicKatakanaBaseValue: Float?
    let clauseRerankScanMax: Int?
    let clauseRerankProximityFloor: Double?
    let clauseRerankTwoCharPartialMinBoost: Double?
    let conditions: [LongformConditionRunReport]
    let oracleCondB: LongformOracleReport

    enum CodingKeys: String, CodingKey {
        case datasetFileName = "dataset_file_name"
        case datasetName = "dataset_name"
        case documentCount = "document_count"
        case totalSentenceCount = "total_sentence_count"
        case historyWindowMaxCharacters = "history_window_max_characters"
        case zenzaiModelFileName = "zenzai_model_file_name"
        case zenzaiInferenceLimit = "zenzai_inference_limit"
        case zenzaiRichCandidates = "zenzai_rich_candidates"
        case zenzaiRightSideContext = "zenzai_right_side_context"
        case zenzaiMaxLeftContextLength = "zenzai_max_left_context_length"
        case zenzaiIsCPUOnly = "zenzai_is_cpu_only"
        case dynamicKatakanaEnabled = "dynamic_katakana_enabled"
        case dynamicKatakanaIncludeTitle = "dynamic_katakana_include_title"
        case dynamicKatakanaMinLength = "dynamic_katakana_min_length"
        case dynamicKatakanaBaseValue = "dynamic_katakana_base_value"
        case clauseRerankScanMax = "clause_rerank_scan_max"
        case clauseRerankProximityFloor = "clause_rerank_proximity_floor"
        case clauseRerankTwoCharPartialMinBoost = "clause_rerank_two_char_partial_min_boost"
        case conditions
        case oracleCondB = "oracle_cond_b"
    }
}

// MARK: - 連続文脈評価ランナー

enum LongformEvalError: Error, Equatable, CustomStringConvertible, Sendable {
    case invalidHistoryMaxSpecification(String)
    case zenzaiUnavailable(isCompiled: Bool, hasModel: Bool)
    case zenzaiWarmupFailed(modelFileName: String)
    case zenzaiFellBack(condition: String, sentenceId: String)

    var description: String {
        switch self {
        case .invalidHistoryMaxSpecification(let raw):
            return "KOTOTYPE_LONGFORM_HISTORY_MAX の指定が不正です: \"\(raw)\"（1 以上の正の整数を指定してください）"
        case .zenzaiUnavailable(let isCompiled, let hasModel):
            return "Zenzai を利用できません（isCompiled=\(isCompiled), hasModel=\(hasModel)）。--traits Zenzai と GGUF モデル配置を確認してください。"
        case .zenzaiWarmupFailed(let modelFileName):
            return "Zenzai モデルのウォームアップに失敗しました（model=\(modelFileName)）。"
        case .zenzaiFellBack(let condition, let sentenceId):
            return "条件 \(condition) の文 \(sentenceId) の変換中に Zenzai がフォールバック無効化されました。"
        }
    }
}

enum LongformEvalRunner {
    static let runEnabledEnvKey = "KOTOTYPE_RUN_LONGFORM_EVAL"
    static let ablationEnabledEnvKey = "KOTOTYPE_RUN_LONGFORM_ABLATION"
    static let datasetEnvKey = "KOTOTYPE_LONGFORM_DATASET"
    static let outputDirEnvKey = "KOTOTYPE_LONGFORM_OUTPUT_DIR"
    static let historyMaxEnvKey = "KOTOTYPE_LONGFORM_HISTORY_MAX"

    static func resolveHistoryMaxCharacters(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Int {
        guard let raw = environment[historyMaxEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return CommittedHistoryBuffer.defaultMaxCharacterCount
        }
        guard let parsed = Int(raw), parsed >= 1 else {
            throw LongformEvalError.invalidHistoryMaxSpecification(raw)
        }
        return parsed
    }

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment[runEnabledEnvKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    static var isAblationEnabled: Bool {
        ProcessInfo.processInfo.environment[ablationEnabledEnvKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    static func defaultDatasetURL(filePath: StaticString = #filePath) -> URL {
        EvalDatasetExporter.defaultEvalDirectoryURL(filePath: filePath)
            .appendingPathComponent("eval_dataset_longform_v1.json", isDirectory: false)
            .standardizedFileURL
    }

    static func defaultOutputDirectoryURL(filePath: StaticString = #filePath) -> URL {
        EvalDatasetExporter.defaultEvalDirectoryURL(filePath: filePath)
            .appendingPathComponent("outputs", isDirectory: true)
            .appendingPathComponent("longform_v1", isDirectory: true)
            .standardizedFileURL
    }

    static func resolveDatasetURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        filePath: StaticString = #filePath
    ) -> URL {
        if let raw = environment[datasetEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                return URL(fileURLWithPath: expanded, isDirectory: false).standardizedFileURL
            }
            return EvalDatasetExporter.repositoryRootURL(filePath: filePath)
                .appendingPathComponent(expanded, isDirectory: false)
                .standardizedFileURL
        }
        return defaultDatasetURL(filePath: filePath)
    }

    static func resolveOutputDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        filePath: StaticString = #filePath
    ) -> URL {
        if let raw = environment[outputDirEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            }
            return EvalDatasetExporter.repositoryRootURL(filePath: filePath)
                .appendingPathComponent(expanded, isDirectory: true)
                .standardizedFileURL
        }
        return defaultOutputDirectoryURL(filePath: filePath)
    }

    static func loadDataset(from url: URL) throws -> LongformEvalDataset {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(LongformEvalDataset.self, from: data)
    }

    /// 連続文脈シミュレーションで各文に供給する `InputContext` 列を構築する。
    /// - `useContext == false`（条件 A）: 常に `precedingText = ""`・`windowTitle = ""`。
    /// - `useContext == true`（条件 B / C）: ドキュメント先頭で `CommittedHistoryBuffer`（既定 2,000 文字）を初期化し、
    ///   1 文ごとに前文までの正解テキスト（`expected`）を連結して `precedingText` へ渡す。
    static func buildDocumentContexts(
        document: LongformEvalDocument,
        useContext: Bool,
        maxHistoryCharacters: Int = CommittedHistoryBuffer.defaultMaxCharacterCount
    ) -> [InputContext] {
        buildDocumentContexts(
            document: document,
            usePrecedingText: useContext,
            useWindowTitle: useContext,
            maxHistoryCharacters: maxHistoryCharacters
        )
    }

    /// `precedingText` と `windowTitle` を独立に ON/OFF して各文の `InputContext` 列を構築する。
    static func buildDocumentContexts(
        document: LongformEvalDocument,
        usePrecedingText: Bool,
        useWindowTitle: Bool,
        maxHistoryCharacters: Int = CommittedHistoryBuffer.defaultMaxCharacterCount
    ) -> [InputContext] {
        var contexts: [InputContext] = []
        contexts.reserveCapacity(document.sentences.count)

        var history = CommittedHistoryBuffer(maxCharacterCount: maxHistoryCharacters)
        for sentence in document.sentences {
            contexts.append(
                InputContext(
                    windowTitle: useWindowTitle ? document.title : "",
                    precedingText: usePrecedingText ? history.currentText : "",
                    followingText: "",
                    isSecureField: false,
                    isHistoryFallback: false
                )
            )
            if usePrecedingText {
                history.append(sentence.expected)
            }
        }
        return contexts
    }

    struct RawConditionExecution {
        let report: LongformConditionRunReport
        let clausesBySentenceId: [String: [ConversionClause]]
        let contextBySentenceId: [String: InputContext]
    }

    static func runCondition(
        _ condition: LongformConditionID,
        dataset: LongformEvalDataset,
        converter: any ClauseAwareConverter,
        maxHistoryCharacters: Int = CommittedHistoryBuffer.defaultMaxCharacterCount,
        beforeEachSentence: (() -> Void)? = nil,
        afterEachSentence: ((String) throws -> Void)? = nil
    ) throws -> RawConditionExecution {
        var records: [LongformSentenceRunRecord] = []
        records.reserveCapacity(dataset.totalSentenceCount)
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(dataset.totalSentenceCount)
        var clausesBySentenceId: [String: [ConversionClause]] = [:]
        var contextBySentenceId: [String: InputContext] = [:]

        var totalClauses = 0
        var triggeredSentenceCount = 0
        var triggeredClauseCount = 0
        var readingInvariantPassCount = 0
        var secondCandidateOriginalPassCount = 0

        let clock = ContinuousClock()

        for document in dataset.documents {
            let contexts = buildDocumentContexts(
                document: document,
                useContext: condition.usesContext,
                maxHistoryCharacters: maxHistoryCharacters
            )
            for (index, (sentence, context)) in zip(document.sentences, contexts).enumerated() {
                beforeEachSentence?()
                let start = clock.now
                let result = converter.convertWithClauses(
                    segments: [.kana(sentence.reading)],
                    context: context
                )
                let elapsed = start.duration(to: clock.now)
                let elapsedMs = durationMilliseconds(elapsed)
                try afterEachSentence?(sentence.id)

                latenciesMs.append(elapsedMs)
                clausesBySentenceId[sentence.id] = result.clauses
                contextBySentenceId[sentence.id] = context

                let joinedSurface = result.clauses.map(\.surface).joined()
                let rawPrimary = joinedSurface.isEmpty
                    ? (result.fullCandidates.first?.text ?? sentence.reading)
                    : joinedSurface
                let prediction = EvalDatasetExporter.sanitizeSingleLine(rawPrimary, fallback: sentence.reading)

                let readingInvariantPassed = (result.clauses.map(\.reading).joined() == sentence.reading)
                if readingInvariantPassed {
                    readingInvariantPassCount += 1
                }

                totalClauses += result.clauses.count
                var clauseRecords: [LongformClauseRecord] = []
                clauseRecords.reserveCapacity(result.clauses.count)
                var sentenceTriggered = false

                for clause in result.clauses {
                    let secondMatches: Bool?
                    if clause.wasAutoReranked {
                        sentenceTriggered = true
                        triggeredClauseCount += 1
                        let matches = clause.candidates.count >= 2
                            && clause.candidates[1].text == clause.originalSurface
                        if matches {
                            secondCandidateOriginalPassCount += 1
                        }
                        secondMatches = matches
                    } else {
                        secondMatches = nil
                    }
                    clauseRecords.append(
                        LongformClauseRecord(
                            reading: clause.reading,
                            surface: clause.surface,
                            originalSurface: clause.originalSurface,
                            wasAutoReranked: clause.wasAutoReranked,
                            secondCandidateMatchesOriginal: secondMatches
                        )
                    )
                }

                if sentenceTriggered {
                    triggeredSentenceCount += 1
                }

                records.append(
                    LongformSentenceRunRecord(
                        id: sentence.id,
                        docId: document.id,
                        genre: document.genre,
                        sentenceIndex: index,
                        precedingLength: context.precedingText?.count ?? 0,
                        windowTitleLength: context.windowTitle?.count ?? 0,
                        reading: sentence.reading,
                        expected: sentence.expected,
                        targetTerms: sentence.targetTerms ?? [],
                        prediction: prediction,
                        latencyMs: elapsedMs,
                        readingInvariantPassed: readingInvariantPassed,
                        clauses: clauseRecords
                    )
                )
            }
        }

        // ウォームアップは条件実行前に完了させているため全 40 文を定常サンプルとして集計する。
        let latencyMetrics = EvalDatasetExporter.computeLatencyMetrics(
            samplesMs: latenciesMs,
            warmupSkipCount: 0
        )

        let report = LongformConditionRunReport(
            conditionId: condition.rawValue,
            usesContext: condition.usesContext,
            enablesAutoRerank: condition.enablesAutoRerank,
            totalSentences: records.count,
            totalClauses: totalClauses,
            triggeredSentenceCount: triggeredSentenceCount,
            triggeredClauseCount: triggeredClauseCount,
            readingInvariantPassCount: readingInvariantPassCount,
            secondCandidateOriginalPassCount: secondCandidateOriginalPassCount,
            latencyMs: latencyMetrics,
            sentences: records
        )
        return RawConditionExecution(
            report: report,
            clausesBySentenceId: clausesBySentenceId,
            contextBySentenceId: contextBySentenceId
        )
    }

    // MARK: - 条件 B 誤答文節の軽量辞書 Oracle 診断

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

    private static func alignWrongClauses(
        clauses: [ConversionClause],
        expected: String
    ) -> CaseErrorStructure {
        let surfaces = clauses.map(\.originalSurface)
        let joined = surfaces.joined()

        var alignedExpected = expected
        if joined.hasSuffix("。") && !alignedExpected.hasSuffix("。") {
            alignedExpected += "。"
        } else if !joined.hasSuffix("。") && alignedExpected.hasSuffix("。") {
            alignedExpected = EvalDatasetExporter.normalizeTrailingPeriod(alignedExpected)
        }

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
            singleMatches.append((i, middle, abs(middle.count - surfaces[i].count)))
        }
        if let best = singleMatches.min(by: { $0.lenDiff < $1.lenDiff }) {
            return .singleClause(clauseIndex: best.index, expectedSurface: best.expectedSurface)
        }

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

    static func diagnoseCondBOracle(
        dataset: LongformEvalDataset,
        condB: RawConditionExecution,
        condC: RawConditionExecution,
        lookup: any ClauseDictionaryLookup,
        postProcessor: AutoRerankingClausePostProcessor = AutoRerankingClausePostProcessor()
    ) -> LongformOracleReport {
        let config = postProcessor.configuration
        let scorer = ContextLexicalScorer(configuration: config.rerankingConfiguration)

        var condBCorrect = 0
        var condBWrong = 0
        var singleFixable = 0
        var multiIndependent = 0
        var multiAdjacent = 0
        var wrongRecords: [LongformOracleWrongClauseRecord] = []

        for document in dataset.documents {
            for sentence in document.sentences {
                guard let clauses = condB.clausesBySentenceId[sentence.id],
                      let context = condB.contextBySentenceId[sentence.id] else {
                    continue
                }
                let condBSurface = EvalDatasetExporter.normalizeTrailingPeriod(
                    clauses.map(\.surface).joined()
                )
                let normExpected = EvalDatasetExporter.normalizeTrailingPeriod(sentence.expected)
                if condBSurface == normExpected {
                    condBCorrect += 1
                    continue
                }
                condBWrong += 1

                let structure = alignWrongClauses(clauses: clauses, expected: sentence.expected)
                let targets: [AlignedWrongClause]
                switch structure {
                case .singleClause(let idx, let expSurf):
                    singleFixable += 1
                    targets = [AlignedWrongClause(clauseIndex: idx, expectedSurface: expSurf)]
                case .multiIndependent(let list):
                    multiIndependent += 1
                    targets = list
                case .multiAdjacentOrBoundary(let list):
                    multiAdjacent += 1
                    targets = list
                }

                let sources = scorer.buildContextSources(
                    from: context,
                    includeHistoryFallback: config.allowHistoryFallbackOnly
                )
                let condCClauses = condC.clausesBySentenceId[sentence.id]

                for target in targets {
                    let clause = clauses[target.clauseIndex]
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
                    if !trailingPunct.isEmpty && target.expectedSurface.hasSuffix(trailingPunct) {
                        coreExpectedSurface = String(target.expectedSurface.dropLast(trailingPunct.count))
                    } else {
                        let (strippedExp, _) = AutoRerankingClausePostProcessor.splitTrailingPunctuation(target.expectedSurface)
                        coreExpectedSurface = strippedExp.isEmpty ? target.expectedSurface : strippedExp
                    }

                    let dictCandidates = coreReading.isEmpty
                        ? []
                        : lookup.lookupDictionaryCandidates(reading: coreReading, maxCount: 20)
                    let dictTexts = dictCandidates.map(\.text)
                    let dictionaryRank = dictTexts.firstIndex(of: coreExpectedSurface).map { $0 + 1 }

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

                    var failedGuards: [String] = []
                    if sources.isEmpty { failedGuards.append("context_empty") }
                    if clause.kind != .kana { failedGuards.append("non_kana") }
                    if coreReading.count < config.minCoreReadingLength { failedGuards.append("reading_too_short") }
                    if coreReading.count > config.maxCoreReadingLength { failedGuards.append("reading_too_long") }
                    if coreReading.contains("、") || coreReading.contains("。") { failedGuards.append("internal_punctuation") }
                    if !trailingMatchesOriginal { failedGuards.append("trailing_punct_mismatch") }
                    if originalEval.boost > 0 { failedGuards.append("original_already_matched") }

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

                    let actualCondCClause = (condCClauses != nil && target.clauseIndex < condCClauses!.count)
                        ? condCClauses![target.clauseIndex]
                        : clause

                    let primaryReason: String
                    if actualCondCClause.surface == target.expectedSurface {
                        primaryReason = "passed_and_promoted"
                    } else if let first = failedGuards.first {
                        primaryReason = first
                    } else {
                        primaryReason = "lost_or_tied_to_other_candidate"
                    }

                    wrongRecords.append(
                        LongformOracleWrongClauseRecord(
                            sentenceId: sentence.id,
                            docId: document.id,
                            genre: document.genre,
                            caseClass: structure.label,
                            clauseIndex: target.clauseIndex,
                            totalClauses: clauses.count,
                            clauseReading: clause.reading,
                            coreReading: coreReading,
                            originalSurface: clause.originalSurface,
                            coreOriginalSurface: coreOriginalSurface,
                            expectedSurface: target.expectedSurface,
                            coreExpectedSurface: coreExpectedSurface,
                            dictionaryRank: dictionaryRank,
                            inTop5: dictionaryRank.map { $0 <= 5 } ?? false,
                            inTop20: dictionaryRank != nil,
                            dictionaryTop5: Array(dictTexts.prefix(5)),
                            originalBoost: originalEval.boost,
                            expectedBoost: expectedEval.boost,
                            expectedCoverage: expectedEval.contentTokenCoverage,
                            primaryDropReason: primaryReason,
                            allFailedGuards: failedGuards,
                            condCSurface: actualCondCClause.surface,
                            condCWasAutoReranked: actualCondCClause.wasAutoReranked
                        )
                    )
                }
            }
        }

        let inTop5Count = wrongRecords.filter(\.inTop5).count
        let inTop20Count = wrongRecords.filter(\.inTop20).count

        return LongformOracleReport(
            totalSentences: dataset.totalSentenceCount,
            condBCorrectCount: condBCorrect,
            condBWrongCount: condBWrong,
            singleClauseFixableCount: singleFixable,
            multiIndependentClauseFixableCount: multiIndependent,
            multiAdjacentOrBoundaryMismatchCount: multiAdjacent,
            evaluatedWrongClauseCount: wrongRecords.count,
            inTop5Count: inTop5Count,
            inTop20Count: inTop20Count,
            wrongClauses: wrongRecords
        )
    }

    private static func durationMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0
            + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }

    // MARK: - A / B_noTitle / B_withTitle 切り分け計測用

    struct AblationSentenceRecord: Codable, Equatable, Sendable {
        let id: String
        let docId: String
        let genre: String
        let sentenceIndex: Int
        let precedingLength: Int
        let zenzaiTopic: String
        let zenzaiLeftContext: String
        let reading: String
        let expected: String
        let prediction: String
        let latencyMs: Double

        enum CodingKeys: String, CodingKey {
            case id
            case docId = "doc_id"
            case genre
            case sentenceIndex = "sentence_index"
            case precedingLength = "preceding_length"
            case zenzaiTopic = "zenzai_topic"
            case zenzaiLeftContext = "zenzai_left_context"
            case reading
            case expected
            case prediction
            case latencyMs = "latency_ms"
        }
    }

    struct AblationConditionReport: Codable, Equatable, Sendable {
        let conditionId: String
        let usePrecedingText: Bool
        let useWindowTitle: Bool
        let totalSentences: Int
        let latencyMs: EvalLatencyMetrics
        let sentences: [AblationSentenceRecord]

        enum CodingKeys: String, CodingKey {
            case conditionId = "condition_id"
            case usePrecedingText = "use_preceding_text"
            case useWindowTitle = "use_window_title"
            case totalSentences = "total_sentences"
            case latencyMs = "latency_ms"
            case sentences
        }
    }

    struct AblationBenchmarkReport: Codable, Equatable, Sendable {
        let datasetFileName: String
        let datasetName: String
        let documentCount: Int
        let totalSentenceCount: Int
        let historyWindowMaxCharacters: Int
        let zenzaiModelFileName: String
        let zenzaiMaxTopicLength: Int
        let zenzaiMaxLeftContextLength: Int
        let zenzaiRightSideContext: Bool
        let conditions: [AblationConditionReport]

        enum CodingKeys: String, CodingKey {
            case datasetFileName = "dataset_file_name"
            case datasetName = "dataset_name"
            case documentCount = "document_count"
            case totalSentenceCount = "total_sentence_count"
            case historyWindowMaxCharacters = "history_window_max_characters"
            case zenzaiModelFileName = "zenzai_model_file_name"
            case zenzaiMaxTopicLength = "zenzai_max_topic_length"
            case zenzaiMaxLeftContextLength = "zenzai_max_left_context_length"
            case zenzaiRightSideContext = "zenzai_right_side_context"
            case conditions
        }
    }

    static func runAblationCondition(
        conditionId: String,
        usePrecedingText: Bool,
        useWindowTitle: Bool,
        dataset: LongformEvalDataset,
        converter: any ClauseAwareConverter,
        zenzaiConfig: ZenzaiConfiguration,
        maxHistoryCharacters: Int = CommittedHistoryBuffer.defaultMaxCharacterCount,
        beforeEachSentence: (() -> Void)? = nil,
        afterEachSentence: ((String) throws -> Void)? = nil
    ) throws -> AblationConditionReport {
        var records: [AblationSentenceRecord] = []
        records.reserveCapacity(dataset.totalSentenceCount)
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(dataset.totalSentenceCount)
        let clock = ContinuousClock()

        for document in dataset.documents {
            let contexts = buildDocumentContexts(
                document: document,
                usePrecedingText: usePrecedingText,
                useWindowTitle: useWindowTitle,
                maxHistoryCharacters: maxHistoryCharacters
            )
            for (index, (sentence, context)) in zip(document.sentences, contexts).enumerated() {
                beforeEachSentence?()
                let start = clock.now
                let result = converter.convertWithClauses(
                    segments: [.kana(sentence.reading)],
                    context: context
                )
                let elapsedMs = durationMilliseconds(start.duration(to: clock.now))
                try afterEachSentence?(sentence.id)

                latenciesMs.append(elapsedMs)
                let joinedSurface = result.clauses.map(\.surface).joined()
                let rawPrimary = joinedSurface.isEmpty
                    ? (result.fullCandidates.first?.text ?? sentence.reading)
                    : joinedSurface
                let prediction = EvalDatasetExporter.sanitizeSingleLine(rawPrimary, fallback: sentence.reading)

                let zenzaiTopic = zenzaiConfig.enableWindowTitleAsTopic
                    ? (ContextTextExtractor.trimWindowTitle(
                        context.windowTitle,
                        maxLength: AzooKeyConverter.maxTopicLength
                    ) ?? "")
                    : ""
                let zenzaiLeft = ContextTextExtractor.trimPreceding(
                    context.precedingText,
                    maxLength: zenzaiConfig.maxLeftContextLength
                ) ?? ""

                records.append(
                    AblationSentenceRecord(
                        id: sentence.id,
                        docId: document.id,
                        genre: document.genre,
                        sentenceIndex: index,
                        precedingLength: context.precedingText?.count ?? 0,
                        zenzaiTopic: zenzaiTopic,
                        zenzaiLeftContext: zenzaiLeft,
                        reading: sentence.reading,
                        expected: sentence.expected,
                        prediction: prediction,
                        latencyMs: elapsedMs
                    )
                )
            }
        }

        return AblationConditionReport(
            conditionId: conditionId,
            usePrecedingText: usePrecedingText,
            useWindowTitle: useWindowTitle,
            totalSentences: records.count,
            latencyMs: EvalDatasetExporter.computeLatencyMetrics(samplesMs: latenciesMs, warmupSkipCount: 0),
            sentences: records
        )
    }
}

// MARK: - テストスイート

@Suite("連続長文ベンチマーク（文脈追従・自動リランカー効果検証）")
struct LongformEvalBenchmarkTests {
    // MARK: - 常時実行される軽量な整合性テスト

    @Test("eval_dataset_longform_v1.json が正常に読み込め、3ジャンル40文の必須項目と読み整合が整っている")
    func validatesLongformDatasetSchema() throws {
        let url = LongformEvalRunner.defaultDatasetURL()
        #expect(FileManager.default.fileExists(atPath: url.path))

        let dataset = try LongformEvalRunner.loadDataset(from: url)
        #expect(dataset.schemaVersion == 1)
        #expect(dataset.documents.count == 3)
        #expect(dataset.documents.map(\.genre) == ["news", "novel", "tech"])
        #expect(dataset.totalSentenceCount == 40)

        var seenIds = Set<String>()
        for doc in dataset.documents {
            #expect(!doc.id.isEmpty)
            #expect(!doc.title.isEmpty)
            #expect(doc.sentences.count >= 12 && doc.sentences.count <= 15)
            for sentence in doc.sentences {
                #expect(seenIds.insert(sentence.id).inserted, "文 ID 重複: \(sentence.id)")
                #expect(!sentence.reading.isEmpty)
                #expect(!sentence.expected.isEmpty)
                for term in sentence.targetTerms ?? [] {
                    #expect(
                        sentence.expected.contains(term),
                        "[\(sentence.id)] target_term '\(term)' が expected に含まれません"
                    )
                }
            }
        }
    }

    @Test("連続文脈ウィンドウがドキュメント先頭でリセットされ CommittedHistoryBuffer 上限で末尾保持される")
    func buildsContinuousPrecedingContextMatchingHistoryBufferSpec() {
        let doc = LongformEvalDocument(
            id: "doc_test",
            genre: "tech",
            title: "テスト記事タイトル",
            sentences: [
                LongformEvalSentence(id: "s1", reading: "あいう", expected: String(repeating: "あ", count: 200), targetTerms: nil),
                LongformEvalSentence(id: "s2", reading: "えおか", expected: String(repeating: "い", count: 150), targetTerms: nil),
                LongformEvalSentence(id: "s3", reading: "きくけ", expected: "ううう", targetTerms: nil),
            ]
        )

        // 条件 A（文脈なし）
        let noCtx = LongformEvalRunner.buildDocumentContexts(document: doc, useContext: false)
        #expect(noCtx.count == 3)
        for ctx in noCtx {
            #expect(ctx.windowTitle == "")
            #expect(ctx.precedingText == "")
            #expect(ctx.followingText == "")
            #expect(ctx.isSecureField == false)
            #expect(ctx.isHistoryFallback == false)
        }

        // 条件 B / C（連続文脈あり・明示上限 300 文字）
        let withCtx300 = LongformEvalRunner.buildDocumentContexts(
            document: doc,
            useContext: true,
            maxHistoryCharacters: 300
        )
        #expect(withCtx300.count == 3)
        #expect(withCtx300[0].windowTitle == "テスト記事タイトル")
        #expect(withCtx300[0].precedingText == "")
        #expect(withCtx300[1].precedingText == String(repeating: "あ", count: 200))
        // 200 + 150 = 350 文字 → 上限 300 文字に丸められ、先頭 50 文字の「あ」が落ちる
        #expect(withCtx300[2].precedingText?.count == 300)
        #expect(
            withCtx300[2].precedingText
                == String(repeating: "あ", count: 150) + String(repeating: "い", count: 150)
        )

        // デフォルト上限（2,000 文字）では 350 文字が全量保持され、2,000 文字超過時のみ末尾保持される
        let longDoc = LongformEvalDocument(
            id: "doc_long_test",
            genre: "tech",
            title: "長文テスト",
            sentences: [
                LongformEvalSentence(id: "l1", reading: "あいう", expected: String(repeating: "あ", count: 1_200), targetTerms: nil),
                LongformEvalSentence(id: "l2", reading: "えおか", expected: String(repeating: "い", count: 1_100), targetTerms: nil),
                LongformEvalSentence(id: "l3", reading: "きくけ", expected: "ううう", targetTerms: nil),
            ]
        )
        let withDefaultCtx = LongformEvalRunner.buildDocumentContexts(
            document: longDoc,
            useContext: true
        )
        #expect(withDefaultCtx[1].precedingText?.count == 1_200)
        #expect(withDefaultCtx[2].precedingText?.count == 2_000)
        #expect(
            withDefaultCtx[2].precedingText
                == String(repeating: "あ", count: 900) + String(repeating: "い", count: 1_100)
        )
    }

    @Test("KOTOTYPE_LONGFORM_HISTORY_MAX 環境変数の解決と異常値バリデーションが正しく動作する")
    func resolvesHistoryMaxCharactersFromEnvironment() throws {
        #expect(try LongformEvalRunner.resolveHistoryMaxCharacters(environment: [:]) == 2_000)
        #expect(
            try LongformEvalRunner.resolveHistoryMaxCharacters(
                environment: [LongformEvalRunner.historyMaxEnvKey: "  "]
            ) == 2_000
        )
        #expect(
            try LongformEvalRunner.resolveHistoryMaxCharacters(
                environment: [LongformEvalRunner.historyMaxEnvKey: "300"]
            ) == 300
        )
        #expect(
            try LongformEvalRunner.resolveHistoryMaxCharacters(
                environment: [LongformEvalRunner.historyMaxEnvKey: "1000"]
            ) == 1_000
        )
        #expect(throws: LongformEvalError.invalidHistoryMaxSpecification("0")) {
            _ = try LongformEvalRunner.resolveHistoryMaxCharacters(
                environment: [LongformEvalRunner.historyMaxEnvKey: "0"]
            )
        }
        #expect(throws: LongformEvalError.invalidHistoryMaxSpecification("abc")) {
            _ = try LongformEvalRunner.resolveHistoryMaxCharacters(
                environment: [LongformEvalRunner.historyMaxEnvKey: "abc"]
            )
        }
    }

    // MARK: - 環境変数 KOTOTYPE_RUN_LONGFORM_EVAL=1 指定時のみ実行される実推論ベンチマーク

    @Test(
        "連続長文データセットで条件 A / B / C を実測し結果 JSON と Oracle 診断を書き出す",
        .enabled(if: LongformEvalRunner.isEnabled)
    )
    func runsContinuousLongformBenchmarkAndWritesReport() throws {
        let environment = ProcessInfo.processInfo.environment
        let datasetURL = LongformEvalRunner.resolveDatasetURL(environment: environment)
        let outputDirURL = LongformEvalRunner.resolveOutputDirectoryURL(environment: environment)
        let dataset = try LongformEvalRunner.loadDataset(from: datasetURL)
        #expect(dataset.totalSentenceCount > 0)

        let isZenzaiCompiled = ZenzaiBackendAvailability.isCompiled
        let resolvedModelURL = try EvalDatasetExporter.resolveModelURL(environment: environment)
        guard isZenzaiCompiled, let modelURL = resolvedModelURL else {
            throw LongformEvalError.zenzaiUnavailable(
                isCompiled: isZenzaiCompiled,
                hasModel: resolvedModelURL != nil
            )
        }

        let zenzaiOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: environment)
        let dynamicKatakanaConfig = try EvalDatasetExporter.resolveDynamicKatakanaConfiguration(environment: environment)
        let autoRerankConfig = try EvalDatasetExporter.resolveAutoRerankingConfiguration(environment: environment)
        let historyMax = try LongformEvalRunner.resolveHistoryMaxCharacters(environment: environment)
        let zenzaiConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            inferenceLimit: zenzaiOverrides.inferenceLimit,
            requestRichCandidates: zenzaiOverrides.requestRichCandidates,
            enableRightSideContext: zenzaiOverrides.enableRightSideContext
        )

        // 条件 A / B 用（NoOpClausePostProcessor）と条件 C 用（AutoRerankingClausePostProcessor）で
        // 同一のウォームアップ済み Zenzai ベース変換器を共用する。
        let baseZenzai = AzooKeyConverter(
            preloadDictionary: true,
            zenzaiConfiguration: zenzaiConfig,
            clausePostProcessor: NoOpClausePostProcessor(),
            dynamicKatakanaConfiguration: dynamicKatakanaConfig
        )
        guard baseZenzai.warmUpZenzai() else {
            throw LongformEvalError.zenzaiWarmupFailed(modelFileName: modelURL.lastPathComponent)
        }

        let autoRerankProcessor = AutoRerankingClausePostProcessor(configuration: autoRerankConfig)
        let hybridOff = ContextRerankingConverter(
            base: baseZenzai,
            clausePostProcessor: NoOpClausePostProcessor()
        )
        let hybridOn = ContextRerankingConverter(
            base: baseZenzai,
            clausePostProcessor: autoRerankProcessor
        )

        // 計測開始前の定常化ウォームアップ（Metal カーネル・辞書キャッシュの初回スパイクを除外）
        let warmupReadings = [
            "ほんじつはせいてんなり。",
            "きぞんのしようとのごかんせいをたもつせっけいがかかせない。",
            "ちいきぼうさいけいかくのかいていとかんれんじょうれいのしこう。",
        ]
        for reading in warmupReadings {
            baseZenzai.purgeZenzaiMemoizationCache()
            _ = hybridOff.convertWithClauses(segments: [.kana(reading)], context: .empty)
        }

        let execA = try LongformEvalRunner.runCondition(
            .condANoContext,
            dataset: dataset,
            converter: hybridOff,
            maxHistoryCharacters: historyMax,
            beforeEachSentence: { baseZenzai.purgeZenzaiMemoizationCache() },
            afterEachSentence: { sid in
                if baseZenzai.isZenzaiDisabledForFallback {
                    throw LongformEvalError.zenzaiFellBack(condition: "cond_a_no_context", sentenceId: sid)
                }
            }
        )

        let execB = try LongformEvalRunner.runCondition(
            .condBContextOff,
            dataset: dataset,
            converter: hybridOff,
            maxHistoryCharacters: historyMax,
            beforeEachSentence: { baseZenzai.purgeZenzaiMemoizationCache() },
            afterEachSentence: { sid in
                if baseZenzai.isZenzaiDisabledForFallback {
                    throw LongformEvalError.zenzaiFellBack(condition: "cond_b_context_off", sentenceId: sid)
                }
            }
        )

        let execC = try LongformEvalRunner.runCondition(
            .condCContextOn,
            dataset: dataset,
            converter: hybridOn,
            maxHistoryCharacters: historyMax,
            beforeEachSentence: { baseZenzai.purgeZenzaiMemoizationCache() },
            afterEachSentence: { sid in
                if baseZenzai.isZenzaiDisabledForFallback {
                    throw LongformEvalError.zenzaiFellBack(condition: "cond_c_context_on", sentenceId: sid)
                }
            }
        )

        // 条件 B の誤答文節に対する軽量辞書 Oracle 診断
        let oracleCondB = LongformEvalRunner.diagnoseCondBOracle(
            dataset: dataset,
            condB: execB,
            condC: execC,
            lookup: baseZenzai,
            postProcessor: autoRerankProcessor
        )

        let report = LongformBenchmarkReport(
            datasetFileName: datasetURL.lastPathComponent,
            datasetName: dataset.name,
            documentCount: dataset.documents.count,
            totalSentenceCount: dataset.totalSentenceCount,
            historyWindowMaxCharacters: historyMax,
            zenzaiModelFileName: modelURL.lastPathComponent,
            zenzaiInferenceLimit: zenzaiConfig.inferenceLimit,
            zenzaiRichCandidates: zenzaiConfig.requestRichCandidates,
            zenzaiRightSideContext: zenzaiConfig.enableRightSideContext,
            zenzaiMaxLeftContextLength: zenzaiConfig.maxLeftContextLength,
            zenzaiIsCPUOnly: ZenzaiBackendAvailability.isCPUOnly,
            dynamicKatakanaEnabled: dynamicKatakanaConfig.isEnabled,
            dynamicKatakanaIncludeTitle: dynamicKatakanaConfig.includeWindowTitle,
            dynamicKatakanaMinLength: dynamicKatakanaConfig.minimumLength,
            dynamicKatakanaBaseValue: dynamicKatakanaConfig.baseEntryValue,
            clauseRerankScanMax: autoRerankConfig.rerankingConfiguration.maxPrecedingScanLength,
            clauseRerankProximityFloor: autoRerankConfig.rerankingConfiguration.proximityFloorRatio,
            clauseRerankTwoCharPartialMinBoost: autoRerankConfig.minimumTwoCharPartialPromotionBoost,
            conditions: [execA.report, execB.report, execC.report],
            oracleCondB: oracleCondB
        )

        // 不変条件の基本検証
        for cond in report.conditions {
            #expect(cond.totalSentences == dataset.totalSentenceCount)
            #expect(cond.readingInvariantPassCount == dataset.totalSentenceCount)
            #expect(cond.secondCandidateOriginalPassCount == cond.triggeredClauseCount)
        }

        // JSON および各条件の 1 行 1 文テキストを書き出し
        try FileManager.default.createDirectory(at: outputDirURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(report)
        let reportURL = outputDirURL
            .appendingPathComponent("longform_results.json", isDirectory: false)
            .standardizedFileURL
        try jsonData.write(to: reportURL, options: .atomic)

        for cond in report.conditions {
            let lines = cond.sentences.map(\.prediction).joined(separator: "\n") + "\n"
            let txtURL = outputDirURL
                .appendingPathComponent("\(cond.conditionId).txt", isDirectory: false)
                .standardizedFileURL
            try Data(lines.utf8).write(to: txtURL, options: .atomic)
        }

        print(
            "=== Longform Benchmark Completed ===\n"
                + "dataset=\(report.datasetFileName) (\(report.documentCount) docs, \(report.totalSentenceCount) sentences) | "
                + "model=\(report.zenzaiModelFileName) | "
                + "rightContext=\(report.zenzaiRightSideContext) | "
                + "historyMax=\(report.historyWindowMaxCharacters) | "
                + "zenzaiLeftMax=\(report.zenzaiMaxLeftContextLength) | "
                + "dynamicKatakana=\(dynamicKatakanaConfig.isEnabled)(title=\(dynamicKatakanaConfig.includeWindowTitle),minLen=\(dynamicKatakanaConfig.minimumLength),val=\(dynamicKatakanaConfig.baseEntryValue)) | "
                + "clauseRerank(scan=\(autoRerankConfig.rerankingConfiguration.maxPrecedingScanLength),floor=\(String(format: "%.2f", autoRerankConfig.rerankingConfiguration.proximityFloorRatio)),twoCharMin=\(autoRerankConfig.minimumTwoCharPartialPromotionBoost.map { String(format: "%.2f", $0) } ?? "nil")) | "
                + "output=\(reportURL.lastPathComponent)"
        )
    }

    @Test(
        "連続長文の左文脈・タイトル切り分け（A / B_noTitle / B_withTitle）を実測し JSON へ書き出す",
        .enabled(if: LongformEvalRunner.isAblationEnabled)
    )
    func runsContextAblationBenchmarkAndWritesReport() throws {
        let environment = ProcessInfo.processInfo.environment
        let datasetURL = LongformEvalRunner.resolveDatasetURL(environment: environment)
        let outputDirURL = LongformEvalRunner.resolveOutputDirectoryURL(environment: environment)
        let dataset = try LongformEvalRunner.loadDataset(from: datasetURL)
        #expect(dataset.totalSentenceCount > 0)

        let isZenzaiCompiled = ZenzaiBackendAvailability.isCompiled
        let resolvedModelURL = try EvalDatasetExporter.resolveModelURL(environment: environment)
        guard isZenzaiCompiled, let modelURL = resolvedModelURL else {
            throw LongformEvalError.zenzaiUnavailable(
                isCompiled: isZenzaiCompiled,
                hasModel: resolvedModelURL != nil
            )
        }

        let zenzaiOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: environment)
        let historyMax = try LongformEvalRunner.resolveHistoryMaxCharacters(environment: environment)
        let zenzaiConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            inferenceLimit: zenzaiOverrides.inferenceLimit,
            requestRichCandidates: zenzaiOverrides.requestRichCandidates,
            enableRightSideContext: zenzaiOverrides.enableRightSideContext
        )

        let baseZenzai = AzooKeyConverter(
            preloadDictionary: true,
            zenzaiConfiguration: zenzaiConfig,
            clausePostProcessor: NoOpClausePostProcessor()
        )
        guard baseZenzai.warmUpZenzai() else {
            throw LongformEvalError.zenzaiWarmupFailed(modelFileName: modelURL.lastPathComponent)
        }

        let hybridOff = ContextRerankingConverter(
            base: baseZenzai,
            clausePostProcessor: NoOpClausePostProcessor()
        )

        let warmupReadings = [
            "ほんじつはせいてんなり。",
            "きぞんのしようとのごかんせいをたもつせっけいがかかせない。",
            "ちいきぼうさいけいかくのかいていとかんれんじょうれいのしこう。",
        ]
        for reading in warmupReadings {
            baseZenzai.purgeZenzaiMemoizationCache()
            _ = hybridOff.convertWithClauses(segments: [.kana(reading)], context: .empty)
        }

        let specs: [(id: String, usePreceding: Bool, useTitle: Bool)] = [
            ("A", false, false),
            ("B_noTitle", true, false),
            ("B_withTitle", true, true),
        ]

        var reports: [LongformEvalRunner.AblationConditionReport] = []
        for spec in specs {
            let condReport = try LongformEvalRunner.runAblationCondition(
                conditionId: spec.id,
                usePrecedingText: spec.usePreceding,
                useWindowTitle: spec.useTitle,
                dataset: dataset,
                converter: hybridOff,
                zenzaiConfig: zenzaiConfig,
                maxHistoryCharacters: historyMax,
                beforeEachSentence: { baseZenzai.purgeZenzaiMemoizationCache() },
                afterEachSentence: { sid in
                    if baseZenzai.isZenzaiDisabledForFallback {
                        throw LongformEvalError.zenzaiFellBack(condition: spec.id, sentenceId: sid)
                    }
                }
            )
            reports.append(condReport)
        }

        let ablationReport = LongformEvalRunner.AblationBenchmarkReport(
            datasetFileName: datasetURL.lastPathComponent,
            datasetName: dataset.name,
            documentCount: dataset.documents.count,
            totalSentenceCount: dataset.totalSentenceCount,
            historyWindowMaxCharacters: historyMax,
            zenzaiModelFileName: modelURL.lastPathComponent,
            zenzaiMaxTopicLength: AzooKeyConverter.maxTopicLength,
            zenzaiMaxLeftContextLength: zenzaiConfig.maxLeftContextLength,
            zenzaiRightSideContext: zenzaiConfig.enableRightSideContext,
            conditions: reports
        )

        try FileManager.default.createDirectory(at: outputDirURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(ablationReport)
        let reportURL = outputDirURL
            .appendingPathComponent("ablation_results.json", isDirectory: false)
            .standardizedFileURL
        try jsonData.write(to: reportURL, options: .atomic)

        print(
            "=== Longform Context Ablation Completed ===\n"
                + "dataset=\(ablationReport.datasetFileName) (\(ablationReport.totalSentenceCount) sentences) | "
                + "model=\(ablationReport.zenzaiModelFileName) | "
                + "output=\(reportURL.lastPathComponent)"
        )
    }
}
