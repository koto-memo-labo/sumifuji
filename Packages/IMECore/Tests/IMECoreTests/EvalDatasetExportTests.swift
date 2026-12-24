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
    /// - `prefix` 指定時は `<normalizedPrefix><mode>.txt` のみを返し、既存の `kototype.txt` 等を上書きしない。
    func outputFileNames(prefix: String?) -> [String] {
        guard let normalizedPrefix = EvalDatasetExporter.normalizeOutputPrefix(prefix) else {
            switch self {
            case .plain:
                return ["kototype_plain.txt"]
            case .reranker:
                return ["kototype_reranker.txt"]
            case .zenzai:
                return ["kototype_zenzai.txt"]
            case .hybrid:
                return ["kototype_hybrid.txt", "kototype.txt"]
            }
        }
        return ["\(normalizedPrefix)\(rawValue).txt"]
    }
}

/// 評価エクスポート処理で発生するエラー。
enum EvalDatasetExportError: Error, Equatable, CustomStringConvertible, Sendable {
    case invalidModeSpecification(String)
    case invalidOutputPrefix(String)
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
            return "KOTOTYPE_EVAL_MODES の指定が不正です: \"\(raw)\"（all または plain,reranker,zenzai,hybrid のカンマ区切りを指定してください）"
        case .invalidOutputPrefix(let raw):
            return "KOTOTYPE_EVAL_OUTPUT_PREFIX の指定が不正です: \"\(raw)\"（パス区切り文字や '..' は指定できません。出力先ディレクトリ変更には KOTOTYPE_EVAL_OUTPUT_DIR を使用してください）"
        case .unsafeDefaultOutputOverwrite(let datasetPath, let outputDirectoryPath):
            return "既定以外のデータセット（\(datasetPath)）に対して出力先が既定の \(outputDirectoryPath) のままです。既存の 36 問出力を上書きしないよう KOTOTYPE_EVAL_OUTPUT_PREFIX または KOTOTYPE_EVAL_OUTPUT_DIR を指定してください。"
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
    static let exportEnabledEnvKey = "KOTOTYPE_EXPORT_EVAL"
    static let modesEnvKey = "KOTOTYPE_EVAL_MODES"
    static let datasetEnvKey = "KOTOTYPE_EVAL_DATASET"
    static let datasetPathEnvKey = "KOTOTYPE_EVAL_DATASET_PATH"
    static let outputDirEnvKey = "KOTOTYPE_EVAL_OUTPUT_DIR"
    static let outputPrefixEnvKey = "KOTOTYPE_EVAL_OUTPUT_PREFIX"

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
    /// 優先順位: `KOTOTYPE_EVAL_DATASET` → `KOTOTYPE_EVAL_DATASET_PATH`（後方互換）→ 既定 `Scripts/eval/eval_dataset.json`。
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

    /// 環境変数 `KOTOTYPE_EVAL_OUTPUT_PREFIX` を検証・正規化して返す。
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

    /// `KOTOTYPE_EVAL_MODES` と実行環境（Trait / モデル有無）から実行対象モードを決定する。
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

    /// データセット全問を指定変換器で順次変換し、第 1 候補テキストの配列を生成する。
    static func generatePredictionLines(
        entries: [EvalDatasetEntry],
        converter: any ContextAwareConverter,
        beforeEachEntry: (() -> Void)? = nil
    ) -> [String] {
        entries.map { entry in
            beforeEachEntry?()
            let context = entry.makeInputContext()
            let candidates = converter.convert(
                segments: [.kana(entry.reading)],
                context: context
            )
            let primaryText = candidates.first?.text ?? entry.reading
            return sanitizeSingleLine(primaryText, fallback: entry.reading)
        }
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
}

@Suite("評価データセット変換・エクスポートテスト（Scripts/eval/eval_dataset.json）")
struct EvalDatasetExportTests {
    /// エクスポート実行テストを有効にするか（`KOTOTYPE_EXPORT_EVAL=1` 指定時のみ）。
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

    @Test("KOTOTYPE_EVAL_MODES の解決が利用可能環境と明示指定に応じて正しく分岐する")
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

    @Test("KOTOTYPE_EVAL_DATASET・出力プレフィックス・上書き防止ガードが仕様どおり動作する")
    func resolvesDatasetPathPrefixAndGuardsDefaultOutputs() throws {
        let repoRoot = EvalDatasetExporter.repositoryRootURL()
        let defaultDataset = EvalDatasetExporter.defaultDatasetURL()
        let defaultOutputDir = EvalDatasetExporter.defaultEvalDirectoryURL()

        // 1. データセットパス解決：未指定 → デフォルト、KOTOTYPE_EVAL_DATASET 優先、旧キーフォールバック。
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

        #expect(EvalExportMode.hybrid.outputFileNames(prefix: nil) == ["kototype_hybrid.txt", "kototype.txt"])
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

        // 一時ディレクトリへ hybrid 出力（kototype_hybrid.txt + kototype.txt）と
        // プレフィックス付き出力（wiki300_hybrid.txt のみ）の双方を検証する。
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kototype-eval-export-\(UUID().uuidString)", isDirectory: true)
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

        // プレフィックス付き書き出しが既存の kototype_hybrid.txt / kototype.txt に影響しないことを確認する。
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

    // MARK: - 環境変数 KOTOTYPE_EXPORT_EVAL=1 指定時のみ実行されるファイルエクスポート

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
        let resolvedModelURL = ZenzaiModelLocator.resolveModelURL(environment: environment)
        let modes = try EvalDatasetExporter.resolveModes(
            rawValue: environment[EvalDatasetExporter.modesEnvKey],
            isZenzaiCompiled: isZenzaiCompiled,
            hasZenzaiModel: resolvedModelURL != nil
        )

        let needsPlainBase = modes.contains(.plain) || modes.contains(.reranker)
        let needsZenzaiBase = modes.contains { $0.requiresZenzai }

        let plainConverter: AzooKeyConverter? = needsPlainBase
            ? AzooKeyConverter(preloadDictionary: true)
            : nil
        let rerankerConverter: ContextRerankingConverter? = plainConverter.map {
            ContextRerankingConverter(base: $0)
        }

        let zenzaiConverter: AzooKeyConverter?
        let hybridConverter: ContextRerankingConverter?
        if needsZenzaiBase {
            let modelURL = try #require(resolvedModelURL)
            let zenzaiConfig = ZenzaiConfiguration(modelURL: modelURL)
            let createdZenzai = AzooKeyConverter(
                preloadDictionary: true,
                zenzaiConfiguration: zenzaiConfig
            )
            guard createdZenzai.warmUpZenzai() else {
                throw EvalDatasetExportError.zenzaiWarmupFailed(modelPath: modelURL.path)
            }
            zenzaiConverter = createdZenzai
            hybridConverter = ContextRerankingConverter(base: createdZenzai)
        } else {
            zenzaiConverter = nil
            hybridConverter = nil
        }

        for mode in modes {
            let lines: [String]
            switch mode {
            case .plain:
                let converter = try #require(plainConverter)
                lines = EvalDatasetExporter.generatePredictionLines(
                    entries: entries,
                    converter: converter
                )
            case .reranker:
                let converter = try #require(rerankerConverter)
                lines = EvalDatasetExporter.generatePredictionLines(
                    entries: entries,
                    converter: converter
                )
            case .zenzai:
                let converter = try #require(zenzaiConverter)
                lines = EvalDatasetExporter.generatePredictionLines(
                    entries: entries,
                    converter: converter,
                    beforeEachEntry: { converter.purgeZenzaiMemoizationCache() }
                )
                guard !converter.isZenzaiDisabledForFallback else {
                    throw EvalDatasetExportError.zenzaiFellBackDuringExport(mode: mode)
                }
            case .hybrid:
                let baseZenzai = try #require(zenzaiConverter)
                let converter = try #require(hybridConverter)
                lines = EvalDatasetExporter.generatePredictionLines(
                    entries: entries,
                    converter: converter,
                    beforeEachEntry: { baseZenzai.purgeZenzaiMemoizationCache() }
                )
                guard !baseZenzai.isZenzaiDisabledForFallback else {
                    throw EvalDatasetExportError.zenzaiFellBackDuringExport(mode: mode)
                }
            }

            let formattedText = try EvalDatasetExporter.formatPredictionText(
                lines: lines,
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
    }
}
