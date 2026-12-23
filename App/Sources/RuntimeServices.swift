import Foundation
import IMECore

/// IME アプリプロセス内で共有するランタイムサービス。
/// 変換エンジンは必ず `ContextAwareConverter` プロトコル越しに扱い、
/// 確定履歴バッファは揮発性メモリ上のみで保持する（ディスク保存・ログ出力は行わない）。
final class RuntimeServices: @unchecked Sendable {
    static let shared = RuntimeServices()

    private let converterQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.KotoType.converter",
        qos: .userInteractive
    )
    private let historyLock = NSLock()
    private var historyBuffer = CommittedHistoryBuffer()
    private var converter: (any ContextAwareConverter)?

    private init() {}

    /// 起動直後にバックグラウンドで変換エンジンとデフォルト辞書を事前初期化する。
    func preloadConverter() {
        converterQueue.async { [self] in
            _ = self.resolveConverterOnQueue()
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

    /// 現在のセキュリティ状態に応じた `InputContext` を組み立てる。
    /// `isSecureField` が真のときは確定履歴を一切参照せず `InputContext.secure` を返す。
    func makeInputContext(isSecureField: Bool) -> InputContext {
        if isSecureField {
            return .secure
        }

        historyLock.lock()
        let recentText = historyBuffer.recentText(maxLength: CommittedHistoryBuffer.defaultMaxCharacterCount)
        historyLock.unlock()

        return InputContext(
            precedingText: recentText.isEmpty ? nil : recentText,
            isSecureField: false
        )
    }

    /// 確定文字列をメモリ上の履歴バッファへ記録する。
    /// `isSecureField` が真のときはプライバシー保護のため完全にスキップする。
    func recordCommittedText(_ text: String, isSecureField: Bool) {
        guard !isSecureField, !text.isEmpty else {
            return
        }
        historyLock.lock()
        historyBuffer.append(text, isSecureField: false)
        historyLock.unlock()
    }

    private func resolveConverterOnQueue() -> any ContextAwareConverter {
        if let existing = converter {
            return existing
        }
        let created: any ContextAwareConverter = AzooKeyConverter(preloadDictionary: true)
        converter = created
        return created
    }
}
