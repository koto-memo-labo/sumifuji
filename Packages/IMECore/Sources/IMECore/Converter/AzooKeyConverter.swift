import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// `AzooKeyKanaKanjiConverter`（デフォルト辞書付き）をラップする変換アダプタ。
/// オプションで `ZenzaiConfiguration` を注入でき、モデル未配置や読み込み失敗時は通常の辞書変換へ安全にフォールバックする。
/// 機密入力欄（`InputContext.isSecureField == true`）では Zenzai を完全にバイパスし、文脈を一切渡さない。
public final class AzooKeyConverter: ContextAwareConverter, @unchecked Sendable {
    /// Zenzai 用トピック文字列の最大文字数（`ZenzPromptBuilder` の上限 25 文字と整合）。
    internal static let maxTopicLength = 25

    /// コンパイル時に Zenzai バックエンド（`Zenzai` / `ZenzaiCPU` Trait）が有効化されているか。
    public static var isZenzaiBackendCompiled: Bool {
        ZenzaiBackendAvailability.isCompiled
    }

    private let converter: KanaKanjiConverter
    private let baseOptions: ConvertRequestOptions
    private let zenzaiConfiguration: ZenzaiConfiguration?
    private let maxCandidateCount: Int
    private let lock = NSLock()
    private var isZenzaiDisabledByRuntimeFailure = false

    public init(
        preloadDictionary: Bool = false,
        maxCandidateCount: Int = 10,
        zenzaiConfiguration: ZenzaiConfiguration? = nil
    ) {
        let clampedCount = max(1, maxCandidateCount)
        self.maxCandidateCount = clampedCount
        self.zenzaiConfiguration = zenzaiConfiguration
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
            metadata: .init(versionString: "KotoType")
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

        // かな区間のみの場合は全体を一括変換する。
        if !hasAlphanumericSegment {
            let texts = convertKanaTexts(fullReading, context: context)
            return buildCandidateList(from: texts, fallbackReading: fullReading)
        }

        // かな・英字混在の場合は英字区間を固定保持し、かな区間ごとに分割変換して合成する。
        return convertMixedSegments(normalized, fullReading: fullReading, context: context)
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
            maxLength: configuration.maxLeftContextLength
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
            if configuration.enableRightSideContext && !context.isHistoryFallback {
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
            isHistoryFallback: baseContext.isHistoryFallback
        )
    }

    private func convertKanaTexts(_ reading: String, context: InputContext) -> [String] {
        guard !reading.isEmpty else {
            return []
        }

        lock.lock()
        defer { lock.unlock() }

        let requestOptions = buildRequestOptions(
            for: context,
            isDisabledByRuntimeFailure: isZenzaiDisabledByRuntimeFailure
        )
        let requestedZenzai = (requestOptions.zenzaiMode != .off)

        var result = executeConversionLocked(reading: reading, options: requestOptions)

        // 破損モデル等で Zenzai ロードに失敗した場合は通常変換へ完全フォールバックする。
        // AzooKeyKanaKanjiConverter の `processResult` は `zenzaiMode.enabled == true` のまま
        // だと先頭5件のソートを省略するため、`.off` で再変換して通常候補順を保証する。
        if requestedZenzai,
           let configuredURL = zenzaiConfiguration?.modelURL,
           converter.zenzStatus != "load \(configuredURL.absoluteString)" {
            isZenzaiDisabledByRuntimeFailure = true
            result = executeConversionLocked(reading: reading, options: baseOptions)
        }

        var texts: [String] = []
        var seen = Set<String>()
        for candidate in result.mainResults {
            let text = candidate.text
            guard !text.isEmpty, seen.insert(text).inserted else {
                continue
            }
            texts.append(text)
            if texts.count >= maxCandidateCount {
                break
            }
        }

        if texts.isEmpty {
            return [reading]
        }
        return texts
    }

    private func executeConversionLocked(
        reading: String,
        options: ConvertRequestOptions
    ) -> ConversionResult {
        converter.stopComposition()
        var composingText = ComposingText()
        composingText.insertAtCursorPosition(reading, inputStyle: .direct)
        let result = converter.requestCandidates(composingText, options: options)
        converter.stopComposition()
        return result
    }

    private func buildCandidateList(
        from texts: [String],
        fallbackReading: String
    ) -> [ConversionCandidate] {
        var candidates: [ConversionCandidate] = []
        var seen = Set<String>()

        for text in texts {
            guard !text.isEmpty, seen.insert(text).inserted else {
                continue
            }
            candidates.append(ConversionCandidate(text: text, reading: fallbackReading))
            if candidates.count >= maxCandidateCount {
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
