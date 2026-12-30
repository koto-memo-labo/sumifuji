import Foundation
import Testing
@testable import IMECore

/// `Scripts/eval/eval_dataset.json` の1問を表すデータモデル。
struct EvalDatasetEntry: Decodable, Equatable, Sendable {
    let id: String
    let category: String
    let preceding: String
    let following: String
    let title: String
    let reading: String
    let expected: String
    let note: String

    /// 評価条件どおりの `InputContext` を生成する。
    /// 空文字はそのまま `""` として渡し、`isSecureField` / `isHistoryFallback` は常に `false` とする。
    func makeInputContext() -> InputContext {
        InputContext(
            windowTitle: title,
            precedingText: preceding,
            followingText: following,
            isSecureField: false,
            isHistoryFallback: false
        )
    }
}

/// 評価エクスポートの対象構成。
enum EvalExportMode: String, CaseIterable, Equatable, Hashable, Sendable {
    case plain
    case reranker
    case zenzai
    case hybrid

    /// Zenzai バックエンドおよびローカル GGUF モデルを必要とするか。
    var requiresZenzai: Bool {
        switch self {
        case .plain, .reranker:
            return false
        case .zenzai, .hybrid:
            return true
        }
    }

    /// 書き出し先のファイル名一覧。
    /// 本番構成の `hybrid` は 4 構成比較用と他 IME 比較用の双方へ同一内容を出力する。
    var outputFileNames: [String] {
        outputFileNames(prefix: nil)
    }

    /// 出力ファイル名プレフィックスに応じた書き出し先ファイル名一覧。
    /// - `prefix` 未指定時は従来の 36 問互換ファイル名を返す。
    /// - `prefix` 指定時は `<normalizedPrefix><mode>.txt` のみを返し、既存の `sumifuji.txt` 等を上書きしない。
    func outputFileNames(prefix: String?) -> [String] {
        guard let normalizedPrefix = EvalDatasetExporter.normalizeOutputPrefix(prefix) else {
            switch self {
            case .plain:
                return ["sumifuji_plain.txt"]
            case .reranker:
                return ["sumifuji_reranker.txt"]
            case .zenzai:
                return ["sumifuji_zenzai.txt"]
            case .hybrid:
                return ["sumifuji_hybrid.txt", "sumifuji.txt"]
            }
        }
        return ["\(normalizedPrefix)\(rawValue).txt"]
    }
}

/// 評価エクスポート時の文節自動リランク後処理モード。
/// - `legacy`: 環境変数未指定時（既存の `convert` 経路と 100% 後方互換）。
/// - `clausesOff`: `convertWithClauses` + `NoOpClausePostProcessor`（公正な OFF ベースライン）。
/// - `clausesOn`: `convertWithClauses` + `AutoRerankingClausePostProcessor`（ON 評価）。
enum EvalClauseRerankMode: String, Equatable, Hashable, Sendable {
    case legacy
    case clausesOff = "off"
    case clausesOn = "on"

    var usesClausesPath: Bool {
        switch self {
        case .legacy:
            return false
        case .clausesOff, .clausesOn:
            return true
        }
    }

    var isAutoRerankEnabled: Bool {
        self == .clausesOn
    }
}

/// 評価エクスポート時に環境変数で上書き可能な Zenzai 推論パラメータ。
/// 本番既定値（`ZenzaiConfiguration`）自体は変更せず、評価経路のみで利用する。
/// `enableRightSideContext` が `nil` のときはモデル URL に応じた本番既定の自動判定へ委ねる。
struct EvalZenzaiOverrides: Equatable, Hashable, Sendable {
    static let defaultRequestRichCandidates = false
    static let defaultInferenceLimit = 3
    static let defaultEnableRightSideContext: Bool? = nil
    static let `default` = EvalZenzaiOverrides(
        requestRichCandidates: defaultRequestRichCandidates,
        inferenceLimit: defaultInferenceLimit,
        enableRightSideContext: defaultEnableRightSideContext
    )

    let requestRichCandidates: Bool
    let inferenceLimit: Int
    let enableRightSideContext: Bool?

    init(
        requestRichCandidates: Bool = defaultRequestRichCandidates,
        inferenceLimit: Int = defaultInferenceLimit,
        enableRightSideContext: Bool? = defaultEnableRightSideContext
    ) {
        self.requestRichCandidates = requestRichCandidates
        self.inferenceLimit = inferenceLimit
        self.enableRightSideContext = enableRightSideContext
    }
}

/// 実質変換候補数（全読み消費フィルタ後かつ全文カタカナ・ひらがな除外後）の分布集計。
struct EvalSubstantiveCandidateDistribution: Codable, Equatable, Sendable {
    let zero: Int
    let exactlyOne: Int
    let twoToThree: Int
    let fourOrMore: Int
    let mean: Double
    let max: Int

    var total: Int { zero + exactlyOne + twoToThree + fourOrMore }
}

/// ウォームアップ除外後の定常変換レイテンシ統計（ミリ秒）。
struct EvalLatencyMetrics: Codable, Equatable, Sendable {
    let warmupSkippedCount: Int
    let steadySampleCount: Int
    let meanMs: Double
    let p50Ms: Double
    let p95Ms: Double
    let maxMs: Double
}

/// 文節自動リランク後処理（Step 3-3）の発火・勝敗・不変条件の集計メトリクス（数値のみ）。
struct EvalAutoRerankMetrics: Codable, Equatable, Sendable {
    let totalClausesEvaluated: Int
    let triggeredCaseCount: Int
    let triggeredClauseCount: Int
    let improvedExactCount: Int
    let degradedExactCount: Int
    let tieBothCorrectCount: Int
    let tieBothWrongCount: Int
    let readingInvariantPassCount: Int
    let secondCandidateOriginalPassCount: Int
}

/// 1 モード（`plain` / `reranker` / `zenzai` / `hybrid`）の評価集計メトリクス。
/// 本文・タイトル・読み・期待値・候補文字列・個別ケース ID は一切保持しない。
struct EvalModeMetrics: Codable, Equatable, Sendable {
    let mode: String
    let totalCases: Int
    let top1CorrectCount: Int
    let top1ExactMatchRate: Double
    let incorrectCount: Int
    let rescuableInRank2PlusCount: Int
    let rescuableRateAmongIncorrect: Double
    let oracleCorrectCount: Int
    let oracleRecall: Double
    let substantiveCandidateCount: EvalSubstantiveCandidateDistribution
    let latencyMs: EvalLatencyMetrics
    let autoRerankStats: EvalAutoRerankMetrics?
}

/// エクスポート実行全体の軽量メトリクスレポート（集計値のみ）。
/// モデルはファイル名（basename）のみを保持し、フルパスやホームディレクトリ等の個人パスは一切含めない。
struct EvalMetricsReport: Codable, Equatable, Sendable {
    let datasetCaseCount: Int
    let zenzaiModelFileName: String?
    let zenzaiRichCandidates: Bool
    let zenzaiInferenceLimit: Int
    let zenzaiRightSideContext: Bool
    let zenzaiIsCPUOnly: Bool
    let clauseRerankMode: String?
    let clauseRerankScanMax: Int?
    let clauseRerankProximityFloor: Double?
    let clauseRerankTwoCharPartialMinBoost: Double?
    let dynamicKatakanaEnabled: Bool?
    let dynamicKatakanaIncludeTitle: Bool?
    let dynamicKatakanaMinLength: Int?
    let dynamicKatakanaBaseValue: Float?
    let modes: [EvalModeMetrics]

    init(
        datasetCaseCount: Int,
        zenzaiModelFileName: String?,
        zenzaiRichCandidates: Bool,
        zenzaiInferenceLimit: Int,
        zenzaiRightSideContext: Bool,
        zenzaiIsCPUOnly: Bool,
        clauseRerankMode: String?,
        clauseRerankScanMax: Int? = nil,
        clauseRerankProximityFloor: Double? = nil,
        clauseRerankTwoCharPartialMinBoost: Double? = nil,
        dynamicKatakanaEnabled: Bool? = nil,
        dynamicKatakanaIncludeTitle: Bool? = nil,
        dynamicKatakanaMinLength: Int? = nil,
        dynamicKatakanaBaseValue: Float? = nil,
        modes: [EvalModeMetrics]
    ) {
        self.datasetCaseCount = datasetCaseCount
        self.zenzaiModelFileName = zenzaiModelFileName
        self.zenzaiRichCandidates = zenzaiRichCandidates
        self.zenzaiInferenceLimit = zenzaiInferenceLimit
        self.zenzaiRightSideContext = zenzaiRightSideContext
        self.zenzaiIsCPUOnly = zenzaiIsCPUOnly
        self.clauseRerankMode = clauseRerankMode
        self.clauseRerankScanMax = clauseRerankScanMax
        self.clauseRerankProximityFloor = clauseRerankProximityFloor
        self.clauseRerankTwoCharPartialMinBoost = clauseRerankTwoCharPartialMinBoost
        self.dynamicKatakanaEnabled = dynamicKatakanaEnabled
        self.dynamicKatakanaIncludeTitle = dynamicKatakanaIncludeTitle
        self.dynamicKatakanaMinLength = dynamicKatakanaMinLength
        self.dynamicKatakanaBaseValue = dynamicKatakanaBaseValue
        self.modes = modes
    }
}

/// 1 モード実行結果（書き出し用 1 行 1 問配列 + 集計メトリクス）。
struct EvalModeRunResult: Equatable, Sendable {
    let lines: [String]
    let metrics: EvalModeMetrics
}

/// 評価エクスポート処理で発生するエラー。
enum EvalDatasetExportError: Error, Equatable, CustomStringConvertible, Sendable {
    case invalidModeSpecification(String)
    case invalidOutputPrefix(String)
    case invalidRichCandidatesSpecification(String)
    case invalidInferenceLimitSpecification(String)
    case invalidRightContextSpecification(String)
    case invalidClauseRerankSpecification(String)
    case invalidClauseRerankOptionSpecification(key: String, raw: String)
    case invalidDynamicKatakanaSpecification(key: String, raw: String)
    case invalidModelPath(String)
    case unsafeDefaultOutputOverwrite(datasetPath: String, outputDirectoryPath: String)
    case zenzaiUnavailableForRequestedModes(
        modes: [EvalExportMode],
        isCompiled: Bool,
        hasModel: Bool
    )
    case zenzaiWarmupFailed(modelPath: String)
    case zenzaiFellBackDuringExport(mode: EvalExportMode)
    case lineCountMismatch(expected: Int, actual: Int, mode: EvalExportMode)

    var description: String {
        switch self {
        case .invalidModeSpecification(let raw):
            return "SUMIFUJI_EVAL_MODES の指定が不正です: \"\(raw)\"（all または plain,reranker,zenzai,hybrid のカンマ区切りを指定してください）"
        case .invalidOutputPrefix(let raw):
            return "SUMIFUJI_EVAL_OUTPUT_PREFIX の指定が不正です: \"\(raw)\"（パス区切り文字や '..' は指定できません。出力先ディレクトリ変更には SUMIFUJI_EVAL_OUTPUT_DIR を使用してください）"
        case .invalidRichCandidatesSpecification(let raw):
            return "SUMIFUJI_EVAL_RICH_CANDIDATES の指定が不正です: \"\(raw)\"（1 / true / 0 / false を指定してください）"
        case .invalidInferenceLimitSpecification(let raw):
            return "SUMIFUJI_EVAL_INFERENCE_LIMIT の指定が不正です: \"\(raw)\"（1 以上の正の整数を指定してください）"
        case .invalidRightContextSpecification(let raw):
            return "SUMIFUJI_EVAL_RIGHT_CONTEXT の指定が不正です: \"\(raw)\"（1 / true / 0 / false を指定してください）"
        case .invalidClauseRerankSpecification(let raw):
            return "SUMIFUJI_EVAL_CLAUSE_RERANK の指定が不正です: \"\(raw)\"（1 / true / 0 / false を指定してください）"
        case .invalidClauseRerankOptionSpecification(let key, let raw):
            return "\(key) の指定が不正です: \"\(raw)\""
        case .invalidDynamicKatakanaSpecification(let key, let raw):
            return "\(key) の指定が不正です: \"\(raw)\""
        case .invalidModelPath(let raw):
            return "指定された GGUF モデルパスが存在しないか読み取りできません: \"\(raw)\""
        case .unsafeDefaultOutputOverwrite(let datasetPath, let outputDirectoryPath):
            return "既定以外のデータセット（\(datasetPath)）に対して出力先が既定の \(outputDirectoryPath) のままです。既存の 36 問出力を上書きしないよう SUMIFUJI_EVAL_OUTPUT_PREFIX または SUMIFUJI_EVAL_OUTPUT_DIR を指定してください。"
        case .zenzaiUnavailableForRequestedModes(let modes, let isCompiled, let hasModel):
            let names = modes.map(\.rawValue).joined(separator: ",")
            return "Zenzai が必要なモード（\(names)）が指定されましたが実行できません（isCompiled=\(isCompiled), hasModel=\(hasModel)）。--traits Zenzai（または ZenzaiCPU）と GGUF モデル配置を確認してください。"
        case .zenzaiWarmupFailed(let modelPath):
            return "Zenzai モデルのウォームアップに失敗したためエクスポートを中止しました（modelPath=\(modelPath)）。"
        case .zenzaiFellBackDuringExport(let mode):
            return "モード \(mode.rawValue) の実行中に Zenzai がフォールバック無効化されたためエクスポートを中止しました。"
        case .lineCountMismatch(let expected, let actual, let mode):
            return "モード \(mode.rawValue) の出力行数が一致しません（期待=\(expected), 実際=\(actual)）。"
        }
    }
}

/// 評価データセットの読込・変換・1行1問ファイル書き出しを担う純粋ヘルパー。
enum EvalDatasetExporter {
    static let exportEnabledEnvKey = "SUMIFUJI_EXPORT_EVAL"
    static let modesEnvKey = "SUMIFUJI_EVAL_MODES"
    static let datasetEnvKey = "SUMIFUJI_EVAL_DATASET"
    static let datasetPathEnvKey = "SUMIFUJI_EVAL_DATASET_PATH"
    static let outputDirEnvKey = "SUMIFUJI_EVAL_OUTPUT_DIR"
    static let outputPrefixEnvKey = "SUMIFUJI_EVAL_OUTPUT_PREFIX"
    static let richCandidatesEnvKey = "SUMIFUJI_EVAL_RICH_CANDIDATES"
    static let inferenceLimitEnvKey = "SUMIFUJI_EVAL_INFERENCE_LIMIT"
    static let rightContextEnvKey = "SUMIFUJI_EVAL_RIGHT_CONTEXT"
    static let clauseRerankEnvKey = "SUMIFUJI_EVAL_CLAUSE_RERANK"
    static let clauseRerankScanMaxEnvKey = "SUMIFUJI_EVAL_CLAUSE_RERANK_SCAN_MAX"
    static let clauseRerankProximityFloorEnvKey = "SUMIFUJI_EVAL_CLAUSE_RERANK_PROXIMITY_FLOOR"
    static let clauseRerankTwoCharPartialMinBoostEnvKey = "SUMIFUJI_EVAL_CLAUSE_RERANK_TWO_CHAR_PARTIAL_MIN_BOOST"
    static let dynamicKatakanaEnvKey = "SUMIFUJI_EVAL_DYNAMIC_KATAKANA"
    static let dynamicKatakanaIncludeTitleEnvKey = "SUMIFUJI_EVAL_DYNAMIC_KATAKANA_INCLUDE_TITLE"
    static let dynamicKatakanaMinLengthEnvKey = "SUMIFUJI_EVAL_DYNAMIC_KATAKANA_MIN_LENGTH"
    static let dynamicKatakanaValueEnvKey = "SUMIFUJI_EVAL_DYNAMIC_KATAKANA_VALUE"
    static let modelPathEnvKey = "SUMIFUJI_EVAL_MODEL_PATH"
    static let defaultLatencyWarmupSkipCount = 3

    /// このテストファイルの位置（`Packages/IMECore/Tests/IMECoreTests/...`）からリポジトリルートを解決する。
    static func repositoryRootURL(filePath: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent() // IMECoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // IMECore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
            .standardizedFileURL
    }

    /// 既定の `Scripts/eval` ディレクトリ URL。
    static func defaultEvalDirectoryURL(filePath: StaticString = #filePath) -> URL {
        repositoryRootURL(filePath: filePath)
            .appendingPathComponent("Scripts", isDirectory: true)
            .appendingPathComponent("eval", isDirectory: true)
            .standardizedFileURL
    }

    /// 既定の `Scripts/eval/eval_dataset.json` URL。
    static func defaultDatasetURL(filePath: StaticString = #filePath) -> URL {
        defaultEvalDirectoryURL(filePath: filePath)
            .appendingPathComponent("eval_dataset.json", isDirectory: false)
            .standardizedFileURL
    }

    /// エクスポート書き出しが環境変数で有効化されているか。
    static func isExportEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment[exportEnabledEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// 環境変数または既定パスからデータセット JSON の URL を解決する。
    /// 優先順位: `SUMIFUJI_EVAL_DATASET` → `SUMIFUJI_EVAL_DATASET_PATH`（後方互換）→ 既定 `Scripts/eval/eval_dataset.json`。
    static func resolveDatasetURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        filePath: StaticString = #filePath,
        fileManager: FileManager = .default
    ) -> URL {
        let raw = nonEmptyTrimmed(environment[datasetEnvKey])
            ?? nonEmptyTrimmed(environment[datasetPathEnvKey])
        guard let raw else {
            return defaultDatasetURL(filePath: filePath)
        }
        return resolvePathURL(
            raw,
            isDirectory: false,
            preferExistingInRepositoryRoot: true,
            filePath: filePath,
            fileManager: fileManager
        )
    }

    /// 環境変数または既定パスから出力ディレクトリ URL を解決する。
    static func resolveOutputDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        filePath: StaticString = #filePath,
        fileManager: FileManager = .default
    ) -> URL {
        guard let raw = nonEmptyTrimmed(environment[outputDirEnvKey]) else {
            return defaultEvalDirectoryURL(filePath: filePath)
        }
        return resolvePathURL(
            raw,
            isDirectory: true,
            preferExistingInRepositoryRoot: false,
            filePath: filePath,
            fileManager: fileManager
        )
    }

    /// 環境変数 `SUMIFUJI_EVAL_OUTPUT_PREFIX` を検証・正規化して返す。
    /// 未指定・空文字なら `nil`。パス区切り文字や `..` を含む場合はエラーを投げる。
    static func resolveOutputPrefix(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String? {
        guard let raw = nonEmptyTrimmed(environment[outputPrefixEnvKey]) else {
            return nil
        }
        if raw.contains("/") || raw.contains("\\") || raw.contains("..") {
            throw EvalDatasetExportError.invalidOutputPrefix(raw)
        }
        return normalizeOutputPrefix(raw)
    }

    /// 出力ファイル名プレフィックスを正規化する（末尾が `_` または `-` でなければ `_` を付与）。
    static func normalizeOutputPrefix(_ raw: String?) -> String? {
        guard let trimmed = nonEmptyTrimmed(raw) else {
            return nil
        }
        if trimmed.hasSuffix("_") || trimmed.hasSuffix("-") {
            return trimmed
        }
        return "\(trimmed)_"
    }

    /// 既定以外のデータセット出力時に、既存の 36 問出力を上書きしないよう検証する。
    static func validateOutputDestination(
        datasetURL: URL,
        outputDirectoryURL: URL,
        outputPrefix: String?,
        filePath: StaticString = #filePath
    ) throws {
        let isDefaultDataset = datasetURL.standardizedFileURL == defaultDatasetURL(filePath: filePath)
        let isDefaultOutputDir = outputDirectoryURL.standardizedFileURL == defaultEvalDirectoryURL(filePath: filePath)
        if !isDefaultDataset && isDefaultOutputDir && outputPrefix == nil {
            throw EvalDatasetExportError.unsafeDefaultOutputOverwrite(
                datasetPath: datasetURL.path,
                outputDirectoryPath: outputDirectoryURL.path
            )
        }
    }

    private static func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func resolvePathURL(
        _ raw: String,
        isDirectory: Bool,
        preferExistingInRepositoryRoot: Bool,
        filePath: StaticString,
        fileManager: FileManager
    ) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded, isDirectory: isDirectory).standardizedFileURL
        }

        let repoCandidate = repositoryRootURL(filePath: filePath)
            .appendingPathComponent(expanded, isDirectory: isDirectory)
            .standardizedFileURL
        if preferExistingInRepositoryRoot {
            if fileManager.fileExists(atPath: repoCandidate.path) {
                return repoCandidate
            }
            let cwdCandidate = URL(fileURLWithPath: expanded, isDirectory: isDirectory).standardizedFileURL
            if fileManager.fileExists(atPath: cwdCandidate.path) {
                return cwdCandidate
            }
        }
        return repoCandidate
    }

    /// `SUMIFUJI_EVAL_MODES` と実行環境（Trait / モデル有無）から実行対象モードを決定する。
    /// - 未指定・空文字・`all` の場合：Zenzai 利用可能なら全 4 構成、不可なら `plain` / `reranker` のみ。
    /// - 個別指定の場合：重複を先出順で除去。Zenzai が必要なモードが含まれるのに利用不可ならエラーとする。
    static func resolveModes(
        rawValue: String?,
        isZenzaiCompiled: Bool,
        hasZenzaiModel: Bool
    ) throws -> [EvalExportMode] {
        let isZenzaiAvailable = isZenzaiCompiled && hasZenzaiModel
        let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if trimmed.isEmpty || trimmed.lowercased() == "all" {
            return isZenzaiAvailable
                ? [.plain, .reranker, .zenzai, .hybrid]
                : [.plain, .reranker]
        }

        let tokens = trimmed
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        var resolved: [EvalExportMode] = []
        var seen = Set<EvalExportMode>()

        for token in tokens {
            guard !token.isEmpty, let mode = EvalExportMode(rawValue: token) else {
                throw EvalDatasetExportError.invalidModeSpecification(trimmed)
            }
            if seen.insert(mode).inserted {
                resolved.append(mode)
            }
        }

        guard !resolved.isEmpty else {
            throw EvalDatasetExportError.invalidModeSpecification(trimmed)
        }

        let zenzaiRequestedModes = resolved.filter(\.requiresZenzai)
        if !zenzaiRequestedModes.isEmpty && !isZenzaiAvailable {
            throw EvalDatasetExportError.zenzaiUnavailableForRequestedModes(
                modes: zenzaiRequestedModes,
                isCompiled: isZenzaiCompiled,
                hasModel: hasZenzaiModel
            )
        }

        return resolved
    }

    /// 環境変数から評価専用の Zenzai 推論オーバーライド設定を解決する。
    /// - `SUMIFUJI_EVAL_RICH_CANDIDATES`: `1` / `true` → `true`、`0` / `false` → `false`、未指定時は `false`。
    /// - `SUMIFUJI_EVAL_INFERENCE_LIMIT`: 正の整数指定で上書き、未指定時は `3`。
    /// - `SUMIFUJI_EVAL_RIGHT_CONTEXT`: `1` / `true` → `true`、`0` / `false` → `false`、未指定時は `nil`（モデル別の本番既定判定へ委譲）。
    static func resolveZenzaiOverrides(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> EvalZenzaiOverrides {
        let requestRichCandidates: Bool
        if let rawRich = nonEmptyTrimmed(environment[richCandidatesEnvKey]) {
            switch rawRich.lowercased() {
            case "1", "true":
                requestRichCandidates = true
            case "0", "false":
                requestRichCandidates = false
            default:
                throw EvalDatasetExportError.invalidRichCandidatesSpecification(rawRich)
            }
        } else {
            requestRichCandidates = EvalZenzaiOverrides.defaultRequestRichCandidates
        }

        let inferenceLimit: Int
        if let rawLimit = nonEmptyTrimmed(environment[inferenceLimitEnvKey]) {
            guard let parsed = Int(rawLimit), parsed >= 1 else {
                throw EvalDatasetExportError.invalidInferenceLimitSpecification(rawLimit)
            }
            inferenceLimit = parsed
        } else {
            inferenceLimit = EvalZenzaiOverrides.defaultInferenceLimit
        }

        let enableRightSideContext: Bool?
        if let rawRightContext = nonEmptyTrimmed(environment[rightContextEnvKey]) {
            switch rawRightContext.lowercased() {
            case "1", "true":
                enableRightSideContext = true
            case "0", "false":
                enableRightSideContext = false
            default:
                throw EvalDatasetExportError.invalidRightContextSpecification(rawRightContext)
            }
        } else {
            enableRightSideContext = EvalZenzaiOverrides.defaultEnableRightSideContext
        }

        return EvalZenzaiOverrides(
            requestRichCandidates: requestRichCandidates,
            inferenceLimit: inferenceLimit,
            enableRightSideContext: enableRightSideContext
        )
    }

    /// 環境変数 `SUMIFUJI_EVAL_CLAUSE_RERANK` から文節自動リランク評価モードを解決する。
    /// - 未指定・空白のみ: `.legacy`（従来の `convert` 経路）
    /// - `0` / `false`: `.clausesOff`（`convertWithClauses` + `NoOpClausePostProcessor`）
    /// - `1` / `true`: `.clausesOn`（`convertWithClauses` + `AutoRerankingClausePostProcessor`）
    static func resolveClauseRerankMode(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> EvalClauseRerankMode {
        guard let raw = nonEmptyTrimmed(environment[clauseRerankEnvKey]) else {
            return .legacy
        }
        switch raw.lowercased() {
        case "1", "true":
            return .clausesOn
        case "0", "false":
            return .clausesOff
        default:
            throw EvalDatasetExportError.invalidClauseRerankSpecification(raw)
        }
    }

    /// 環境変数から評価専用の自動文節リランカー詳細パラメータを解決する。
    /// - `SUMIFUJI_EVAL_CLAUSE_RERANK_SCAN_MAX`: 1 以上の整数（未指定時は本番既定 2,000）
    /// - `SUMIFUJI_EVAL_CLAUSE_RERANK_PROXIMITY_FLOOR`: `0.0...1.0` の浮動小数点数（未指定時は本番既定 0.50）
    /// - `SUMIFUJI_EVAL_CLAUSE_RERANK_TWO_CHAR_PARTIAL_MIN_BOOST`: `0.0` 以上の浮動小数点数（未指定時は本番既定 2.2）
    static func resolveAutoRerankingConfiguration(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> AutoRerankingClausePostProcessorConfiguration {
        let baseAuto = AutoRerankingClausePostProcessorConfiguration.default
        let baseRerank = baseAuto.rerankingConfiguration

        let scanMax: Int
        if let rawScan = nonEmptyTrimmed(environment[clauseRerankScanMaxEnvKey]) {
            guard let parsed = Int(rawScan), parsed >= 1 else {
                throw EvalDatasetExportError.invalidClauseRerankOptionSpecification(
                    key: clauseRerankScanMaxEnvKey,
                    raw: rawScan
                )
            }
            scanMax = parsed
        } else {
            scanMax = baseRerank.maxPrecedingScanLength
        }

        let proximityFloor: Double
        if let rawFloor = nonEmptyTrimmed(environment[clauseRerankProximityFloorEnvKey]) {
            guard let parsed = Double(rawFloor),
                  parsed.isFinite,
                  parsed >= 0.0,
                  parsed <= 1.0 else {
                throw EvalDatasetExportError.invalidClauseRerankOptionSpecification(
                    key: clauseRerankProximityFloorEnvKey,
                    raw: rawFloor
                )
            }
            proximityFloor = parsed
        } else {
            proximityFloor = baseRerank.proximityFloorRatio
        }

        let twoCharMinBoost: Double?
        if let rawTwoChar = nonEmptyTrimmed(environment[clauseRerankTwoCharPartialMinBoostEnvKey]) {
            guard let parsed = Double(rawTwoChar),
                  parsed.isFinite,
                  parsed >= 0.0 else {
                throw EvalDatasetExportError.invalidClauseRerankOptionSpecification(
                    key: clauseRerankTwoCharPartialMinBoostEnvKey,
                    raw: rawTwoChar
                )
            }
            twoCharMinBoost = parsed
        } else {
            twoCharMinBoost = baseAuto.minimumTwoCharPartialPromotionBoost
        }

        let rerankConfig = ContextRerankingConfiguration(
            precedingTextWeight: baseRerank.precedingTextWeight,
            followingTextWeight: baseRerank.followingTextWeight,
            windowTitleWeight: baseRerank.windowTitleWeight,
            historyFallbackWeight: baseRerank.historyFallbackWeight,
            rankPenaltyStep: baseRerank.rankPenaltyStep,
            maxBoost: baseRerank.maxBoost,
            partialMatchDiscount: baseRerank.partialMatchDiscount,
            proximityFloorRatio: proximityFloor,
            minimumTermLength: baseRerank.minimumTermLength,
            maxPrecedingScanLength: scanMax,
            maxFollowingScanLength: baseRerank.maxFollowingScanLength,
            maxWindowTitleScanLength: baseRerank.maxWindowTitleScanLength,
            partialMatchSaturationLength: baseRerank.partialMatchSaturationLength
        )

        return AutoRerankingClausePostProcessorConfiguration(
            rerankingConfiguration: rerankConfig,
            minCoreReadingLength: baseAuto.minCoreReadingLength,
            maxCoreReadingLength: baseAuto.maxCoreReadingLength,
            maxDictionaryLookupsPerSentence: baseAuto.maxDictionaryLookupsPerSentence,
            dictionaryCandidateLimit: baseAuto.dictionaryCandidateLimit,
            maxDictionaryRank: baseAuto.maxDictionaryRank,
            minimumPromotionBoost: baseAuto.minimumPromotionBoost,
            minimumContentTokenCoverage: baseAuto.minimumContentTokenCoverage,
            minimumFullKatakanaLength: baseAuto.minimumFullKatakanaLength,
            allowHistoryFallbackOnly: baseAuto.allowHistoryFallbackOnly,
            requireUniqueTopCandidate: baseAuto.requireUniqueTopCandidate,
            minimumTwoCharPartialPromotionBoost: twoCharMinBoost,
            rejectMixedScriptDegradation: baseAuto.rejectMixedScriptDegradation,
            rejectUnnaturalSahenCombination: baseAuto.rejectUnnaturalSahenCombination
        )
    }

    /// 環境変数から評価専用の動的カタカナ辞書注入設定を解決する。
    /// - `SUMIFUJI_EVAL_DYNAMIC_KATAKANA`: `1`/`true` → ON、`0`/`false` → OFF、未指定 → `.default`
    /// - `SUMIFUJI_EVAL_DYNAMIC_KATAKANA_INCLUDE_TITLE`: `1`/`true` → `true`、`0`/`false` → `false`
    /// - `SUMIFUJI_EVAL_DYNAMIC_KATAKANA_MIN_LENGTH`: `2`〜`20` の整数
    /// - `SUMIFUJI_EVAL_DYNAMIC_KATAKANA_VALUE`: `-16.5`〜`0.0` の浮動小数点数
    static func resolveDynamicKatakanaConfiguration(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> DynamicKatakanaVocabularyConfiguration {
        let base = DynamicKatakanaVocabularyConfiguration.default

        let isEnabled: Bool
        if let rawEnabled = nonEmptyTrimmed(environment[dynamicKatakanaEnvKey]) {
            switch rawEnabled.lowercased() {
            case "1", "true":
                isEnabled = true
            case "0", "false":
                isEnabled = false
            default:
                throw EvalDatasetExportError.invalidDynamicKatakanaSpecification(
                    key: dynamicKatakanaEnvKey,
                    raw: rawEnabled
                )
            }
        } else {
            isEnabled = base.isEnabled
        }

        let includeWindowTitle: Bool
        if let rawTitle = nonEmptyTrimmed(environment[dynamicKatakanaIncludeTitleEnvKey]) {
            switch rawTitle.lowercased() {
            case "1", "true":
                includeWindowTitle = true
            case "0", "false":
                includeWindowTitle = false
            default:
                throw EvalDatasetExportError.invalidDynamicKatakanaSpecification(
                    key: dynamicKatakanaIncludeTitleEnvKey,
                    raw: rawTitle
                )
            }
        } else {
            includeWindowTitle = base.includeWindowTitle
        }

        let minimumLength: Int
        if let rawMinLen = nonEmptyTrimmed(environment[dynamicKatakanaMinLengthEnvKey]) {
            guard let parsed = Int(rawMinLen),
                  parsed >= 2,
                  parsed <= DynamicKatakanaVocabularyConfiguration.engineMaxReadingLength else {
                throw EvalDatasetExportError.invalidDynamicKatakanaSpecification(
                    key: dynamicKatakanaMinLengthEnvKey,
                    raw: rawMinLen
                )
            }
            minimumLength = parsed
        } else {
            minimumLength = base.minimumLength
        }

        let baseEntryValue: Float
        if let rawValue = nonEmptyTrimmed(environment[dynamicKatakanaValueEnvKey]) {
            guard let parsed = Float(rawValue),
                  parsed.isFinite,
                  parsed >= DynamicKatakanaVocabularyConfiguration.minimumSafeEntryValue,
                  parsed <= 0.0 else {
                throw EvalDatasetExportError.invalidDynamicKatakanaSpecification(
                    key: dynamicKatakanaValueEnvKey,
                    raw: rawValue
                )
            }
            baseEntryValue = parsed
        } else {
            baseEntryValue = base.baseEntryValue
        }

        return DynamicKatakanaVocabularyConfiguration(
            isEnabled: isEnabled,
            minimumLength: minimumLength,
            maximumLength: base.maximumLength,
            maxExtractedEntries: base.maxExtractedEntries,
            maxInjectedEntries: base.maxInjectedEntries,
            includeWindowTitle: includeWindowTitle,
            allowHistoryFallback: base.allowHistoryFallback,
            enableVuBaFallback: base.enableVuBaFallback,
            enableNakaguroConcatenatedReading: base.enableNakaguroConcatenatedReading,
            baseEntryValue: baseEntryValue,
            shortEntryValuePenalty: base.shortEntryValuePenalty
        )
    }

    /// 評価用の GGUF モデル URL を解決する。
    /// 優先順位: `SUMIFUJI_EVAL_MODEL_PATH` → `SUMIFUJI_ZENZAI_MODEL_PATH` → 既定探索（`ZenzaiModelLocator`）。
    /// 環境変数で明示指定されたパスが存在しない・読み取り不可の場合は、静かにフォールバックせず明確なエラーを送出する。
    static func resolveModelURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        filePath: StaticString = #filePath,
        fileManager: FileManager = .default
    ) throws -> URL? {
        let explicitRaw = nonEmptyTrimmed(environment[modelPathEnvKey])
            ?? nonEmptyTrimmed(environment[ZenzaiModelLocator.environmentVariableName])

        if let explicitRaw {
            let candidateURL = resolvePathURL(
                explicitRaw,
                isDirectory: false,
                preferExistingInRepositoryRoot: true,
                filePath: filePath,
                fileManager: fileManager
            )
            guard ZenzaiModelLocator.isReadableModelFile(at: candidateURL, fileManager: fileManager) else {
                throw EvalDatasetExportError.invalidModelPath(explicitRaw)
            }
            return candidateURL.standardizedFileURL
        }

        return ZenzaiModelLocator.resolveModelURL(
            environment: environment,
            fileManager: fileManager
        )
    }

    /// 評価データセット JSON を読み込んでデコードする。
    static func loadDataset(from url: URL) throws -> [EvalDatasetEntry] {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([EvalDatasetEntry].self, from: data)
    }

    /// `score_ime.py` の 1 行 1 問形式を壊さないよう改行文字を除去し、空になった場合はフォールバックを返す。
    static func sanitizeSingleLine(_ text: String, fallback: String) -> String {
        let cleaned = stripLineBreaks(text)
        if !cleaned.isEmpty {
            return cleaned
        }
        return stripLineBreaks(fallback)
    }

    /// `score_ime.py` の既定採点条件と同様に、末尾の連続する句点 `。` を無視する正規化を行う。
    static func normalizeTrailingPeriod(_ text: String) -> String {
        var normalized = text
        while normalized.hasSuffix("。") {
            normalized.removeLast()
        }
        return normalized
    }

    /// 全読み消費フィルタ後の候補テキストが「未変換読み・全文ひらがな・全文カタカナ」の非実質候補か判定する。
    static func isNonSubstantiveKanaCandidate(_ text: String, reading: String) -> Bool {
        guard !text.isEmpty else {
            return true
        }
        if text == reading
            || text == CharacterTransformer.toHiragana(reading)
            || text == CharacterTransformer.toFullWidthKatakana(reading) {
            return true
        }

        var hasHiragana = false
        var hasKatakana = false
        for scalar in text.unicodeScalars {
            if isHiraganaScalar(scalar) {
                hasHiragana = true
            } else if isKatakanaScalar(scalar) {
                hasKatakana = true
            } else if isKanaNeutralScalar(scalar) {
                continue
            } else {
                return false
            }
        }
        return (hasHiragana && !hasKatakana) || (hasKatakana && !hasHiragana)
    }

    /// 候補配列から重複および全文カタカナ・ひらがな候補を除いた「実質変換候補数」を算出する。
    static func countSubstantiveCandidates(
        _ candidates: [ConversionCandidate],
        reading: String
    ) -> Int {
        var seen = Set<String>()
        var count = 0
        for candidate in candidates {
            let text = candidate.text
            guard !text.isEmpty, seen.insert(text).inserted else {
                continue
            }
            if !isNonSubstantiveKanaCandidate(text, reading: reading) {
                count += 1
            }
        }
        return count
    }

    /// レイテンシ計測配列（ミリ秒）から先頭ウォームアップ件数を除いた定常統計を算出する。
    static func computeLatencyMetrics(
        samplesMs: [Double],
        warmupSkipCount: Int = defaultLatencyWarmupSkipCount
    ) -> EvalLatencyMetrics {
        let clampedRequestedSkip = max(0, warmupSkipCount)
        let effectiveSkip = samplesMs.count > clampedRequestedSkip ? clampedRequestedSkip : 0
        let steady = Array(samplesMs.dropFirst(effectiveSkip))
        guard !steady.isEmpty else {
            return EvalLatencyMetrics(
                warmupSkippedCount: effectiveSkip,
                steadySampleCount: 0,
                meanMs: 0,
                p50Ms: 0,
                p95Ms: 0,
                maxMs: 0
            )
        }

        let sorted = steady.sorted()
        let meanMs = sorted.reduce(0.0, +) / Double(sorted.count)
        let p50Ms = percentile(0.50, ofSorted: sorted)
        let p95Ms = percentile(0.95, ofSorted: sorted)
        let maxMs = sorted.last ?? 0.0

        return EvalLatencyMetrics(
            warmupSkippedCount: effectiveSkip,
            steadySampleCount: sorted.count,
            meanMs: meanMs,
            p50Ms: p50Ms,
            p95Ms: p95Ms,
            maxMs: maxMs
        )
    }

    /// データセット全問を指定変換器で順次変換し、第 1 候補テキストの配列を生成する（後方互換 API）。
    static func generatePredictionLines(
        entries: [EvalDatasetEntry],
        converter: any ContextAwareConverter,
        beforeEachEntry: (() -> Void)? = nil
    ) -> [String] {
        evaluateMode(
            mode: .plain,
            entries: entries,
            converter: converter,
            beforeEachEntry: beforeEachEntry
        ).lines
    }

    /// データセット全問を指定変換器で順次変換し、第 1 候補行配列と集計メトリクスを同時に生成する。
    static func evaluateMode(
        mode: EvalExportMode,
        entries: [EvalDatasetEntry],
        converter: any ContextAwareConverter,
        warmupSkipCount: Int = defaultLatencyWarmupSkipCount,
        useClauses: Bool = false,
        beforeEachEntry: (() -> Void)? = nil
    ) -> EvalModeRunResult {
        var lines: [String] = []
        lines.reserveCapacity(entries.count)
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(entries.count)

        var top1CorrectCount = 0
        var rescuableInRank2PlusCount = 0
        var countZero = 0
        var countOne = 0
        var countTwoToThree = 0
        var countFourOrMore = 0
        var substantiveTotal = 0
        var substantiveMax = 0

        var totalClausesEvaluated = 0
        var triggeredCaseCount = 0
        var triggeredClauseCount = 0
        var improvedExactCount = 0
        var degradedExactCount = 0
        var tieBothCorrectCount = 0
        var tieBothWrongCount = 0
        var readingInvariantPassCount = 0
        var secondCandidateOriginalPassCount = 0

        let clock = ContinuousClock()

        for entry in entries {
            beforeEachEntry?()
            let context = entry.makeInputContext()

            let candidates: [ConversionCandidate]
            let primaryText: String
            let clausesForMetrics: [ConversionClause]?

            if useClauses {
                let start = clock.now
                let clauseResult = converter.convertWithClausesFallback(
                    segments: [.kana(entry.reading)],
                    context: context
                )
                let elapsed = start.duration(to: clock.now)
                latenciesMs.append(durationMilliseconds(elapsed))

                candidates = clauseResult.fullCandidates
                clausesForMetrics = clauseResult.clauses
                let joinedSurface = clauseResult.clauses.map(\.surface).joined()
                primaryText = joinedSurface.isEmpty
                    ? (clauseResult.fullCandidates.first?.text ?? entry.reading)
                    : joinedSurface
            } else {
                let start = clock.now
                let converted = converter.convert(
                    segments: [.kana(entry.reading)],
                    context: context
                )
                let elapsed = start.duration(to: clock.now)
                latenciesMs.append(durationMilliseconds(elapsed))

                candidates = converted
                clausesForMetrics = nil
                primaryText = converted.first?.text ?? entry.reading
            }

            let sanitizedPrimary = sanitizeSingleLine(primaryText, fallback: entry.reading)
            lines.append(sanitizedPrimary)

            let substantiveCount = countSubstantiveCandidates(candidates, reading: entry.reading)
            substantiveTotal += substantiveCount
            if substantiveCount > substantiveMax {
                substantiveMax = substantiveCount
            }
            switch substantiveCount {
            case 0:
                countZero += 1
            case 1:
                countOne += 1
            case 2...3:
                countTwoToThree += 1
            default:
                countFourOrMore += 1
            }

            let normalizedExpected = normalizeTrailingPeriod(
                sanitizeSingleLine(entry.expected, fallback: entry.expected)
            )
            let normalizedPrimary = normalizeTrailingPeriod(sanitizedPrimary)
            let candidateTexts: [String]
            if candidates.isEmpty {
                candidateTexts = [sanitizedPrimary]
            } else {
                candidateTexts = candidates.map {
                    sanitizeSingleLine($0.text, fallback: entry.reading)
                }
            }
            let normalizedCandidates = candidateTexts.map(normalizeTrailingPeriod)

            if normalizedPrimary == normalizedExpected {
                top1CorrectCount += 1
            } else if normalizedCandidates.contains(normalizedExpected) {
                rescuableInRank2PlusCount += 1
            }

            if let clauses = clausesForMetrics {
                totalClausesEvaluated += clauses.count
                if clauses.map(\.reading).joined() == entry.reading {
                    readingInvariantPassCount += 1
                }
                let triggeredClauses = clauses.filter(\.wasAutoReranked)
                if !triggeredClauses.isEmpty {
                    triggeredCaseCount += 1
                    triggeredClauseCount += triggeredClauses.count
                    for clause in triggeredClauses {
                        if clause.candidates.count >= 2,
                           clause.candidates[1].text == clause.originalSurface {
                            secondCandidateOriginalPassCount += 1
                        }
                    }

                    let originalJoined = normalizeTrailingPeriod(
                        sanitizeSingleLine(
                            clauses.map(\.originalSurface).joined(),
                            fallback: entry.reading
                        )
                    )
                    let wasCorrect = (originalJoined == normalizedExpected)
                    let isCorrect = (normalizedPrimary == normalizedExpected)
                    switch (wasCorrect, isCorrect) {
                    case (false, true):
                        improvedExactCount += 1
                    case (true, false):
                        degradedExactCount += 1
                    case (true, true):
                        tieBothCorrectCount += 1
                    case (false, false):
                        tieBothWrongCount += 1
                    }
                }
            }
        }

        let totalCases = entries.count
        let incorrectCount = totalCases - top1CorrectCount
        let oracleCorrectCount = top1CorrectCount + rescuableInRank2PlusCount
        let top1Rate = totalCases > 0 ? Double(top1CorrectCount) / Double(totalCases) : 0.0
        let oracleRecall = totalCases > 0 ? Double(oracleCorrectCount) / Double(totalCases) : 0.0
        let rescuableRate = incorrectCount > 0
            ? Double(rescuableInRank2PlusCount) / Double(incorrectCount)
            : 0.0
        let substantiveMean = totalCases > 0
            ? Double(substantiveTotal) / Double(totalCases)
            : 0.0

        let autoRerankStats: EvalAutoRerankMetrics? = useClauses
            ? EvalAutoRerankMetrics(
                totalClausesEvaluated: totalClausesEvaluated,
                triggeredCaseCount: triggeredCaseCount,
                triggeredClauseCount: triggeredClauseCount,
                improvedExactCount: improvedExactCount,
                degradedExactCount: degradedExactCount,
                tieBothCorrectCount: tieBothCorrectCount,
                tieBothWrongCount: tieBothWrongCount,
                readingInvariantPassCount: readingInvariantPassCount,
                secondCandidateOriginalPassCount: secondCandidateOriginalPassCount
            )
            : nil

        let metrics = EvalModeMetrics(
            mode: mode.rawValue,
            totalCases: totalCases,
            top1CorrectCount: top1CorrectCount,
            top1ExactMatchRate: top1Rate,
            incorrectCount: incorrectCount,
            rescuableInRank2PlusCount: rescuableInRank2PlusCount,
            rescuableRateAmongIncorrect: rescuableRate,
            oracleCorrectCount: oracleCorrectCount,
            oracleRecall: oracleRecall,
            substantiveCandidateCount: EvalSubstantiveCandidateDistribution(
                zero: countZero,
                exactlyOne: countOne,
                twoToThree: countTwoToThree,
                fourOrMore: countFourOrMore,
                mean: substantiveMean,
                max: substantiveMax
            ),
            latencyMs: computeLatencyMetrics(
                samplesMs: latenciesMs,
                warmupSkipCount: warmupSkipCount
            ),
            autoRerankStats: autoRerankStats
        )

        return EvalModeRunResult(lines: lines, metrics: metrics)
    }

    /// 出力プレフィックスに応じたメトリクス JSON ファイル名を返す。
    static func metricsFileName(prefix: String?) -> String {
        guard let normalizedPrefix = normalizeOutputPrefix(prefix) else {
            return "sumifuji_metrics.json"
        }
        return "\(normalizedPrefix)metrics.json"
    }

    /// 軽量メトリクスレポートを JSON として出力ディレクトリへ原子的に書き出す（集計値のみ）。
    @discardableResult
    static func writeMetricsReport(
        _ report: EvalMetricsReport,
        prefix: String?,
        outputDirectoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(at: outputDirectoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        let fileURL = outputDirectoryURL
            .appendingPathComponent(metricsFileName(prefix: prefix), isDirectory: false)
            .standardizedFileURL
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    /// テスト標準出力用のメトリクスサマリー文字列を生成する（本文・タイトル・個人パスは含まない）。
    static func formatMetricsSummary(_ report: EvalMetricsReport) -> String {
        var lines: [String] = []
        lines.append("=== Eval Export Metrics Summary ===")
        lines.append(
            "Cases: \(report.datasetCaseCount) | "
                + "model=\(report.zenzaiModelFileName ?? "none") | "
                + "requestRichCandidates=\(report.zenzaiRichCandidates) | "
                + "inferenceLimit=\(report.zenzaiInferenceLimit) | "
                + "enableRightSideContext=\(report.zenzaiRightSideContext) | "
                + "zenzaiCPUOnly=\(report.zenzaiIsCPUOnly)"
                + (report.clauseRerankMode.map { " | clauseRerank=\($0)" } ?? "")
                + (report.dynamicKatakanaEnabled.map { enabled in
                    let titleFlag = report.dynamicKatakanaIncludeTitle.map { ",title=\($0)" } ?? ""
                    let minLenFlag = report.dynamicKatakanaMinLength.map { ",minLen=\($0)" } ?? ""
                    let valFlag = report.dynamicKatakanaBaseValue.map { String(format: ",val=%.1f", $0) } ?? ""
                    return " | dynamicKatakana=\(enabled)\(titleFlag)\(minLenFlag)\(valFlag)"
                } ?? "")
        )
        lines.append(
            "| Mode | Top-1 | Oracle Recall | Rank2+ Rescue (of Wrong) | "
                + "Substantive Cands (0 / 1 / 2-3 / 4+, mean) | "
                + "Steady Latency ms (skip/n: mean / p50 / p95 / max) |"
        )
        lines.append("|---|---:|---:|---:|---:|---:|")

        for item in report.modes {
            let top1Text = String(
                format: "%d/%d (%.1f%%)",
                item.top1CorrectCount,
                item.totalCases,
                item.top1ExactMatchRate * 100.0
            )
            let oracleText = String(
                format: "%d/%d (%.1f%%)",
                item.oracleCorrectCount,
                item.totalCases,
                item.oracleRecall * 100.0
            )
            let rescueText = String(
                format: "%d/%d (%.1f%%)",
                item.rescuableInRank2PlusCount,
                item.incorrectCount,
                item.rescuableRateAmongIncorrect * 100.0
            )
            let dist = item.substantiveCandidateCount
            let candText = String(
                format: "%d / %d / %d / %d (%.2f)",
                dist.zero,
                dist.exactlyOne,
                dist.twoToThree,
                dist.fourOrMore,
                dist.mean
            )
            let lat = item.latencyMs
            let latText = String(
                format: "%d/%d: %.2f / %.2f / %.2f / %.2f",
                lat.warmupSkippedCount,
                lat.steadySampleCount,
                lat.meanMs,
                lat.p50Ms,
                lat.p95Ms,
                lat.maxMs
            )
            lines.append("| \(item.mode) | \(top1Text) | \(oracleText) | \(rescueText) | \(candText) | \(latText) |")
        }

        let clauseModes = report.modes.filter { $0.autoRerankStats != nil }
        if !clauseModes.isEmpty {
            lines.append("")
            lines.append("Auto-Rerank Breakdown:")
            for item in clauseModes {
                guard let stats = item.autoRerankStats else { continue }
                lines.append(
                    "  [\(item.mode)] clauses=\(stats.totalClausesEvaluated) | "
                        + "triggeredCases=\(stats.triggeredCaseCount) (clauses=\(stats.triggeredClauseCount)) | "
                        + "improved=\(stats.improvedExactCount), degraded=\(stats.degradedExactCount), "
                        + "tieCorrect=\(stats.tieBothCorrectCount), tieWrong=\(stats.tieBothWrongCount) | "
                        + "readingInvariant=\(stats.readingInvariantPassCount)/\(item.totalCases) | "
                        + "secondCandOriginal=\(stats.secondCandidateOriginalPassCount)/\(stats.triggeredClauseCount)"
                )
            }
        }

        return lines.joined(separator: "\n")
    }

    /// 行配列を UTF-8 / LF・末尾改行 1 つの出力テキストへ整形し、行数整合性を検証する。
    static func formatPredictionText(
        lines: [String],
        expectedCount: Int,
        mode: EvalExportMode
    ) throws -> String {
        guard lines.count == expectedCount else {
            throw EvalDatasetExportError.lineCountMismatch(
                expected: expectedCount,
                actual: lines.count,
                mode: mode
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 整形済みテキストを出力ディレクトリ配下の指定ファイル名すべてへ原子的に書き出す。
    @discardableResult
    static func writePredictionFiles(
        text: String,
        fileNames: [String],
        outputDirectoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> [URL] {
        try fileManager.createDirectory(at: outputDirectoryURL, withIntermediateDirectories: true)
        let data = Data(text.utf8)
        var writtenURLs: [URL] = []
        writtenURLs.reserveCapacity(fileNames.count)

        for fileName in fileNames {
            let fileURL = outputDirectoryURL
                .appendingPathComponent(fileName, isDirectory: false)
                .standardizedFileURL
            try data.write(to: fileURL, options: .atomic)
            writtenURLs.append(fileURL)
        }

        return writtenURLs
    }

    private static func stripLineBreaks(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    private static func durationMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0
            + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }

    private static func percentile(_ p: Double, ofSorted sorted: [Double]) -> Double {
        guard !sorted.isEmpty else {
            return 0.0
        }
        let rawIndex = Int(ceil(p * Double(sorted.count))) - 1
        let clampedIndex = min(max(0, rawIndex), sorted.count - 1)
        return sorted[clampedIndex]
    }

    private static func isHiraganaScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x3041...0x3096).contains(v) || v == 0x309D || v == 0x309E
    }

    private static func isKatakanaScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30A1...0x30FA).contains(v)
            || (0x31F0...0x31FF).contains(v)
            || (0xFF66...0xFF9F).contains(v)
            || v == 0x30FD
            || v == 0x30FE
    }

    private static func isKanaNeutralScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if v == 0x30FC || v == 0xFF70 {
            return true
        }
        return CharacterSet.punctuationCharacters.contains(scalar)
            || CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}

@Suite("評価データセット変換・エクスポートテスト（Scripts/eval/eval_dataset.json）")
struct EvalDatasetExportTests {
    /// エクスポート実行テストを有効にするか（`SUMIFUJI_EXPORT_EVAL=1` 指定時のみ）。
    static var isExportEnabled: Bool {
        EvalDatasetExporter.isExportEnabled()
    }

    // MARK: - 常時実行される無副作用の単体テスト

    @Test("eval_dataset.json が正常に読み込め、36 問の必須項目が整っている")
    func loadsAndValidatesEvalDataset() throws {
        let datasetURL = EvalDatasetExporter.defaultDatasetURL()
        #expect(FileManager.default.fileExists(atPath: datasetURL.path))

        let entries = try EvalDatasetExporter.loadDataset(from: datasetURL)
        #expect(entries.count == 36)

        let ids = entries.map(\.id)
        #expect(Set(ids).count == entries.count)

        let expectedCategories: Set<String> = [
            "no_context",
            "preceding_context",
            "title_or_following_context",
        ]
        for entry in entries {
            #expect(!entry.id.isEmpty)
            #expect(expectedCategories.contains(entry.category))
            #expect(!entry.reading.isEmpty)
            #expect(!entry.expected.isEmpty)
        }
    }

    @Test("EvalDatasetEntry から仕様どおりの InputContext が生成される")
    func buildsExpectedInputContextFromEntry() {
        let emptyContextEntry = EvalDatasetEntry(
            id: "nc01",
            category: "no_context",
            preceding: "",
            following: "",
            title: "",
            reading: "あたらしいりふぁくたりんぐ",
            expected: "新しいリファクタリング",
            note: "テスト"
        )
        let emptyContext = emptyContextEntry.makeInputContext()
        #expect(emptyContext.precedingText == "")
        #expect(emptyContext.followingText == "")
        #expect(emptyContext.windowTitle == "")
        #expect(emptyContext.isSecureField == false)
        #expect(emptyContext.isHistoryFallback == false)

        let richContextEntry = EvalDatasetEntry(
            id: "tf08",
            category: "title_or_following_context",
            preceding: "直前テキスト",
            following: "の測定を行う。",
            title: "健康記録",
            reading: "たいおんをはかる",
            expected: "体温を測る",
            note: "テスト"
        )
        let richContext = richContextEntry.makeInputContext()
        #expect(richContext.precedingText == "直前テキスト")
        #expect(richContext.followingText == "の測定を行う。")
        #expect(richContext.windowTitle == "健康記録")
        #expect(richContext.isSecureField == false)
        #expect(richContext.isHistoryFallback == false)
    }

    @Test("SUMIFUJI_EVAL_MODES の解決が利用可能環境と明示指定に応じて正しく分岐する")
    func resolvesModesSafelyAcrossEnvironments() throws {
        // 未指定・all は利用可能環境に応じて全構成または非 Zenzai 構成のみを返す。
        let allWithZenzai = try EvalDatasetExporter.resolveModes(
            rawValue: nil,
            isZenzaiCompiled: true,
            hasZenzaiModel: true
        )
        #expect(allWithZenzai == [.plain, .reranker, .zenzai, .hybrid])

        let allWithoutZenzai = try EvalDatasetExporter.resolveModes(
            rawValue: "all",
            isZenzaiCompiled: false,
            hasZenzaiModel: false
        )
        #expect(allWithoutZenzai == [.plain, .reranker])

        let allWithoutModel = try EvalDatasetExporter.resolveModes(
            rawValue: "  ",
            isZenzaiCompiled: true,
            hasZenzaiModel: false
        )
        #expect(allWithoutModel == [.plain, .reranker])

        // 個別指定は大文字小文字を無視し、重複を先出順で排除する。
        let customModes = try EvalDatasetExporter.resolveModes(
            rawValue: "Hybrid, plain, HYBRID, Reranker",
            isZenzaiCompiled: true,
            hasZenzaiModel: true
        )
        #expect(customModes == [.hybrid, .plain, .reranker])

        // 明示的に Zenzai 系を要求したが Trait 無効またはモデル未配置なら明確にエラーとなる。
        #expect(throws: EvalDatasetExportError.zenzaiUnavailableForRequestedModes(
            modes: [.hybrid],
            isCompiled: false,
            hasModel: true
        )) {
            _ = try EvalDatasetExporter.resolveModes(
                rawValue: "plain,hybrid",
                isZenzaiCompiled: false,
                hasZenzaiModel: true
            )
        }

        // 未知のモード名や空要素はエラーとなる。
        #expect(throws: EvalDatasetExportError.invalidModeSpecification("unknown")) {
            _ = try EvalDatasetExporter.resolveModes(
                rawValue: "unknown",
                isZenzaiCompiled: true,
                hasZenzaiModel: true
            )
        }
        #expect(throws: EvalDatasetExportError.invalidModeSpecification("plain,,hybrid")) {
            _ = try EvalDatasetExporter.resolveModes(
                rawValue: "plain,,hybrid",
                isZenzaiCompiled: true,
                hasZenzaiModel: true
            )
        }
    }

    @Test("SUMIFUJI_EVAL_DATASET・出力プレフィックス・上書き防止ガードが仕様どおり動作する")
    func resolvesDatasetPathPrefixAndGuardsDefaultOutputs() throws {
        let repoRoot = EvalDatasetExporter.repositoryRootURL()
        let defaultDataset = EvalDatasetExporter.defaultDatasetURL()
        let defaultOutputDir = EvalDatasetExporter.defaultEvalDirectoryURL()

        // 1. データセットパス解決：未指定 → デフォルト、SUMIFUJI_EVAL_DATASET 優先、旧キーフォールバック。
        #expect(EvalDatasetExporter.resolveDatasetURL(environment: [:]) == defaultDataset)
        #expect(
            EvalDatasetExporter.resolveDatasetURL(environment: [
                EvalDatasetExporter.datasetEnvKey: "Scripts/eval/custom.json",
                EvalDatasetExporter.datasetPathEnvKey: "/tmp/ignored.json",
            ]) == repoRoot.appendingPathComponent("Scripts/eval/custom.json").standardizedFileURL
        )
        #expect(
            EvalDatasetExporter.resolveDatasetURL(environment: [
                EvalDatasetExporter.datasetPathEnvKey: "/tmp/legacy_eval.json",
            ]) == URL(fileURLWithPath: "/tmp/legacy_eval.json").standardizedFileURL
        )

        // 2. 出力ディレクトリ解決：未指定 → Scripts/eval、相対パス → リポジトリルート基準。
        #expect(EvalDatasetExporter.resolveOutputDirectoryURL(environment: [:]) == defaultOutputDir)
        #expect(
            EvalDatasetExporter.resolveOutputDirectoryURL(environment: [
                EvalDatasetExporter.outputDirEnvKey: "Scripts/eval/outputs",
            ]) == repoRoot.appendingPathComponent("Scripts/eval/outputs", isDirectory: true).standardizedFileURL
        )

        // 3. 出力プレフィックスの正規化とファイル名生成（既存 36 問互換・プレフィックス指定時の非上書き）。
        #expect(try EvalDatasetExporter.resolveOutputPrefix(environment: [:]) == nil)
        #expect(try EvalDatasetExporter.resolveOutputPrefix(environment: [
            EvalDatasetExporter.outputPrefixEnvKey: "wiki300",
        ]) == "wiki300_")
        #expect(try EvalDatasetExporter.resolveOutputPrefix(environment: [
            EvalDatasetExporter.outputPrefixEnvKey: "wiki300_",
        ]) == "wiki300_")
        #expect(try EvalDatasetExporter.resolveOutputPrefix(environment: [
            EvalDatasetExporter.outputPrefixEnvKey: "wiki300-",
        ]) == "wiki300-")

        #expect(EvalExportMode.hybrid.outputFileNames(prefix: nil) == ["sumifuji_hybrid.txt", "sumifuji.txt"])
        #expect(EvalExportMode.zenzai.outputFileNames(prefix: "wiki300") == ["wiki300_zenzai.txt"])
        #expect(EvalExportMode.hybrid.outputFileNames(prefix: "wiki300_") == ["wiki300_hybrid.txt"])

        // 4. 不正プレフィックス（パス区切り文字や ..）はエラーになる。
        #expect(throws: EvalDatasetExportError.invalidOutputPrefix("../evil")) {
            _ = try EvalDatasetExporter.resolveOutputPrefix(environment: [
                EvalDatasetExporter.outputPrefixEnvKey: "../evil",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidOutputPrefix("sub/wiki300")) {
            _ = try EvalDatasetExporter.resolveOutputPrefix(environment: [
                EvalDatasetExporter.outputPrefixEnvKey: "sub/wiki300",
            ])
        }

        // 5. 既定以外のデータセットで出力先ディレクトリ・プレフィックス両方未指定なら上書き防止エラーになる。
        let customDataset = repoRoot.appendingPathComponent("Scripts/eval/eval_dataset_wiki_300.json").standardizedFileURL
        #expect(throws: EvalDatasetExportError.unsafeDefaultOutputOverwrite(
            datasetPath: customDataset.path,
            outputDirectoryPath: defaultOutputDir.path
        )) {
            try EvalDatasetExporter.validateOutputDestination(
                datasetURL: customDataset,
                outputDirectoryURL: defaultOutputDir,
                outputPrefix: nil
            )
        }

        // プレフィックス指定・出力ディレクトリ変更・既定データセットのいずれかなら許可される。
        try EvalDatasetExporter.validateOutputDestination(
            datasetURL: customDataset,
            outputDirectoryURL: defaultOutputDir,
            outputPrefix: "wiki300_"
        )
        try EvalDatasetExporter.validateOutputDestination(
            datasetURL: customDataset,
            outputDirectoryURL: repoRoot.appendingPathComponent("Scripts/eval/outputs", isDirectory: true),
            outputPrefix: nil
        )
        try EvalDatasetExporter.validateOutputDestination(
            datasetURL: defaultDataset,
            outputDirectoryURL: defaultOutputDir,
            outputPrefix: nil
        )
    }

    @Test("変換・改行サニタイズ・キャッシュクリア・一時ディレクトリ書き出しが正確に動作する")
    func generatesSanitizedSingleLineOutputAndWritesAtomicallyToTempDirectory() throws {
        final class RecordingStubConverter: ContextAwareConverter, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var recordedCalls: [(segments: [CompositionSegment], context: InputContext)] = []
            private let responses: [String: [ConversionCandidate]]

            init(responses: [String: [ConversionCandidate]]) {
                self.responses = responses
            }

            func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
                lock.lock()
                recordedCalls.append((segments: segments, context: context))
                lock.unlock()
                let reading = segments.joinedText
                return responses[reading] ?? []
            }
        }

        let entries = [
            EvalDatasetEntry(
                id: "t1",
                category: "no_context",
                preceding: "",
                following: "",
                title: "",
                reading: "よみ1",
                expected: "漢字1",
                note: ""
            ),
            EvalDatasetEntry(
                id: "t2",
                category: "preceding_context",
                preceding: "直前",
                following: "",
                title: "",
                reading: "よみ2",
                expected: "改行なし候補",
                note: ""
            ),
            EvalDatasetEntry(
                id: "t3",
                category: "title_or_following_context",
                preceding: "",
                following: "直後",
                title: "タイトル",
                reading: "よみ3",
                expected: "よみ3",
                note: ""
            ),
        ]

        let stub = RecordingStubConverter(responses: [
            "よみ1": [
                ConversionCandidate(text: "漢字1", reading: "よみ1"),
                ConversionCandidate(text: "次点", reading: "よみ1"),
            ],
            "よみ2": [
                ConversionCandidate(text: "改行\r\nなし\n候補\r", reading: "よみ2"),
            ],
            "よみ3": [], // 空候補時は元の reading へフォールバックする
        ])

        var cachePurgeCount = 0
        let lines = EvalDatasetExporter.generatePredictionLines(
            entries: entries,
            converter: stub,
            beforeEachEntry: { cachePurgeCount += 1 }
        )

        #expect(cachePurgeCount == entries.count)
        #expect(lines == ["漢字1", "改行なし候補", "よみ3"])
        #expect(stub.recordedCalls.count == 3)
        #expect(stub.recordedCalls[0].segments == [.kana("よみ1")])
        #expect(stub.recordedCalls[2].context.windowTitle == "タイトル")
        #expect(stub.recordedCalls[2].context.followingText == "直後")
        #expect(stub.recordedCalls[2].context.isSecureField == false)
        #expect(stub.recordedCalls[2].context.isHistoryFallback == false)

        // 一時ディレクトリへ hybrid 出力（sumifuji_hybrid.txt + sumifuji.txt）と
        // プレフィックス付き出力（wiki300_hybrid.txt のみ）の双方を検証する。
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sumifuji-eval-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let formatted = try EvalDatasetExporter.formatPredictionText(
            lines: lines,
            expectedCount: entries.count,
            mode: .hybrid
        )
        let writtenURLs = try EvalDatasetExporter.writePredictionFiles(
            text: formatted,
            fileNames: EvalExportMode.hybrid.outputFileNames,
            outputDirectoryURL: tempDir
        )

        #expect(writtenURLs.count == 2)
        for url in writtenURLs {
            let content = try String(contentsOf: url, encoding: .utf8)
            #expect(content == "漢字1\n改行なし候補\nよみ3\n")
            let readBackLines = content.split(separator: "\n", omittingEmptySubsequences: false)
            // 末尾改行 1 つを含むため 3 行 + 末尾空要素 1 = 4 要素となる。
            #expect(readBackLines.count == entries.count + 1)
            #expect(readBackLines.last == "")
        }

        // プレフィックス付き書き出しが既存の sumifuji_hybrid.txt / sumifuji.txt に影響しないことを確認する。
        let prefixedURLs = try EvalDatasetExporter.writePredictionFiles(
            text: "別データ1\n別データ2\n別データ3\n",
            fileNames: EvalExportMode.hybrid.outputFileNames(prefix: "wiki300"),
            outputDirectoryURL: tempDir
        )
        #expect(prefixedURLs.map(\.lastPathComponent) == ["wiki300_hybrid.txt"])
        #expect(try String(contentsOf: prefixedURLs[0], encoding: .utf8) == "別データ1\n別データ2\n別データ3\n")
        #expect(try String(contentsOf: writtenURLs[0], encoding: .utf8) == "漢字1\n改行なし候補\nよみ3\n")
        #expect(try String(contentsOf: writtenURLs[1], encoding: .utf8) == "漢字1\n改行なし候補\nよみ3\n")
    }

    @Test("SUMIFUJI_EVAL_RICH_CANDIDATES / INFERENCE_LIMIT / RIGHT_CONTEXT の解決・バリデーションが仕様どおり動作する")
    func resolvesZenzaiOverridesSafely() throws {
        // 未指定・空白は本番既定値へ委譲（false, 3, nil＝モデル別自動判定）。
        #expect(try EvalDatasetExporter.resolveZenzaiOverrides(environment: [:]) == .default)
        #expect(try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
            EvalDatasetExporter.richCandidatesEnvKey: "   ",
            EvalDatasetExporter.inferenceLimitEnvKey: "",
            EvalDatasetExporter.rightContextEnvKey: " \t ",
        ]) == EvalZenzaiOverrides(
            requestRichCandidates: false,
            inferenceLimit: 3,
            enableRightSideContext: nil
        ))

        // 未指定（nil）を ZenzaiConfiguration へ渡すと v3.2 は自動 ON、v3.1 は安全弁 OFF となり、明示指定が優先される。
        let v32URL = URL(fileURLWithPath: "/tmp/zenz-v3.2-small-Q5_K_M.gguf")
        let v31URL = URL(fileURLWithPath: "/tmp/zenz-v3.1-small.gguf")
        let autoOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [:])
        #expect(
            ZenzaiConfiguration(
                modelURL: v32URL,
                enableRightSideContext: autoOverrides.enableRightSideContext
            ).enableRightSideContext == true
        )
        #expect(
            ZenzaiConfiguration(
                modelURL: v31URL,
                enableRightSideContext: autoOverrides.enableRightSideContext
            ).enableRightSideContext == false
        )
        let forceOffOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
            EvalDatasetExporter.rightContextEnvKey: "0",
        ])
        #expect(
            ZenzaiConfiguration(
                modelURL: v32URL,
                enableRightSideContext: forceOffOverrides.enableRightSideContext
            ).enableRightSideContext == false
        )
        let forceOnOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
            EvalDatasetExporter.rightContextEnvKey: "1",
        ])
        #expect(
            ZenzaiConfiguration(
                modelURL: v31URL,
                enableRightSideContext: forceOnOverrides.enableRightSideContext
            ).enableRightSideContext == true
        )

        // 有効な真偽値・正整数表現をすべて正しく受理する。
        #expect(try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
            EvalDatasetExporter.richCandidatesEnvKey: "1",
            EvalDatasetExporter.inferenceLimitEnvKey: "5",
            EvalDatasetExporter.rightContextEnvKey: "1",
        ]) == EvalZenzaiOverrides(
            requestRichCandidates: true,
            inferenceLimit: 5,
            enableRightSideContext: true
        ))

        #expect(try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
            EvalDatasetExporter.richCandidatesEnvKey: " TRUE ",
            EvalDatasetExporter.inferenceLimitEnvKey: " 1 ",
            EvalDatasetExporter.rightContextEnvKey: " True ",
        ]) == EvalZenzaiOverrides(
            requestRichCandidates: true,
            inferenceLimit: 1,
            enableRightSideContext: true
        ))

        #expect(try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
            EvalDatasetExporter.richCandidatesEnvKey: "false",
            EvalDatasetExporter.inferenceLimitEnvKey: "8",
            EvalDatasetExporter.rightContextEnvKey: "FALSE",
        ]) == EvalZenzaiOverrides(
            requestRichCandidates: false,
            inferenceLimit: 8,
            enableRightSideContext: false
        ))

        #expect(try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
            EvalDatasetExporter.richCandidatesEnvKey: "0",
            EvalDatasetExporter.rightContextEnvKey: "0",
        ]) == EvalZenzaiOverrides(
            requestRichCandidates: false,
            inferenceLimit: 3,
            enableRightSideContext: false
        ))

        // 不正値は実験条件ミスを防ぐため明示的エラーを投げる。
        #expect(throws: EvalDatasetExportError.invalidRichCandidatesSpecification("yes")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.richCandidatesEnvKey: "yes",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidRichCandidatesSpecification("2")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.richCandidatesEnvKey: "2",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidInferenceLimitSpecification("0")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.inferenceLimitEnvKey: "0",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidInferenceLimitSpecification("-3")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.inferenceLimitEnvKey: "-3",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidInferenceLimitSpecification("abc")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.inferenceLimitEnvKey: "abc",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidInferenceLimitSpecification("3.5")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.inferenceLimitEnvKey: "3.5",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidRightContextSpecification("yes")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.rightContextEnvKey: "yes",
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidRightContextSpecification("2")) {
            _ = try EvalDatasetExporter.resolveZenzaiOverrides(environment: [
                EvalDatasetExporter.rightContextEnvKey: "2",
            ])
        }
    }

    @Test("SUMIFUJI_EVAL_MODEL_PATH の優先解決・存在チェック・不正パスエラーが仕様どおり動作する")
    func resolvesModelPathOverrideAndRejectsMissingPaths() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sumifuji-eval-model-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primaryModelURL = tempDir.appendingPathComponent("zenz-v3.2-small-Q5_K_M.gguf").standardizedFileURL
        let fallbackModelURL = tempDir.appendingPathComponent("zenz-v3.1-small.gguf").standardizedFileURL
        try Data("mock-v3.2".utf8).write(to: primaryModelURL)
        try Data("mock-v3.1".utf8).write(to: fallbackModelURL)

        // 1. SUMIFUJI_EVAL_MODEL_PATH が SUMIFUJI_ZENZAI_MODEL_PATH より優先される。
        let resolvedEval = try EvalDatasetExporter.resolveModelURL(environment: [
            EvalDatasetExporter.modelPathEnvKey: primaryModelURL.path,
            ZenzaiModelLocator.environmentVariableName: fallbackModelURL.path,
        ])
        #expect(resolvedEval == primaryModelURL)

        // 2. SUMIFUJI_EVAL_MODEL_PATH 未指定時は SUMIFUJI_ZENZAI_MODEL_PATH が使われる。
        let resolvedZenzaiEnv = try EvalDatasetExporter.resolveModelURL(environment: [
            ZenzaiModelLocator.environmentVariableName: fallbackModelURL.path,
        ])
        #expect(resolvedZenzaiEnv == fallbackModelURL)

        // 3. 存在しないファイルやディレクトリ指定時は静かにフォールバックせず明示エラーとなる。
        let missingPath = tempDir.appendingPathComponent("nonexistent.gguf").path
        #expect(throws: EvalDatasetExportError.invalidModelPath(missingPath)) {
            _ = try EvalDatasetExporter.resolveModelURL(environment: [
                EvalDatasetExporter.modelPathEnvKey: missingPath,
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidModelPath(tempDir.path)) {
            _ = try EvalDatasetExporter.resolveModelURL(environment: [
                EvalDatasetExporter.modelPathEnvKey: tempDir.path,
            ])
        }
        #expect(throws: EvalDatasetExportError.invalidModelPath(missingPath)) {
            _ = try EvalDatasetExporter.resolveModelURL(environment: [
                ZenzaiModelLocator.environmentVariableName: missingPath,
            ])
        }
    }

    @Test("実質変換候補数分布・Oracle Recall（末尾句点無視）・定常レイテンシ集計・JSON出力が正確に動作し本文を含まない")
    func aggregatesEvaluationMetricsWithoutLeakingText() throws {
        final class StaticStubConverter: ContextAwareConverter, @unchecked Sendable {
            private let responses: [String: [ConversionCandidate]]

            init(responses: [String: [ConversionCandidate]]) {
                self.responses = responses
            }

            func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
                responses[segments.joinedText] ?? []
            }
        }

        let secretTitle = "極秘プロジェクト計画書"
        let secretPreceding = "秘密の直前コンテキスト"
        let entries = [
            // 1. Top-1 正解（末尾の「。」差を無視して一致）、実質候補 1 件（読み・全文カタカナ除外）
            EvalDatasetEntry(
                id: "m1",
                category: "no_context",
                preceding: secretPreceding,
                following: "",
                title: secretTitle,
                reading: "こうせいする。",
                expected: "校正する。",
                note: ""
            ),
            // 2. Top-1 不正解だが第 2 候補に expected（末尾「。」無視）あり → Oracle Rescue、実質候補 2 件
            EvalDatasetEntry(
                id: "m2",
                category: "preceding_context",
                preceding: secretPreceding,
                following: "",
                title: secretTitle,
                reading: "きかい",
                expected: "機械。",
                note: ""
            ),
            // 3. 不正解かつ候補に expected なし、実質候補 4 件（重複は 1 件カウント）
            EvalDatasetEntry(
                id: "m3",
                category: "title_or_following_context",
                preceding: "",
                following: "秘密の直後文脈",
                title: secretTitle,
                reading: "せいさく",
                expected: "製作",
                note: ""
            ),
            // 4. 全候補が全文カタカナ・ひらがなのみ → 実質候補 0 件（バグ自体は Top-1 正解）
            EvalDatasetEntry(
                id: "m4",
                category: "title_or_following_context",
                preceding: "",
                following: "",
                title: secretTitle,
                reading: "バグ",
                expected: "バグ",
                note: ""
            ),
            // 5. ひらがな＋カタカナ混在候補（「リファクタリングする」）は実質候補としてカウントされる
            EvalDatasetEntry(
                id: "m5",
                category: "no_context",
                preceding: "",
                following: "",
                title: "",
                reading: "りふぁくたりんぐする",
                expected: "リファクタリングする",
                note: ""
            ),
        ]

        let stub = StaticStubConverter(responses: [
            "こうせいする。": [
                ConversionCandidate(text: "校正する", reading: "こうせいする。"),
                ConversionCandidate(text: "こうせいする。", reading: "こうせいする。"),
                ConversionCandidate(text: "コウセイスル。", reading: "こうせいする。"),
            ],
            "きかい": [
                ConversionCandidate(text: "機会", reading: "きかい"),
                ConversionCandidate(text: "機械", reading: "きかい"),
                ConversionCandidate(text: "キカイ", reading: "きかい"),
                ConversionCandidate(text: "きかい", reading: "きかい"),
            ],
            "せいさく": [
                ConversionCandidate(text: "政策", reading: "せいさく"),
                ConversionCandidate(text: "制作", reading: "せいさく"),
                ConversionCandidate(text: "制策", reading: "せいさく"),
                ConversionCandidate(text: "生策", reading: "せいさく"),
                ConversionCandidate(text: "政策", reading: "せいさく"), // 重複は無視
                ConversionCandidate(text: "セイサク", reading: "せいさく"),
            ],
            "バグ": [
                ConversionCandidate(text: "バグ", reading: "バグ"),
                ConversionCandidate(text: "ばぐ", reading: "バグ"),
            ],
            "りふぁくたりんぐする": [
                ConversionCandidate(text: "リファクタリングする", reading: "りふぁくたりんぐする"),
                ConversionCandidate(text: "リファクタリングスル", reading: "りふぁくたりんぐする"),
                ConversionCandidate(text: "りふぁくたりんぐする", reading: "りふぁくたりんぐする"),
            ],
        ])

        let result = EvalDatasetExporter.evaluateMode(
            mode: .zenzai,
            entries: entries,
            converter: stub,
            warmupSkipCount: 3
        )

        #expect(result.lines == ["校正する", "機会", "政策", "バグ", "リファクタリングする"])
        let m = result.metrics
        #expect(m.mode == "zenzai")
        #expect(m.totalCases == 5)
        #expect(m.top1CorrectCount == 3) // m1, m4, m5
        #expect(m.incorrectCount == 2)   // m2, m3
        #expect(m.rescuableInRank2PlusCount == 1) // m2 のみ
        #expect(m.oracleCorrectCount == 4) // 3 + 1
        #expect(abs(m.oracleRecall - 0.8) < 1e-9)
        #expect(abs(m.rescuableRateAmongIncorrect - 0.5) < 1e-9)

        // 実質候補数分布: m4=0件, m1=1件, m5=1件, m2=2件, m3=4件
        #expect(m.substantiveCandidateCount.zero == 1)
        #expect(m.substantiveCandidateCount.exactlyOne == 2)
        #expect(m.substantiveCandidateCount.twoToThree == 1)
        #expect(m.substantiveCandidateCount.fourOrMore == 1)
        #expect(m.substantiveCandidateCount.total == entries.count)
        #expect(m.substantiveCandidateCount.max == 4)
        #expect(abs(m.substantiveCandidateCount.mean - 1.6) < 1e-9)

        // 5 件中先頭 3 件をウォームアップ除外 → 定常サンプルは 2 件。
        #expect(m.latencyMs.warmupSkippedCount == 3)
        #expect(m.latencyMs.steadySampleCount == 2)
        #expect(m.latencyMs.meanMs >= 0)
        #expect(m.latencyMs.maxMs >= m.latencyMs.p95Ms)

        // レイテンシ統計の厳密計算（先頭 3 件のスパイクを除外した 10, 20, 30, 40, 50）。
        let latency = EvalDatasetExporter.computeLatencyMetrics(
            samplesMs: [500.0, 400.0, 300.0, 50.0, 10.0, 30.0, 40.0, 20.0],
            warmupSkipCount: 3
        )
        #expect(latency.warmupSkippedCount == 3)
        #expect(latency.steadySampleCount == 5)
        #expect(abs(latency.meanMs - 30.0) < 1e-9)
        #expect(abs(latency.p50Ms - 30.0) < 1e-9)
        #expect(abs(latency.p95Ms - 50.0) < 1e-9)
        #expect(abs(latency.maxMs - 50.0) < 1e-9)

        // 3 件以下ではゼロ除算せず全件集計される。
        let smallLatency = EvalDatasetExporter.computeLatencyMetrics(
            samplesMs: [12.0, 24.0],
            warmupSkipCount: 3
        )
        #expect(smallLatency.warmupSkippedCount == 0)
        #expect(smallLatency.steadySampleCount == 2)
        #expect(abs(smallLatency.meanMs - 18.0) < 1e-9)

        // 軽量 JSON 出力とサマリー出力に本文・タイトル・読み・期待値・個人パスが一切含まれないこと。
        let mockFullModelURL = URL(
            fileURLWithPath: "/Users/secret-user/Library/Application Support/SumiFuji/Models/zenz-v3.2-small-Q5_K_M.gguf"
        )
        let report = EvalMetricsReport(
            datasetCaseCount: entries.count,
            zenzaiModelFileName: mockFullModelURL.lastPathComponent,
            zenzaiRichCandidates: true,
            zenzaiInferenceLimit: 5,
            zenzaiRightSideContext: true,
            zenzaiIsCPUOnly: false,
            clauseRerankMode: nil,
            modes: [m]
        )
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sumifuji-eval-metrics-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metricsURL = try EvalDatasetExporter.writeMetricsReport(
            report,
            prefix: "step2a",
            outputDirectoryURL: tempDir
        )
        #expect(metricsURL.lastPathComponent == "step2a_metrics.json")
        #expect(EvalDatasetExporter.metricsFileName(prefix: nil) == "sumifuji_metrics.json")

        let jsonString = try String(contentsOf: metricsURL, encoding: .utf8)
        let decoded = try JSONDecoder().decode(EvalMetricsReport.self, from: Data(jsonString.utf8))
        #expect(decoded == report)
        #expect(decoded.zenzaiModelFileName == "zenz-v3.2-small-Q5_K_M.gguf")
        #expect(decoded.zenzaiRightSideContext == true)

        let summary = EvalDatasetExporter.formatMetricsSummary(report)
        #expect(summary.contains("model=zenz-v3.2-small-Q5_K_M.gguf"))
        #expect(summary.contains("enableRightSideContext=true"))
        for forbidden in [
            secretTitle,
            secretPreceding,
            "秘密の直後文脈",
            "校正する",
            "リファクタリング",
            "m1",
            "/Users/",
            "secret-user",
            "Application Support",
        ] {
            #expect(!jsonString.contains(forbidden), "メトリクス JSON に本文・タイトル・個人パス等を含んではいけない: \(forbidden)")
            #expect(!summary.contains(forbidden), "メトリクスサマリーに本文・タイトル・個人パス等を含んではいけない: \(forbidden)")
        }
    }

    @Test("環境変数から動的カタカナ辞書評価設定を解決・検証できる")
    func resolvesDynamicKatakanaConfigurationFromEnvironment() throws {
        let defaultConfig = try EvalDatasetExporter.resolveDynamicKatakanaConfiguration(environment: [:])
        #expect(defaultConfig == .default)

        let enabledConfig = try EvalDatasetExporter.resolveDynamicKatakanaConfiguration(environment: [
            EvalDatasetExporter.dynamicKatakanaEnvKey: "1",
            EvalDatasetExporter.dynamicKatakanaIncludeTitleEnvKey: "0",
            EvalDatasetExporter.dynamicKatakanaMinLengthEnvKey: "4",
            EvalDatasetExporter.dynamicKatakanaValueEnvKey: "-8.5",
        ])
        #expect(enabledConfig.isEnabled == true)
        #expect(enabledConfig.includeWindowTitle == false)
        #expect(enabledConfig.minimumLength == 4)
        #expect(enabledConfig.baseEntryValue == -8.5)

        #expect(throws: EvalDatasetExportError.self) {
            _ = try EvalDatasetExporter.resolveDynamicKatakanaConfiguration(environment: [
                EvalDatasetExporter.dynamicKatakanaEnvKey: "maybe",
            ])
        }
        #expect(throws: EvalDatasetExportError.self) {
            _ = try EvalDatasetExporter.resolveDynamicKatakanaConfiguration(environment: [
                EvalDatasetExporter.dynamicKatakanaMinLengthEnvKey: "1",
            ])
        }
        #expect(throws: EvalDatasetExportError.self) {
            _ = try EvalDatasetExporter.resolveDynamicKatakanaConfiguration(environment: [
                EvalDatasetExporter.dynamicKatakanaValueEnvKey: "-20",
            ])
        }
    }

    @Test("実辞書 Plain 変換で eval_dataset.json 全 36 問が非空・単一行で変換できる（ファイル書き出しなし）")
    func dryRunsAllDatasetEntriesWithPlainConverter() throws {
        let entries = try EvalDatasetExporter.loadDataset(
            from: EvalDatasetExporter.defaultDatasetURL()
        )
        let plain = AzooKeyConverter(preloadDictionary: true)
        let lines = EvalDatasetExporter.generatePredictionLines(
            entries: entries,
            converter: plain
        )

        #expect(lines.count == entries.count)
        for (entry, line) in zip(entries, lines) {
            #expect(!line.isEmpty, "[\(entry.id)] 変換結果が空になってはいけない")
            #expect(!line.contains("\n") && !line.contains("\r"), "[\(entry.id)] 改行を含んではいけない")
        }
    }

    // MARK: - 環境変数 SUMIFUJI_EXPORT_EVAL=1 指定時のみ実行されるファイルエクスポート

    @Test(
        "eval_dataset.json 全問を各構成で自動変換し score_ime.py 用テキストを書き出す",
        .enabled(if: EvalDatasetExportTests.isExportEnabled)
    )
    func exportsEvaluationPredictionsToFiles() throws {
        let environment = ProcessInfo.processInfo.environment
        let datasetURL = EvalDatasetExporter.resolveDatasetURL(environment: environment)
        let outputDirURL = EvalDatasetExporter.resolveOutputDirectoryURL(environment: environment)
        let outputPrefix = try EvalDatasetExporter.resolveOutputPrefix(environment: environment)
        try EvalDatasetExporter.validateOutputDestination(
            datasetURL: datasetURL,
            outputDirectoryURL: outputDirURL,
            outputPrefix: outputPrefix
        )

        let entries = try EvalDatasetExporter.loadDataset(from: datasetURL)
        #expect(!entries.isEmpty, "評価データセットが空です: \(datasetURL.path)")

        let isZenzaiCompiled = ZenzaiBackendAvailability.isCompiled
        let resolvedModelURL = try EvalDatasetExporter.resolveModelURL(environment: environment)
        let zenzaiOverrides = try EvalDatasetExporter.resolveZenzaiOverrides(environment: environment)
        let clauseRerankMode = try EvalDatasetExporter.resolveClauseRerankMode(environment: environment)
        let autoRerankConfig = try EvalDatasetExporter.resolveAutoRerankingConfiguration(environment: environment)
        let dynamicKatakanaConfig = try EvalDatasetExporter.resolveDynamicKatakanaConfiguration(environment: environment)
        let clausePostProcessor: any ClausePostProcessor = clauseRerankMode.isAutoRerankEnabled
            ? AutoRerankingClausePostProcessor(configuration: autoRerankConfig)
            : NoOpClausePostProcessor()
        let modes = try EvalDatasetExporter.resolveModes(
            rawValue: environment[EvalDatasetExporter.modesEnvKey],
            isZenzaiCompiled: isZenzaiCompiled,
            hasZenzaiModel: resolvedModelURL != nil
        )

        let needsPlainBase = modes.contains(.plain) || modes.contains(.reranker)
        let needsZenzaiBase = modes.contains { $0.requiresZenzai }

        let plainConverter: AzooKeyConverter? = needsPlainBase
            ? AzooKeyConverter(
                preloadDictionary: true,
                clausePostProcessor: clausePostProcessor,
                dynamicKatakanaConfiguration: dynamicKatakanaConfig
            )
            : nil
        let rerankerConverter: ContextRerankingConverter? = plainConverter.map {
            ContextRerankingConverter(
                base: $0,
                clausePostProcessor: clausePostProcessor
            )
        }

        let zenzaiConverter: AzooKeyConverter?
        let hybridConverter: ContextRerankingConverter?
        let resolvedZenzaiConfig: ZenzaiConfiguration?
        if needsZenzaiBase {
            let modelURL = try #require(resolvedModelURL)
            let zenzaiConfig = ZenzaiConfiguration(
                modelURL: modelURL,
                inferenceLimit: zenzaiOverrides.inferenceLimit,
                requestRichCandidates: zenzaiOverrides.requestRichCandidates,
                enableRightSideContext: zenzaiOverrides.enableRightSideContext
            )
            let createdZenzai = AzooKeyConverter(
                preloadDictionary: true,
                zenzaiConfiguration: zenzaiConfig,
                clausePostProcessor: clausePostProcessor,
                dynamicKatakanaConfiguration: dynamicKatakanaConfig
            )
            guard createdZenzai.warmUpZenzai() else {
                throw EvalDatasetExportError.zenzaiWarmupFailed(modelPath: modelURL.path)
            }
            resolvedZenzaiConfig = zenzaiConfig
            zenzaiConverter = createdZenzai
            hybridConverter = ContextRerankingConverter(
                base: createdZenzai,
                clausePostProcessor: clausePostProcessor
            )
        } else {
            resolvedZenzaiConfig = nil
            zenzaiConverter = nil
            hybridConverter = nil
        }

        var collectedMetrics: [EvalModeMetrics] = []
        collectedMetrics.reserveCapacity(modes.count)

        for mode in modes {
            let runResult: EvalModeRunResult
            switch mode {
            case .plain:
                let converter = try #require(plainConverter)
                runResult = EvalDatasetExporter.evaluateMode(
                    mode: mode,
                    entries: entries,
                    converter: converter,
                    useClauses: clauseRerankMode.usesClausesPath
                )
            case .reranker:
                let converter = try #require(rerankerConverter)
                runResult = EvalDatasetExporter.evaluateMode(
                    mode: mode,
                    entries: entries,
                    converter: converter,
                    useClauses: clauseRerankMode.usesClausesPath
                )
            case .zenzai:
                let converter = try #require(zenzaiConverter)
                runResult = EvalDatasetExporter.evaluateMode(
                    mode: mode,
                    entries: entries,
                    converter: converter,
                    useClauses: clauseRerankMode.usesClausesPath,
                    beforeEachEntry: { converter.purgeZenzaiMemoizationCache() }
                )
                guard !converter.isZenzaiDisabledForFallback else {
                    throw EvalDatasetExportError.zenzaiFellBackDuringExport(mode: mode)
                }
            case .hybrid:
                let baseZenzai = try #require(zenzaiConverter)
                let converter = try #require(hybridConverter)
                runResult = EvalDatasetExporter.evaluateMode(
                    mode: mode,
                    entries: entries,
                    converter: converter,
                    useClauses: clauseRerankMode.usesClausesPath,
                    beforeEachEntry: { baseZenzai.purgeZenzaiMemoizationCache() }
                )
                guard !baseZenzai.isZenzaiDisabledForFallback else {
                    throw EvalDatasetExportError.zenzaiFellBackDuringExport(mode: mode)
                }
            }

            collectedMetrics.append(runResult.metrics)

            let formattedText = try EvalDatasetExporter.formatPredictionText(
                lines: runResult.lines,
                expectedCount: entries.count,
                mode: mode
            )
            let writtenURLs = try EvalDatasetExporter.writePredictionFiles(
                text: formattedText,
                fileNames: mode.outputFileNames(prefix: outputPrefix),
                outputDirectoryURL: outputDirURL
            )

            for writtenURL in writtenURLs {
                let content = try String(contentsOf: writtenURL, encoding: .utf8)
                let nonEmptyLines = content.components(separatedBy: .newlines).dropLast()
                #expect(
                    nonEmptyLines.count == entries.count,
                    "書き出し後の行数が一致しません（file=\(writtenURL.lastPathComponent), expected=\(entries.count), actual=\(nonEmptyLines.count)）"
                )
            }
        }

        let effectiveRightSideContext = resolvedZenzaiConfig?.enableRightSideContext
            ?? zenzaiOverrides.enableRightSideContext
            ?? false
        let report = EvalMetricsReport(
            datasetCaseCount: entries.count,
            zenzaiModelFileName: needsZenzaiBase ? resolvedModelURL?.lastPathComponent : nil,
            zenzaiRichCandidates: zenzaiOverrides.requestRichCandidates,
            zenzaiInferenceLimit: zenzaiOverrides.inferenceLimit,
            zenzaiRightSideContext: effectiveRightSideContext,
            zenzaiIsCPUOnly: ZenzaiBackendAvailability.isCPUOnly,
            clauseRerankMode: clauseRerankMode.usesClausesPath ? clauseRerankMode.rawValue : nil,
            clauseRerankScanMax: clauseRerankMode.isAutoRerankEnabled ? autoRerankConfig.rerankingConfiguration.maxPrecedingScanLength : nil,
            clauseRerankProximityFloor: clauseRerankMode.isAutoRerankEnabled ? autoRerankConfig.rerankingConfiguration.proximityFloorRatio : nil,
            clauseRerankTwoCharPartialMinBoost: clauseRerankMode.isAutoRerankEnabled ? autoRerankConfig.minimumTwoCharPartialPromotionBoost : nil,
            dynamicKatakanaEnabled: dynamicKatakanaConfig.isEnabled,
            dynamicKatakanaIncludeTitle: dynamicKatakanaConfig.includeWindowTitle,
            dynamicKatakanaMinLength: dynamicKatakanaConfig.minimumLength,
            dynamicKatakanaBaseValue: dynamicKatakanaConfig.baseEntryValue,
            modes: collectedMetrics
        )
        _ = try EvalDatasetExporter.writeMetricsReport(
            report,
            prefix: outputPrefix,
            outputDirectoryURL: outputDirURL
        )
        print(EvalDatasetExporter.formatMetricsSummary(report))
    }
}
