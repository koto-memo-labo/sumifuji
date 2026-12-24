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
}

/// 評価エクスポート処理で発生するエラー。
enum EvalDatasetExportError: Error, Equatable, CustomStringConvertible, Sendable {
    case invalidModeSpecification(String)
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
    static let datasetPathEnvKey = "KOTOTYPE_EVAL_DATASET_PATH"
    static let outputDirEnvKey = "KOTOTYPE_EVAL_OUTPUT_DIR"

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
    static func resolveDatasetURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        filePath: StaticString = #filePath
    ) -> URL {
        if let raw = environment[datasetPathEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL
        }
        return defaultDatasetURL(filePath: filePath)
    }

    /// 環境変数または既定パスから出力ディレクトリ URL を解決する。
    static func resolveOutputDirectoryURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        filePath: StaticString = #filePath
    ) -> URL {
        if let raw = environment[outputDirEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        }
        return defaultEvalDirectoryURL(filePath: filePath)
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

        // 一時ディレクトリへ hybrid 出力（kototype_hybrid.txt + kototype.txt）を検証する。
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
                fileNames: mode.outputFileNames,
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
