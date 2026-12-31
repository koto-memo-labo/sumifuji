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
        #expect(defaultConfig.enableWindowTitleAsTopic == false)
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

    @Test("supportsRightSideContext と enableRightSideContext の自動判定・安全弁・明示上書きが仕様どおりである")
    func determinesRightSideContextByModelNameAndExplicitOverride() {
        let supportedPaths = [
            "/tmp/zenz-v3.2-small-Q5_K_M.gguf",
            "/tmp/zenz-v3.2-small.gguf",
            "/tmp/zenz-v3.2-medium-Q4_K_M.gguf",
            "/tmp/zenz-v3.2.1-small.gguf",
            "/tmp/ZENZ-V3.2-SMALL.GGUF",
            "/tmp/zenz_v3.2_small.gguf",
            "/tmp/custom-zenz-v3.2-small.gguf",
            "/tmp/zenz-v3.20-zenz-v3.2-small.gguf",
        ]
        for path in supportedPaths {
            let url = URL(fileURLWithPath: path)
            #expect(
                ZenzaiConfiguration.supportsRightSideContext(for: url) == true,
                "v3.2 系ファイル名 \(path) は右文脈対応と判定されるべき"
            )
            #expect(ZenzaiConfiguration(modelURL: url).enableRightSideContext == true)
        }

        let unsupportedPaths = [
            "/tmp/zenz-v3.1-small.gguf",
            "/tmp/zenz-v3.1-small-Q5_K_M.gguf",
            "/tmp/zenz-v3.0-small.gguf",
            "/tmp/zenz-v3-small.gguf",
            "/tmp/zenz-v2-small.gguf",
            "/tmp/zenz-v2.5-small.gguf",
            "/tmp/zenz-v3.20-small.gguf",
            "/tmp/custom-v3.2.gguf",
            "/tmp/notzenz-v3.2.gguf",
            "/tmp/zenz-test.gguf",
            "/tmp/zenz-v3.2/zenz-v3.1-small.gguf",
        ]
        for path in unsupportedPaths {
            let url = URL(fileURLWithPath: path)
            #expect(
                ZenzaiConfiguration.supportsRightSideContext(for: url) == false,
                "非対応ファイル名 \(path) は安全弁として右文脈無効と判定されるべき"
            )
            #expect(ZenzaiConfiguration(modelURL: url).enableRightSideContext == false)
        }

        let v32URL = URL(fileURLWithPath: "/tmp/zenz-v3.2-small-Q5_K_M.gguf")
        let v31URL = URL(fileURLWithPath: "/tmp/zenz-v3.1-small.gguf")

        // 明示上書き（true / false）は .v3 で優先される。
        #expect(ZenzaiConfiguration(modelURL: v32URL, enableRightSideContext: false).enableRightSideContext == false)
        #expect(ZenzaiConfiguration(modelURL: v32URL, enableRightSideContext: true).enableRightSideContext == true)
        #expect(ZenzaiConfiguration(modelURL: v31URL, enableRightSideContext: true).enableRightSideContext == true)
        #expect(ZenzaiConfiguration(modelURL: v31URL, enableRightSideContext: false).enableRightSideContext == false)

        // .v2 世代では v3.2 名や明示 true を指定しても常に false に正規化される。
        #expect(
            ZenzaiConfiguration(
                modelURL: v32URL,
                modelVersion: .v2,
                enableRightSideContext: true
            ).enableRightSideContext == false
        )
    }

    // MARK: - ZenzaiModelLocator

    @Test("ZenzaiModelLocator が環境変数・v3.2優先・v3.1フォールバック・任意スキャンを安全に解決する")
    func resolvesLocalModelPathsSafely() throws {
        #expect(ZenzaiModelLocator.defaultModelFileName == "zenz-v3.2-small-Q5_K_M.gguf")
        #expect(ZenzaiModelLocator.fallbackModelFileName == "zenz-v3.1-small.gguf")
        #expect(
            ZenzaiModelLocator.preferredModelFileNames == [
                "zenz-v3.2-small-Q5_K_M.gguf",
                "zenz-v3.1-small.gguf",
            ]
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sumifuji-zenzai-locator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let envModelURL = tempRoot.appendingPathComponent("custom.gguf")
        let v32ModelURL = tempRoot.appendingPathComponent(ZenzaiModelLocator.defaultModelFileName)
        let v31ModelURL = tempRoot.appendingPathComponent(ZenzaiModelLocator.fallbackModelFileName)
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

        // 4. 環境変数未設定で v3.2 / v3.1 とも未配置時は .gguf スキャンで通常ファイルを選ぶ（ディレクトリ除外）。
        let resolvedFromScan = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: true
        )
        #expect(resolvedFromScan == otherGgufURL.standardizedFileURL)

        // 5. allowDirectoryFallbackScan == false で既定モデル未配置なら nil。
        let resolvedWithoutScan = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: false
        )
        #expect(resolvedWithoutScan == nil)

        // 6. v3.2 未配置かつ v3.1 配置時は名前順先頭の a-other.gguf より v3.1 が優先される。
        try Data("dummy".utf8).write(to: v31ModelURL)
        let resolvedV31Fallback = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: true
        )
        #expect(resolvedV31Fallback == v31ModelURL.standardizedFileURL)
        let resolvedV31WithoutScan = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: false
        )
        #expect(resolvedV31WithoutScan == v31ModelURL.standardizedFileURL)

        // 7. v3.2 と v3.1 が共存する場合は新既定 v3.2 が最優先で選ばれる。
        try Data("dummy".utf8).write(to: v32ModelURL)
        let resolvedPreferred = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: true
        )
        #expect(resolvedPreferred == v32ModelURL.standardizedFileURL)

        // 8. 単一 defaultFileName 指定の後方互換オーバーロードも正しく動作する。
        let resolvedCustomDefault = ZenzaiModelLocator.resolveModelURL(
            environment: [:],
            defaultFileName: "custom.gguf",
            modelsDirectoryURL: tempRoot,
            allowDirectoryFallbackScan: false
        )
        #expect(resolvedCustomDefault == envModelURL.standardizedFileURL)
    }

    // MARK: - resolveZenzaiMode（機密遮断・文脈マッピング）

    @Test("機密入力欄では Zenzai が有効設定であっても必ず .off へ完全バイパスされる")
    func bypassesZenzaiCompletelyForSecureField() {
        let modelURL = URL(fileURLWithPath: "/tmp/dummy-zenz.gguf")
        let explicitConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            modelVersion: .v3,
            inferenceLimit: 3,
            enableRightSideContext: true,
            enableWindowTitleAsTopic: true
        )
        let v32AutoConfig = ZenzaiConfiguration(
            modelURL: URL(fileURLWithPath: "/tmp/zenz-v3.2-small-Q5_K_M.gguf")
        )
        #expect(v32AutoConfig.enableRightSideContext == true)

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

        for config in [explicitConfig, v32AutoConfig] {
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

        // v3（デフォルト: 右文脈 OFF・ウィンドウタイトル topic 注入 OFF）
        let v3DefaultConfig = ZenzaiConfiguration(modelURL: modelURL)
        let v3DefaultMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v3DefaultConfig,
            context: context,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        let expectedLeft = ContextTextExtractor.trimPreceding(
            longPreceding,
            maxLength: 40,
            alignToSentenceBoundary: true
        )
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
                        topic: nil,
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

        // v3（明示的に enableWindowTitleAsTopic: true を指定したときのみ topic へ注入）
        let v3ExplicitTopicConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            enableWindowTitleAsTopic: true
        )
        let v3ExplicitTopicMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v3ExplicitTopicConfig,
            context: context,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v3ExplicitTopicMode == .on(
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

        // v3.2 既定（自動右文脈 ON・topic 既定 OFF・履歴フォールバック時は右文脈無効）
        let v32URL = URL(fileURLWithPath: "/tmp/zenz-v3.2-small-Q5_K_M.gguf").standardizedFileURL
        let v32AutoConfig = ZenzaiConfiguration(modelURL: v32URL)
        let v32AutoMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v32AutoConfig,
            context: context,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v32AutoMode == .on(
                weight: v32URL,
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

        let v32HistoryMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v32AutoConfig,
            context: historyContext,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v32HistoryMode == .on(
                weight: v32URL,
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

        // v3.1 既定（安全弁により右文脈 OFF・topic 既定 OFF）
        let v31URL = URL(fileURLWithPath: "/tmp/zenz-v3.1-small.gguf").standardizedFileURL
        let v31AutoConfig = ZenzaiConfiguration(modelURL: v31URL)
        let v31AutoMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v31AutoConfig,
            context: context,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v31AutoMode == .on(
                weight: v31URL,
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
                        leftSideContext: ContextTextExtractor.trimPreceding(
                            longPreceding,
                            maxLength: 30,
                            alignToSentenceBoundary: true
                        ),
                        maxLeftSideContextLength: 30
                    )
                )
            )
        )

        // 40 文字超の複数文前文では v3 / v2 ともに文境界トリミング済み leftSideContext が渡る
        let multiSentencePreceding = "駅前へ出てみると、観光客を目当てにした案内所がずらりと並んでいる。焼きたてパンの香りに心が動くが、そのまま通り過ぎる。"
        let expectedBoundaryLeft = "焼きたてパンの香りに心が動くが、そのまま通り過ぎる。"
        let multiContext = InputContext(
            windowTitle: "無関係なメタタイトル",
            precedingText: multiSentencePreceding
        )
        let v3BoundaryMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v32AutoConfig,
            context: multiContext,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v3BoundaryMode == .on(
                weight: v32URL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v3(
                    .init(
                        profile: nil,
                        topic: nil,
                        style: nil,
                        preference: nil,
                        leftSideContext: expectedBoundaryLeft,
                        rightSideContext: nil,
                        maxLeftSideContextLength: 40,
                        maxRightSideContextLength: 40,
                        enableAlignmentSeparator: false
                    )
                )
            )
        )
        let v2BoundaryConfig = ZenzaiConfiguration(
            modelURL: modelURL,
            modelVersion: .v2,
            maxLeftContextLength: 40
        )
        let v2BoundaryMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v2BoundaryConfig,
            context: multiContext,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v2BoundaryMode == .on(
                weight: modelURL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v2(
                    .init(
                        profile: nil,
                        leftSideContext: expectedBoundaryLeft,
                        maxLeftSideContextLength: 40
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

    @Test(
        "実 Zenzai ON 時の reconvertClause および単文節初回変換で 1 位を維持しつつ軽量辞書候補が重複排除補完される",
        .enabled(if: ZenzaiBenchmarkTests.canRunRealZenzaiBenchmark)
    )
    func supplementsDictionaryCandidatesOnRealZenzaiReconvertAndSingleClause() throws {
        let modelURL = try #require(ZenzaiModelLocator.resolveModelURL())
        let config = ZenzaiConfiguration(modelURL: modelURL)
        #expect(config.requestRichCandidates == false)

        let zenzaiConverter = AzooKeyConverter(preloadDictionary: true, zenzaiConfiguration: config)
        let hybridConverter = ContextRerankingConverter(base: zenzaiConverter)

        #expect(zenzaiConverter.warmUpZenzai() == true)
        #expect(!zenzaiConverter.isZenzaiDisabledForFallback)

        let reading = "こうせいを"
        let context = InputContext(precedingText: "編集者が出版前の原稿の誤字脱字を丁寧に確認して")

        zenzaiConverter.purgeZenzaiMemoizationCache()
        let rawConvert = zenzaiConverter.convert(reading: reading, context: context)
        let zenzaiTop1 = try #require(rawConvert.first?.text)

        zenzaiConverter.purgeZenzaiMemoizationCache()
        let reconverted = zenzaiConverter.reconvertClause(reading: reading, context: context)
        let reconvertedTexts = reconverted.map(\.text)
        #expect(reconvertedTexts.first == zenzaiTop1)
        #expect(reconvertedTexts.count > rawConvert.count)
        #expect(reconvertedTexts.contains(reading))
        #expect(Set(reconvertedTexts).count == reconvertedTexts.count)

        // ContextRerankingConverter 経由でも reconvertClause の辞書補完が効くこと
        zenzaiConverter.purgeZenzaiMemoizationCache()
        let hybridReconverted = hybridConverter.reconvertClause(reading: reading, context: .empty)
        #expect(hybridReconverted.count > rawConvert.count)
        #expect(Set(hybridReconverted.map(\.text)).count == hybridReconverted.count)

        // 単文節初回変換（clauses.count == 1, .loaded）でも 1 位を維持しつつ候補補完されること
        zenzaiConverter.purgeZenzaiMemoizationCache()
        let singleInitial = hybridConverter.convertWithClauses(segments: [.kana(reading)], context: context)
        #expect(singleInitial.clauses.count == 1)
        #expect(singleInitial.clauses[0].candidatesState == .loaded)
        #expect(singleInitial.clauses[0].originalSurface == zenzaiTop1)
        #expect(singleInitial.clauses[0].candidates.first?.text == zenzaiTop1)
        #expect(singleInitial.clauses[0].candidates.count > rawConvert.count)
        #expect(Set(singleInitial.clauses[0].candidates.map(\.text)).count == singleInitial.clauses[0].candidates.count)

        // 機密入力欄では Zenzai をバイパスして通常辞書変換と完全一致すること
        let plainReconvert = Self.plainConverter.reconvertClause(reading: reading, context: .empty)
        let secureReconvert = zenzaiConverter.reconvertClause(reading: reading, context: .secure)
        #expect(secureReconvert == plainReconvert)

        // 実 Zenzai ON での未登録カタカナ語 1 文節結合と自然な 2 語分割維持を確認
        for singleKatakanaReading in [
            "おーけすとれーたーには",
            "とーくないざーには",
            "でぃすぱっちゃーには",
            "こんばにおん",
        ] {
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let res = zenzaiConverter.convertWithClauses(segments: [.kana(singleKatakanaReading)], context: .empty)
            #expect(
                res.clauses.count == 1,
                "reading=\(singleKatakanaReading) actual=\(res.clauses.map(\.surface))"
            )
            #expect(res.clauses.map(\.reading).joined() == singleKatakanaReading)
        }

        zenzaiConverter.purgeZenzaiMemoizationCache()
        let twoWord = zenzaiConverter.convertWithClauses(
            segments: [.kana("ですくとっぷこんぱにおんには")],
            context: .empty
        )
        #expect(
            twoWord.clauses.map(\.reading) == ["ですくとっぷ", "こんぱにおんには"],
            "actual=\(twoWord.clauses.map(\.surface))"
        )
    }

    @Test(
        "実 Zenzai ON 時の単文節初回変換および reconvertClause で同音異義語（史記・嚆矢・市井）が欠落せず 1 位も維持される",
        .enabled(if: ZenzaiBenchmarkTests.canRunRealZenzaiBenchmark)
    )
    func surfacesLiteraryHomophonesUnderRealZenzaiWithoutDegradingTopOne() throws {
        let modelURL = try #require(ZenzaiModelLocator.resolveModelURL())
        let config = ZenzaiConfiguration(modelURL: modelURL)
        let zenzaiConverter = AzooKeyConverter(preloadDictionary: true, zenzaiConfiguration: config)
        let hybridConverter = ContextRerankingConverter(
            base: zenzaiConverter,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        #expect(zenzaiConverter.warmUpZenzai() == true)
        #expect(!zenzaiConverter.isZenzaiDisabledForFallback)

        let cases: [(reading: String, expectedWord: String, requireFirstPage: Bool)] = [
            ("しき", "史記", true),
            ("こうし", "嚆矢", false),
            ("しせい", "市井", false),
        ]

        for item in cases {
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let rawTop1 = try #require(
                zenzaiConverter.convert(reading: item.reading, context: .empty).first?.text
            )

            // 1. AzooKeyConverter 単体の単文節初回変換
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let zenzaiInitial = zenzaiConverter.convertWithClauses(segments: [.kana(item.reading)], context: .empty)
            #expect(zenzaiInitial.clauses.count == 1)
            #expect(zenzaiInitial.clauses.map(\.reading).joined() == item.reading)
            let zenzaiInitialTexts = zenzaiInitial.clauses[0].candidates.map(\.text)
            #expect(zenzaiInitialTexts.first == rawTop1)
            #expect(
                zenzaiInitialTexts.contains(item.expectedWord),
                "Zenzai convertWithClauses(\(item.reading)) に「\(item.expectedWord)」が含まれるべき（候補: \(zenzaiInitialTexts.prefix(15))）"
            )
            #expect(Set(zenzaiInitialTexts).count == zenzaiInitialTexts.count)
            if item.requireFirstPage, let rank = zenzaiInitialTexts.firstIndex(of: item.expectedWord) {
                #expect(rank < 9, "「\(item.expectedWord)」は 1 ページ目以内にあるべき（実測: \(rank + 1) 位）")
            }

            // 2. Hybrid（ContextRerankingConverter 経由）の単文節初回変換および reconvertClause
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let hybridInitial = hybridConverter.convertWithClauses(segments: [.kana(item.reading)], context: .empty)
            #expect(hybridInitial.clauses.count == 1)
            let hybridInitialTexts = hybridInitial.clauses[0].candidates.map(\.text)
            #expect(hybridInitialTexts.first == rawTop1)
            #expect(hybridInitialTexts.contains(item.expectedWord))
            #expect(Set(hybridInitialTexts).count == hybridInitialTexts.count)
            if item.requireFirstPage, let rank = hybridInitialTexts.firstIndex(of: item.expectedWord) {
                #expect(rank < 9, "Hybrid 初回変換で「\(item.expectedWord)」は 1 ページ目以内にあるべき（実測: \(rank + 1) 位）")
            }

            zenzaiConverter.purgeZenzaiMemoizationCache()
            let hybridReconvert = hybridConverter.reconvertClause(reading: item.reading, context: .empty)
            let hybridReconvertTexts = hybridReconvert.map(\.text)
            #expect(hybridReconvertTexts.first == rawTop1)
            #expect(hybridReconvertTexts.contains(item.expectedWord))
            #expect(Set(hybridReconvertTexts).count == hybridReconvertTexts.count)
            if item.requireFirstPage, let rank = hybridReconvertTexts.firstIndex(of: item.expectedWord) {
                #expect(rank < 9, "Hybrid 再変換で「\(item.expectedWord)」は 1 ページ目以内にあるべき（実測: \(rank + 1) 位）")
            }

            // 3. 機密入力欄は Plain と完全一致
            let plainReconvert = Self.plainConverter.reconvertClause(reading: item.reading, context: .empty)
            let secureReconvert = hybridConverter.reconvertClause(reading: item.reading, context: .secure)
            #expect(secureReconvert == plainReconvert)
        }
    }
}
