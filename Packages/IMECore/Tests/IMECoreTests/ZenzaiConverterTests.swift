import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary
import Testing
@testable import IMECore

@Suite("Zenzai 設定・フォールバック・機密入力欄遮断テスト")
struct ZenzaiConverterTests {
    private static let plainConverter = AzooKeyConverter()

    // MARK: - ZenzaiConfiguration

    @Test("ZenzaiConfiguration のデフォルト値と境界クランプが仕様どおりである")
    func validatesConfigurationDefaultsAndClamping() {
        let modelURL = URL(fileURLWithPath: "/tmp/zenz-test.gguf")
        let defaultConfig = ZenzaiConfiguration(modelURL: modelURL)

        #expect(defaultConfig.modelVersion == .v3)
        #expect(defaultConfig.inferenceLimit == 3)
        #expect(defaultConfig.requestRichCandidates == false)
        #expect(defaultConfig.maxLeftContextLength == 40)
        #expect(defaultConfig.maxRightContextLength == 40)
        #expect(defaultConfig.enableRightSideContext == false)
        #expect(defaultConfig.enableWindowTitleAsTopic == true)
        #expect(defaultConfig.profile == nil)
        #expect(defaultConfig.style == nil)
        #expect(defaultConfig.preference == nil)
        #expect(defaultConfig.enableAlignmentSeparator == false)

        let clamped = ZenzaiConfiguration(
            modelURL: modelURL,
            modelVersion: .v2,
            inferenceLimit: 0,
            maxLeftContextLength: -10,
            maxRightContextLength: -5,
            profile: "   \n ",
            style: " 技術文書 ",
            preference: ""
        )
        #expect(clamped.modelVersion == .v2)
        #expect(clamped.inferenceLimit == 1)
        #expect(clamped.maxLeftContextLength == 0)
        #expect(clamped.maxRightContextLength == 0)
        #expect(clamped.profile == nil)
        #expect(clamped.style == "技術文書")
        #expect(clamped.preference == nil)
    }

    // MARK: - ZenzaiModelLocator

    @Test("ZenzaiModelLocator が環境変数・デフォルトディレクトリ・不正パスを安全に解決する")
    func resolvesLocalModelPathsSafely() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("kototype-zenzai-locator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let envModelURL = tempRoot.appendingPathComponent("custom.gguf")
        let defaultModelURL = tempRoot.appendingPathComponent(ZenzaiModelLocator.defaultModelFileName)
        let otherGgufURL = tempRoot.appendingPathComponent("a-other.gguf")
        let nonGgufURL = tempRoot.appendingPathComponent("readme.txt")
        let subDirURL = tempRoot.appendingPathComponent("subdir.gguf", isDirectory: true)

        try Data("dummy".utf8).write(to: envModelURL)
        try Data("dummy".utf8).write(to: otherGgufURL)
        try Data("dummy".utf8).write(to: nonGgufURL)
        try FileManager.default.createDirectory(at: subDirURL, withIntermediateDirectories: true)

        // 1. 環境変数が有効なファイルを指す場合は最優先で解決される。
        let resolvedFromEnv = ZenzaiModelLocator.resolveModelURL(
            environment: [ZenzaiModelLocator.environmentVariableName: envModelURL.path],
            modelsDirectoryURL: tempRoot
        )
        #expect(resolvedFromEnv == envModelURL.standardizedFileURL)

        // 2. 環境変数が存在しないファイルを指す場合はデフォルトディレクトリへフォールバックせず nil。
        let missingEnvPath = tempRoot.appendingPathComponent("does-not-exist.gguf").path
        let resolvedFromMissingEnv = ZenzaiModelLocator.resolveModelURL(
            environment: [ZenzaiModelLocator.environmentVariableName: missingEnvPath],
            modelsDirectoryURL: tempRoot
        )
        #expect(resolvedFromMissingEnv == nil)

        // 3. ディレクトリが指定された場合は通常ファイルではないため nil。
        let resolvedFromDir = ZenzaiModelLocator.resolveModelURL(
            environment: [ZenzaiModelLocator.environmentVariableName: subDirURL.path],
            modelsDirectoryURL: tempRoot
        )
        #expect(resolvedFromDir == nil)

        // 4. 環境変数未設定時は既定ファイルがなければ .gguf スキャンで通常ファイルを選ぶ（ディレクトリ除外）。
        let resolvedFromScan = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: true
        )
        #expect(resolvedFromScan == otherGgufURL.standardizedFileURL)

        // 5. allowDirectoryFallbackScan == false で既定ファイル未配置なら nil。
        let resolvedWithoutScan = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: false
        )
        #expect(resolvedWithoutScan == nil)

        // 6. 既定ファイル名が存在すればスキャンより優先される。
        try Data("dummy".utf8).write(to: defaultModelURL)
        let resolvedPreferred = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: true
        )
        #expect(resolvedPreferred == defaultModelURL.standardizedFileURL)
    }

    // MARK: - resolveZenzaiMode（機密遮断・文脈マッピング）

    @Test("機密入力欄では Zenzai が有効設定であっても必ず .off へ完全バイパスされる")
    func bypassesZenzaiCompletelyForSecureField() {
        let modelURL = URL(fileURLWithPath: "/tmp/dummy-zenz.gguf")
        let config = ZenzaiConfiguration(
            modelURL: modelURL,
            modelVersion: .v3,
            inferenceLimit: 3,
            enableRightSideContext: true,
            enableWindowTitleAsTopic: true
        )

        let secureContexts: [InputContext] = [
            .secure,
            InputContext(
                appName: "1Password",
                bundleIdentifier: "com.1password.1password",
                windowTitle: "ログイン - パスワード",
                precedingText: "秘密のパスワード前文",
                followingText: "秘密のパスワード後文",
                isSecureField: true,
                isHistoryFallback: false
            ),
        ]

        for context in secureContexts {
            let mode = AzooKeyConverter.resolveZenzaiMode(
                configuration: config,
                context: context,
                isBackendCompiled: true,
                isDisabledByRuntimeFailure: false,
                fileExistsValidator: { _ in true }
            )
            #expect(mode == .off, "機密入力欄では ZenzaiMode が .off であるべき")
        }
    }

    @Test("バックエンド未有効・失敗ラッチ・ファイル不在時は .off へフォールバックする")
    func fallsBackToOffWhenBackendOrModelUnavailable() {
        let modelURL = URL(fileURLWithPath: "/tmp/dummy-zenz.gguf")
        let config = ZenzaiConfiguration(modelURL: modelURL)
        let context = InputContext(precedingText: "テスト文脈")

        #expect(
            AzooKeyConverter.resolveZenzaiMode(
                configuration: nil,
                context: context,
                isBackendCompiled: true,
                isDisabledByRuntimeFailure: false,
                fileExistsValidator: { _ in true }
            ) == .off
        )
        #expect(
            AzooKeyConverter.resolveZenzaiMode(
                configuration: config,
                context: context,
                isBackendCompiled: false,
                isDisabledByRuntimeFailure: false,
                fileExistsValidator: { _ in true }
            ) == .off
        )
        #expect(
            AzooKeyConverter.resolveZenzaiMode(
                configuration: config,
                context: context,
                isBackendCompiled: true,
                isDisabledByRuntimeFailure: true,
                fileExistsValidator: { _ in true }
            ) == .off
        )
        #expect(
            AzooKeyConverter.resolveZenzaiMode(
                configuration: config,
                context: context,
                isBackendCompiled: true,
                isDisabledByRuntimeFailure: false,
                fileExistsValidator: { _ in false }
            ) == .off
        )
    }

    @Test("v3 / v2 の前後文脈・トピック・文字数トリミングが正確に ZenzaiMode へ変換される")
    func mapsInputContextIntoZenzaiModesCorrectly() {
        let modelURL = URL(fileURLWithPath: "/tmp/dummy-zenz.gguf").standardizedFileURL
        let longPreceding = String(repeating: "あ", count: 50) + "直前文脈"
        let longFollowing = "直後文脈" + String(repeating: "い", count: 50)
        let longTitle = "API仕様書レビュー会議メモ\n詳細資料について確認する長いタイトル"

        let context = InputContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: longTitle,
            precedingText: longPreceding,
            followingText: longFollowing,
            isSecureField: false,
            isHistoryFallback: false
        )

        // v3（デフォルト: 右文脈 OFF・ウィンドウタイトルを topic 注入）
        let v3DefaultConfig = ZenzaiConfiguration(modelURL: modelURL)
        let v3DefaultMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v3DefaultConfig,
            context: context,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        let expectedLeft = ContextTextExtractor.trimPreceding(longPreceding, maxLength: 40)
        let expectedTopic = ContextTextExtractor.trimWindowTitle(longTitle, maxLength: AzooKeyConverter.maxTopicLength)
        #expect(
            v3DefaultMode == .on(
                weight: modelURL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v3(
                    .init(
                        profile: nil,
                        topic: expectedTopic,
                        style: nil,
                        preference: nil,
                        leftSideContext: expectedLeft,
                        rightSideContext: nil,
                        maxLeftSideContextLength: 40,
                        maxRightSideContextLength: 40,
                        enableAlignmentSeparator: false
                    )
                )
            )
        )

        // v3（右文脈 ON・通常文脈 vs 履歴フォールバック時）
        let v3WithRightConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            enableRightSideContext: true,
            enableWindowTitleAsTopic: false
        )
        let expectedRight = ContextTextExtractor.trimFollowing(longFollowing, maxLength: 40)
        let v3RightMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v3WithRightConfig,
            context: context,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v3RightMode == .on(
                weight: modelURL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v3(
                    .init(
                        profile: nil,
                        topic: nil,
                        style: nil,
                        preference: nil,
                        leftSideContext: expectedLeft,
                        rightSideContext: expectedRight,
                        maxLeftSideContextLength: 40,
                        maxRightSideContextLength: 40,
                        enableAlignmentSeparator: false
                    )
                )
            )
        )

        let historyContext = InputContext(
            precedingText: "履歴テキスト",
            followingText: "本来無視されるべき右文脈",
            isSecureField: false,
            isHistoryFallback: true
        )
        let v3HistoryMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v3WithRightConfig,
            context: historyContext,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v3HistoryMode == .on(
                weight: modelURL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v3(
                    .init(
                        profile: nil,
                        topic: nil,
                        style: nil,
                        preference: nil,
                        leftSideContext: "履歴テキスト",
                        rightSideContext: nil,
                        maxLeftSideContextLength: 40,
                        maxRightSideContextLength: 40,
                        enableAlignmentSeparator: false
                    )
                )
            )
        )

        // v2（左文脈・プロフィールのみ）
        let v2Config = ZenzaiConfiguration(
            modelURL: modelURL,
            modelVersion: .v2,
            inferenceLimit: 2,
            maxLeftContextLength: 30,
            profile: "ソフトウェア開発者"
        )
        let v2Mode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v2Config,
            context: context,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v2Mode == .on(
                weight: modelURL,
                inferenceLimit: 2,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v2(
                    .init(
                        profile: "ソフトウェア開発者",
                        leftSideContext: ContextTextExtractor.trimPreceding(longPreceding, maxLength: 30),
                        maxLeftSideContextLength: 30
                    )
                )
            )
        )
    }

    // MARK: - 実変換器フォールバック・機密欄検証

    @Test("モデル未配置の ZenzaiConfiguration でもクラッシュせず通常変換と完全一致へフォールバックする")
    func fallsBackCleanlyWhenModelFileIsMissing() {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-zenz-\(UUID().uuidString).gguf")
        let zenzaiConverter = AzooKeyConverter(
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: missingURL)
        )

        let reading = "きょうはいいてんき"
        let context = InputContext(
            windowTitle: "メモ",
            precedingText: "おはようございます。"
        )
        let plainResult = Self.plainConverter.convert(reading: reading, context: context)
        let fallbackResult = zenzaiConverter.convert(reading: reading, context: context)

        #expect(!fallbackResult.isEmpty)
        #expect(fallbackResult == plainResult)
        #expect(zenzaiConverter.makeRequestOptions(for: context).zenzaiMode == .off)
    }

    @Test("破損したダミー GGUF ファイルを渡してもクラッシュせず通常変換と完全一致へフォールバックする")
    func fallsBackCleanlyWhenModelFileIsCorrupt() throws {
        let corruptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("corrupt-zenz-\(UUID().uuidString).gguf")
        try Data("NOT_A_VALID_GGUF_FILE".utf8).write(to: corruptURL)
        defer { try? FileManager.default.removeItem(at: corruptURL) }

        let zenzaiConverter = AzooKeyConverter(
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: corruptURL)
        )

        let reading = "しょうかい"
        let context = InputContext(precedingText: "顧客情報の確認として")
        let plainResult = Self.plainConverter.convert(reading: reading, context: .empty)
        let firstFallback = zenzaiConverter.convert(reading: reading, context: context)
        let secondFallback = zenzaiConverter.convert(reading: reading, context: context)

        #expect(!firstFallback.isEmpty)
        #expect(firstFallback == plainResult)
        #expect(secondFallback == plainResult)

        // Zenzai バックエンドがコンパイルされているビルドでは、初回ロード失敗後にフォールバック状態がラッチされる。
        if ZenzaiBackendAvailability.isCompiled {
            #expect(zenzaiConverter.isZenzaiDisabledForFallback)
            #expect(zenzaiConverter.makeRequestOptions(for: context).zenzaiMode == .off)
        }
    }

    @Test("機密入力欄では実変換器およびハイブリッド構成ともに通常変換と完全同一の候補を返す")
    func preservesExactPlainCandidatesForSecureContext() throws {
        let dummyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("secure-test-zenz-\(UUID().uuidString).gguf")
        try Data("dummy".utf8).write(to: dummyURL)
        defer { try? FileManager.default.removeItem(at: dummyURL) }

        let zenzaiConverter = AzooKeyConverter(
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: dummyURL)
        )
        let hybridConverter = ContextRerankingConverter(base: zenzaiConverter)

        #expect(zenzaiConverter.makeRequestOptions(for: .secure).zenzaiMode == .off)

        let reading = "しょうかい"
        let plain = Self.plainConverter.convert(reading: reading, context: .empty)
        let zenzaiSecure = zenzaiConverter.convert(reading: reading, context: .secure)
        let hybridSecure = hybridConverter.convert(reading: reading, context: .secure)

        #expect(zenzaiSecure == plain)
        #expect(hybridSecure == plain)

        // かな・英字混在セグメントでも機密入力欄では英字保持かつ通常変換と同一。
        let mixedSegments: [CompositionSegment] = [
            .kana("きょうは"),
            .alphanumeric("GitHub"),
            .kana("をひらく"),
        ]
        let plainMixed = Self.plainConverter.convert(segments: mixedSegments, context: .empty)
        let zenzaiMixedSecure = zenzaiConverter.convert(segments: mixedSegments, context: .secure)
        #expect(zenzaiMixedSecure == plainMixed)

        // 機密入力欄でも部分候補が混入せず全読み候補が維持される。
        let longReading = "あたらしいりふぁくたりんぐ"
        let plainLong = Self.plainConverter.convert(reading: longReading, context: .empty)
        let zenzaiLongSecure = zenzaiConverter.convert(reading: longReading, context: .secure)
        let hybridLongSecure = hybridConverter.convert(reading: longReading, context: .secure)
        #expect(zenzaiLongSecure == plainLong)
        #expect(hybridLongSecure == plainLong)
        #expect(hybridLongSecure.first?.text == "新しいリファクタリング")
        #expect(!hybridLongSecure.map(\.text).contains("新しい"))
    }

    @Test("破損 GGUF フォールバック時でも あたらしいりふぁくたりんぐ に部分候補が混入しない")
    func excludesPartialCandidatesAfterCorruptModelFallback() throws {
        let corruptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("corrupt-partial-check-\(UUID().uuidString).gguf")
        try Data("NOT_A_VALID_GGUF_FILE".utf8).write(to: corruptURL)
        defer { try? FileManager.default.removeItem(at: corruptURL) }

        let zenzaiConverter = AzooKeyConverter(
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: corruptURL)
        )
        let hybridConverter = ContextRerankingConverter(base: zenzaiConverter)

        let reading = "あたらしいりふぁくたりんぐ"
        let context = InputContext(
            windowTitle: "新しいメモ",
            precedingText: "新しい設計について確認する。"
        )
        let candidates = hybridConverter.convert(reading: reading, context: context)
        let texts = candidates.map(\.text)

        #expect(texts.first == "新しいリファクタリング")
        #expect(!texts.contains("新しい"))
        #expect(!texts.contains("新しいり"))
        #expect(texts.contains(reading))
    }

    @Test(
        "実 Zenzai および Hybrid 構成で文脈に先頭語が出現しても あたらしいりふぁくたりんぐ の後半が欠落しない",
        .enabled(if: ZenzaiBenchmarkTests.canRunRealZenzaiBenchmark)
    )
    func excludesPartialCandidatesWithRealZenzaiAndHybrid() throws {
        let modelURL = try #require(ZenzaiModelLocator.resolveModelURL())
        let config = ZenzaiConfiguration(modelURL: modelURL)
        let zenzaiConverter = AzooKeyConverter(preloadDictionary: true, zenzaiConfiguration: config)
        let hybridConverter = ContextRerankingConverter(base: zenzaiConverter)

        #expect(zenzaiConverter.warmUpZenzai() == true)
        #expect(!zenzaiConverter.isZenzaiDisabledForFallback)

        let reading = "あたらしいりふぁくたりんぐ"
        let contexts: [InputContext] = [
            .empty,
            InputContext(precedingText: "新しい機能の設計と実装を進める。"),
            InputContext(followingText: "について新しい方針を確認する。"),
            InputContext(windowTitle: "新しいメモ - テキストエディット"),
            InputContext(precedingText: "新しい", isHistoryFallback: true),
            InputContext(precedingText: "新しい設計でリファクタリングを行う。"),
            .secure,
        ]

        let forbiddenPartials = ["新しい", "新しいり", "あたらしい", "新し"]

        for context in contexts {
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let zenzaiCandidates = zenzaiConverter.convert(reading: reading, context: context)
            let zenzaiTexts = zenzaiCandidates.map(\.text)
            #expect(!zenzaiTexts.isEmpty)
            #expect(zenzaiTexts.contains(reading))
            for partial in forbiddenPartials {
                #expect(!zenzaiTexts.contains(partial), "実 Zenzai で部分候補「\(partial)」が混入してはいけない（候補: \(zenzaiTexts)）")
            }
            if let top = zenzaiTexts.first {
                #expect(
                    top.contains("リファクタリング") || top.contains("りふぁくたりんぐ"),
                    "実 Zenzai の第1候補で後半が欠落してはいけない（実測: \(top)）"
                )
            }

            zenzaiConverter.purgeZenzaiMemoizationCache()
            let hybridCandidates = hybridConverter.convert(reading: reading, context: context)
            let hybridTexts = hybridCandidates.map(\.text)
            #expect(!hybridTexts.isEmpty)
            #expect(hybridTexts.contains(reading))
            for partial in forbiddenPartials {
                #expect(!hybridTexts.contains(partial), "実 Hybrid で部分候補「\(partial)」が混入してはいけない（候補: \(hybridTexts)）")
            }
            if let top = hybridTexts.first {
                #expect(
                    top.contains("リファクタリング") || top.contains("りふぁくたりんぐ"),
                    "実 Hybrid の第1候補で後半が欠落してはいけない（実測: \(top)）"
                )
            }
        }
    }
}
