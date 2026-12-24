import Foundation
import IMECore

/// IME アプリプロセス内で共有するランタイムサービス。
/// 変換エンジンは必ず `ContextAwareConverter` プロトコル越しに扱い、
/// 取得した文脈および確定履歴バッファは揮発性メモリ上のみで保持する（ディスク保存・ログ出力は行わない）。
final class RuntimeServices: @unchecked Sendable {
    static let shared = RuntimeServices()

    private let converterQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.KotoType.converter",
        qos: .userInteractive
    )
    private let historyLock = NSLock()
    private var historyBuffer = CommittedHistoryBuffer()
    private var converter: (any ContextAwareConverter)?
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

    /// `ContextCollector` で非同期に `InputContext` を収集し、`any ContextAwareConverter` へ渡して候補を生成する。
    /// メインスレッドをブロックしない。
    func convertWithContextAsync(
        segments: [CompositionSegment],
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        completion: @escaping @Sendable ([ConversionCandidate]) -> Void
    ) {
        contextCollector.collectAsync(
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput,
            historyFallbackProvider: { [self] in
                self.recentHistoryText()
            }
        ) { [self] assemblyResult in
            self.convertAsync(
                segments: segments,
                context: assemblyResult.context,
                completion: completion
            )
        }
    }

    /// 変換エンジンをバックグラウンドの専用シリアルキューで非同期実行し、完了結果を返す。
    func convertAsync(
        segments: [CompositionSegment],
        context: InputContext,
        completion: @escaping @Sendable ([ConversionCandidate]) -> Void
    ) {
        converterQueue.async { [self] in
            let activeConverter = self.resolveConverterOnQueue()
            let candidates = activeConverter.convert(segments: segments, context: context)
            completion(candidates)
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

    private func resolveConverterOnQueue() -> any ContextAwareConverter {
        if let existing = converter {
            return existing
        }
        // プリウォーム完了前の変換要求を待たせないよう軽量リランカー単体で即座に立ち上げ、
        // ローカルモデルが存在する場合は別キューで非同期に Hybrid（Zenzai）へ昇格する。
        let coordinator = WarmupPromotingConverter.makeDefaultHybrid(preloadDictionary: true)
        coordinator.startWarmup()
        let created: any ContextAwareConverter = coordinator
        converter = created
        return created
    }
}
