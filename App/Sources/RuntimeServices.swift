import Foundation
import IMECore

/// IME アプリプロセス内で共有するランタイムサービス。
/// 変換エンジンは必ず `ClauseAwareConverter`（`ContextAwareConverter`）プロトコル越しに扱い、
/// 取得した文脈および確定履歴バッファは揮発性メモリ上のみで保持する（ディスク保存・ログ出力は行わない）。
final class RuntimeServices: @unchecked Sendable {
    static let shared = RuntimeServices()

    private let converterQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.KotoType.converter",
        qos: .userInteractive
    )
    private let historyLock = NSLock()
    private var historyBuffer = CommittedHistoryBuffer()
    private var converter: (any ClauseAwareConverter)?
    private let contextCollector = ContextCollector.shared

    private init() {}

    /// 起動直後にバックグラウンドで変換エンジン・デフォルト辞書を事前初期化し、
    /// ローカルに GGUF モデルが存在する場合は別キューで Zenzai の非同期プリウォームを開始する。
    func preloadConverter() {
        converterQueue.async { [self] in
            _ = self.resolveConverterOnQueue()
        }
    }

    /// アクティブアプリの監視を開始し、Chromium 系アプリの初回遅延を抑える。
    func startContextMonitoring() {
        contextCollector.startMonitoringWorkspace()
    }

    /// `ContextCollector` で非同期に `InputContext` を収集し、
    /// `ClauseAwareConverter.convertWithClauses` で初回一括変換＋文節分割を実行する。
    /// メインスレッドをブロックせず、`isCancelled` が真となった古い世代の推論は実行開始時にスキップする。
    func convertWithClausesAsync(
        segments: [CompositionSegment],
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        completion: @escaping @Sendable (InitialConversionResult, InputContext) -> Void
    ) {
        let markedText: String? = isSecureEventInput ? nil : segments.joinedText
        contextCollector.collectAsync(
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput,
            markedText: markedText,
            historyFallbackProvider: { [self] in
                self.recentHistoryText()
            }
        ) { [self] assemblyResult in
            guard !isCancelled() else {
                return
            }
            let safeContext: InputContext = assemblyResult.context.isSecureField
                ? .secure
                : assemblyResult.context

            self.converterQueue.async { [self] in
                guard !isCancelled() else {
                    return
                }
                let activeConverter = self.resolveConverterOnQueue()
                let result = activeConverter.convertWithClauses(
                    segments: segments,
                    context: safeContext
                )
                guard !isCancelled() else {
                    return
                }
                completion(result, safeContext)
            }
        }
    }

    /// 保持済み `baseContext` を使い AX 再取得なしで注目文節を非同期再変換する。
    /// 機密入力欄では文脈合成を行わず常に `InputContext.secure` を渡す。
    func reconvertClauseAsync(
        reading: String,
        clauses: [ConversionClause],
        clauseIndex: Int,
        baseContext: InputContext,
        isCancelled: @escaping @Sendable () -> Bool,
        completion: @escaping @Sendable ([ConversionCandidate]) -> Void
    ) {
        converterQueue.async { [self] in
            guard !isCancelled() else {
                return
            }
            let composedContext: InputContext
            if baseContext.isSecureField {
                composedContext = .secure
            } else {
                composedContext = ClauseContextComposer.compose(
                    baseContext: baseContext,
                    clauses: clauses,
                    focusedIndex: clauseIndex
                )
            }
            let activeConverter = self.resolveConverterOnQueue()
            let candidates = activeConverter.reconvertClause(
                reading: reading,
                context: composedContext
            )
            guard !isCancelled() else {
                return
            }
            completion(candidates)
        }
    }

    /// 保持済み `baseContext` を使い AX 再取得なしで文節伸縮後の再変換・残余再分割を実行する。
    /// 機密入力欄では文脈合成を行わず常に `InputContext.secure` を渡す。
    func reconvertResizedClauseAsync(
        focusedReading: String,
        trailingKanaReading: String?,
        clausesSnapshot: [ConversionClause],
        clauseIndex: Int,
        baseContext: InputContext,
        isCancelled: @escaping @Sendable () -> Bool,
        completion: @escaping @Sendable (ResizedClauseConversionResult) -> Void
    ) {
        converterQueue.async { [self] in
            guard !isCancelled() else {
                return
            }
            let safeBaseContext: InputContext = baseContext.isSecureField ? .secure : baseContext
            let precedingSessionText: String
            let followingAfterTrailingText: String

            if safeBaseContext.isSecureField {
                precedingSessionText = ""
                followingAfterTrailingText = ""
            } else {
                if clauseIndex > 0, clauseIndex <= clausesSnapshot.count {
                    precedingSessionText = clausesSnapshot[..<clauseIndex].map(\.surface).joined()
                } else {
                    precedingSessionText = ""
                }
                // `ConversionSession` の伸縮処理は後続の連続かな文節群を単一の仮文節（clauseIndex + 1）へ畳み込むため、
                // 残余あり時は clauseIndex + 2 以降、残余なし時は clauseIndex + 1 以降が対象範囲外の文節列となる。
                let hasTrailingClause = (trailingKanaReading?.isEmpty == false)
                let followingStartIndex = hasTrailingClause ? (clauseIndex + 2) : (clauseIndex + 1)
                if followingStartIndex >= 0, followingStartIndex < clausesSnapshot.count {
                    followingAfterTrailingText = clausesSnapshot[followingStartIndex...].map(\.surface).joined()
                } else {
                    followingAfterTrailingText = ""
                }
            }

            let activeConverter = self.resolveConverterOnQueue()
            let result = activeConverter.reconvertResizedClause(
                focusedReading: focusedReading,
                trailingKanaReading: trailingKanaReading,
                baseContext: safeBaseContext,
                precedingSessionText: precedingSessionText,
                followingAfterTrailingText: followingAfterTrailingText
            )
            guard !isCancelled() else {
                return
            }
            completion(result)
        }
    }

    /// 確定文字列をメモリ上の履歴バッファへ記録する。
    /// `IsSecureEventInputEnabled()` が真のとき、およびフォーカス要素が `AXSecureTextField` のときは
    /// プライバシー保護のため記録を完全にスキップする。
    func recordCommittedText(
        _ text: String,
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool
    ) {
        guard !isSecureEventInput, !text.isEmpty else {
            return
        }

        contextCollector.checkSecureFieldForCommitAsync(
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput
        ) { [self] isSecureField in
            guard !isSecureField else {
                return
            }
            self.historyLock.lock()
            self.historyBuffer.append(text, isSecureField: false)
            self.historyLock.unlock()
        }
    }

    private func recentHistoryText() -> String? {
        historyLock.lock()
        let recentText = historyBuffer.recentText(maxLength: CommittedHistoryBuffer.defaultMaxCharacterCount)
        historyLock.unlock()
        return recentText.isEmpty ? nil : recentText
    }

    private func resolveConverterOnQueue() -> any ClauseAwareConverter {
        if let existing = converter {
            return existing
        }
        // プリウォーム完了前の変換要求を待たせないよう軽量リランカー単体で即座に立ち上げ、
        // ローカルモデルが存在する場合は別キューで非同期に Hybrid（Zenzai）へ昇格する。
        let coordinator = WarmupPromotingConverter.makeDefaultHybrid(preloadDictionary: true)
        coordinator.startWarmup()
        let created: any ClauseAwareConverter = coordinator
        converter = created
        return created
    }
}
