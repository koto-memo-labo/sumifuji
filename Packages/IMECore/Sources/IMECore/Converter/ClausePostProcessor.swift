import Foundation

/// 軽量辞書（Zenzai オフ）で単文節の同音候補を補完するための最小プロトコル。
/// 将来の Step 3-3（自動リランク補正フック）から利用する。
public protocol ClauseDictionaryLookup: Sendable {
    /// 指定したかな読みに対して、Zenzai を使用せず軽量辞書のみで同音候補を取得する。
    func lookupDictionaryCandidates(reading: String, maxCount: Int) -> [ConversionCandidate]
}

/// 文節後処理フックへ渡すコンテキスト。
public struct ClausePostProcessingContext: Sendable {
    /// 変換時の入力文脈（呼び出し側で機密入力欄を除外済み）。
    public let inputContext: InputContext
    /// 未確定文字列全体の読み。
    public let fullReading: String
    /// 各文節の同音候補を軽量辞書（Zenzai オフ）で補完するためのルックアップ窓口。
    public let dictionaryLookup: (any ClauseDictionaryLookup)?

    public init(
        inputContext: InputContext,
        fullReading: String,
        dictionaryLookup: (any ClauseDictionaryLookup)?
    ) {
        self.inputContext = inputContext
        self.fullReading = fullReading
        self.dictionaryLookup = dictionaryLookup
    }
}

/// 初回一括変換→文節分割の直後にオプトインで差し込める文節後処理フック。
/// Step 3-1 時点ではデフォルト実装 `NoOpClausePostProcessor` を使用し、
/// Step 3-3 で「軽量辞書同音候補補完 → リランカー高確度一致のみ 1 位差し替え（元の Zenzai 1 位を第 2 候補保持）」を差し込む。
public protocol ClausePostProcessor: Sendable {
    func process(
        clauses: [ConversionClause],
        context: ClausePostProcessingContext
    ) -> [ConversionClause]
}

/// Step 3-1 既定の No-op 文節後処理フック。
public struct NoOpClausePostProcessor: ClausePostProcessor, Equatable, Hashable {
    public init() {}

    public func process(
        clauses: [ConversionClause],
        context: ClausePostProcessingContext
    ) -> [ConversionClause] {
        clauses
    }
}

/// 文節後処理フックを安全に実行する内部ランナー。
/// - 機密入力欄（`inputContext.isSecureField == true`）ではフック呼び出し自体を完全にバイパスする。
/// - 後処理結果が空、または全読みの連結が不変条件に違反した場合は元の文節列へ安全フォールバックする。
internal enum ClausePostProcessorRunner {
    static func apply(
        processor: any ClausePostProcessor,
        clauses: [ConversionClause],
        inputContext: InputContext,
        fullReading: String,
        dictionaryLookup: (any ClauseDictionaryLookup)?
    ) -> [ConversionClause] {
        guard !inputContext.isSecureField, !clauses.isEmpty else {
            return clauses
        }
        if processor is NoOpClausePostProcessor {
            return clauses
        }

        let processingContext = ClausePostProcessingContext(
            inputContext: inputContext,
            fullReading: fullReading,
            dictionaryLookup: dictionaryLookup
        )
        let processed = processor.process(clauses: clauses, context: processingContext)
        guard !processed.isEmpty,
              processed.map(\.reading).joined() == clauses.map(\.reading).joined() else {
            return clauses
        }
        return processed
    }
}
