import Foundation
import SumiFujiStorage

/// 非同期プリウォーム・昇格変換器のライフサイクル状態。
public enum ConverterWarmupState: Equatable, Sendable {
    /// 初期状態（フォールバック変換器で稼働中・プリウォーム未開始）。
    case idle
    /// バックグラウンドで上位変換器をプリウォーム中（変換はフォールバック変換器で即応答）。
    case warmingUp
    /// 昇格完了（Hybrid などの上位変換器で稼働中）。
    case promoted
    /// モデル未配置・Trait 未有効・プリウォーム失敗によりフォールバック変換器で継続稼働。
    case fallbackOnly
}

/// バックグラウンドで上位変換器（Hybrid 等）をプリウォームし、
/// 完了前の変換リクエストは軽量なフォールバック変換器で即座に応答したうえで、
/// 完了後に自動で上位変換器へ切り替える変換コーディネータ。
/// - `AppKit` / `InputMethodKit` に非依存の純粋 Swift として設計し、単体テスト可能とする。
/// - 昇格完了後はフォールバック変換器への強参照を解放し、辞書メモリの二重常駐を防ぐ。
/// - 機密入力欄（`InputContext.isSecureField == true`）では全フェーズで `InputContext.secure` を渡す。
public final class WarmupPromotingConverter: ClauseAwareConverter, @unchecked Sendable {
    public typealias PromotedConverterFactory = @Sendable () -> (any ContextAwareConverter)?

    private enum ActiveBackend {
        case idle(fallback: any ContextAwareConverter)
        case warmingUp(fallback: any ContextAwareConverter)
        case promoted(hybrid: any ContextAwareConverter)
        case fallbackOnly(fallback: any ContextAwareConverter)

        var state: ConverterWarmupState {
            switch self {
            case .idle:
                return .idle
            case .warmingUp:
                return .warmingUp
            case .promoted:
                return .promoted
            case .fallbackOnly:
                return .fallbackOnly
            }
        }

        var converter: any ContextAwareConverter {
            switch self {
            case .idle(let fallback), .warmingUp(let fallback), .fallbackOnly(let fallback):
                return fallback
            case .promoted(let hybrid):
                return hybrid
            }
        }
    }

    private let lock = NSLock()
    private var backend: ActiveBackend
    private var promotedFactory: PromotedConverterFactory?
    private let warmupQueue: DispatchQueue

    /// 指定のフォールバック変換器とバックグラウンド昇格ファクトリから初期化する。
    /// - Parameters:
    ///   - fallbackConverter: プリウォーム完了前および失敗時に使用する軽量変換器。
    ///   - warmupQueue: プリウォームを実行する専用キュー（変換実行キューとは分離する）。
    ///   - promotedConverterFactory: 昇格先の変換器を構築・プリウォームするクロージャ。
    ///     `nil` を返した場合は失敗扱いとなり、フォールバック変換器へ固定される。
    public init(
        fallbackConverter: any ContextAwareConverter,
        warmupQueue: DispatchQueue = DispatchQueue(
            label: "io.github.koto-memo-labo.SumiFuji.IMECore.warmup",
            qos: .utility
        ),
        promotedConverterFactory: @escaping PromotedConverterFactory
    ) {
        self.backend = .idle(fallback: fallbackConverter)
        self.warmupQueue = warmupQueue
        self.promotedFactory = promotedConverterFactory
    }

    /// 現在のプリウォーム・昇格状態。
    public var state: ConverterWarmupState {
        lock.lock()
        defer { lock.unlock() }
        return backend.state
    }

    /// バックグラウンドでのプリウォームを開始する（冪等：2回目以降は重複実行しない）。
    /// - Parameter completion: プリウォーム完了（`.promoted` または `.fallbackOnly`）時に呼ばれる任意コールバック。
    ///   すでに完了済みの場合は現在の完了状態を通知する。
    public func startWarmup(
        completion: (@Sendable (ConverterWarmupState) -> Void)? = nil
    ) {
        let factoryToRun: PromotedConverterFactory?
        let immediateCompletedState: ConverterWarmupState?

        lock.lock()
        switch backend {
        case .idle(let fallback):
            backend = .warmingUp(fallback: fallback)
            factoryToRun = promotedFactory
            promotedFactory = nil
            immediateCompletedState = nil
        case .warmingUp:
            factoryToRun = nil
            immediateCompletedState = nil
        case .promoted:
            factoryToRun = nil
            immediateCompletedState = .promoted
        case .fallbackOnly:
            factoryToRun = nil
            immediateCompletedState = .fallbackOnly
        }
        lock.unlock()

        if let completedState = immediateCompletedState {
            completion?(completedState)
            return
        }

        guard let factoryToRun else {
            return
        }

        warmupQueue.async { [weak self] in
            let promoted = factoryToRun()
            guard let self else {
                return
            }

            let resolvedState: ConverterWarmupState
            var releasedFallback: (any ContextAwareConverter)?

            self.lock.lock()
            switch self.backend {
            case .warmingUp(let fallback):
                if let promoted {
                    // 昇格完了後はフォールバック変換器への強参照を解放し、辞書メモリの二重常駐を防ぐ。
                    releasedFallback = fallback
                    self.backend = .promoted(hybrid: promoted)
                    resolvedState = .promoted
                } else {
                    self.backend = .fallbackOnly(fallback: fallback)
                    resolvedState = .fallbackOnly
                }
            case .idle, .promoted, .fallbackOnly:
                resolvedState = self.backend.state
            }
            self.lock.unlock()

            // ロック解放後に古いフォールバック変換器を解放する。
            if releasedFallback != nil {
                releasedFallback = nil
            }

            completion?(resolvedState)
        }
    }

    /// 現在アクティブな変換器で同期変換を実行する。
    /// ロックは変換器参照の取り出しのみに使用するため、バックグラウンドのプリウォーム中であっても待機しない。
    public func convert(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> [ConversionCandidate] {
        lock.lock()
        let activeConverter = backend.converter
        lock.unlock()

        // 機密入力欄ではどのフェーズでも文脈本文を一切下流へ渡さない。
        let safeContext = context.isSecureField ? .secure : context
        return activeConverter.convert(segments: segments, context: safeContext)
    }

    /// 現在アクティブな変換器で初回一括変換＋文節分割を実行する。
    /// ロックは変換器参照の取り出しのみに使用するため、バックグラウンドのプリウォーム中であっても待機しない。
    public func convertWithClauses(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> InitialConversionResult {
        lock.lock()
        let activeConverter = backend.converter
        lock.unlock()

        let safeContext = context.isSecureField ? .secure : context
        return activeConverter.convertWithClausesFallback(segments: segments, context: safeContext)
    }

    /// 現在アクティブな変換器で注目文節の単一読みを再変換する。
    public func reconvertClause(
        reading: String,
        context: InputContext = .empty
    ) -> [ConversionCandidate] {
        guard !reading.isEmpty else {
            return []
        }
        lock.lock()
        let activeConverter = backend.converter
        lock.unlock()

        let safeContext = context.isSecureField ? .secure : context
        if let clauseAware = activeConverter as? any ClauseAwareConverter {
            return clauseAware.reconvertClause(reading: reading, context: safeContext)
        }
        return activeConverter.convert(segments: [.kana(reading)], context: safeContext)
    }

    /// 本番向けの標準 Hybrid 昇格変換器を生成する。
    /// - プリウォーム前・失敗時: `ContextRerankingConverter(base: AzooKeyConverter(preloadDictionary: ...))`
    /// - プリウォーム成功後: `ContextRerankingConverter(base: AzooKeyConverter(preloadDictionary: ..., zenzaiConfiguration: ...))`
    public static func makeDefaultHybrid(
        preloadDictionary: Bool = true,
        maxCandidateCount: Int = AzooKeyConverter.defaultMaxCandidateCount,
        clauseCandidateLimit: Int = AzooKeyConverter.defaultClauseCandidateLimit,
        rerankingConfiguration: ContextRerankingConfiguration = .default,
        clausePostProcessor: any ClausePostProcessor = AutoRerankingClausePostProcessor(),
        dynamicKatakanaConfiguration: DynamicKatakanaVocabularyConfiguration = .default,
        userDictionaryProvider: (any UserDictionaryProviding)? = nil,
        modelURLResolver: @escaping @Sendable () -> URL? = { ZenzaiModelLocator.resolveModelURL() },
        zenzaiConfigurationBuilder: @escaping @Sendable (URL) -> ZenzaiConfiguration = { ZenzaiConfiguration(modelURL: $0) },
        warmupQueue: DispatchQueue = DispatchQueue(
            label: "io.github.koto-memo-labo.SumiFuji.IMECore.zenzaiWarmup",
            qos: .utility
        )
    ) -> WarmupPromotingConverter {
        let fallbackBase = AzooKeyConverter(
            preloadDictionary: preloadDictionary,
            maxCandidateCount: maxCandidateCount,
            clauseCandidateLimit: clauseCandidateLimit,
            dynamicKatakanaConfiguration: dynamicKatakanaConfiguration,
            userDictionaryProvider: userDictionaryProvider
        )
        let fallbackConverter = ContextRerankingConverter(
            base: fallbackBase,
            configuration: rerankingConfiguration,
            clausePostProcessor: clausePostProcessor
        )

        return WarmupPromotingConverter(
            fallbackConverter: fallbackConverter,
            warmupQueue: warmupQueue
        ) {
            guard ZenzaiBackendAvailability.isCompiled,
                  let modelURL = modelURLResolver() else {
                return nil
            }
            let zenzaiConfig = zenzaiConfigurationBuilder(modelURL)
            let zenzaiBase = AzooKeyConverter(
                preloadDictionary: preloadDictionary,
                maxCandidateCount: maxCandidateCount,
                clauseCandidateLimit: clauseCandidateLimit,
                zenzaiConfiguration: zenzaiConfig,
                dynamicKatakanaConfiguration: dynamicKatakanaConfiguration,
                userDictionaryProvider: userDictionaryProvider
            )
            guard zenzaiBase.warmUpZenzai() else {
                return nil
            }
            return ContextRerankingConverter(
                base: zenzaiBase,
                configuration: rerankingConfiguration,
                clausePostProcessor: clausePostProcessor
            )
        }
    }
}
