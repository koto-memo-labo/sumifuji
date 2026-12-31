import Foundation

/// 初回一括変換の結果（文節分割済み列＋全文候補リスト）。
public struct InitialConversionResult: Equatable, Sendable {
    /// 文節分割された変換結果。
    public let clauses: [ConversionClause]
    /// 全文候補リスト（単一文節時の候補表示や後方互換用途）。
    public let fullCandidates: [ConversionCandidate]

    public init(
        clauses: [ConversionClause],
        fullCandidates: [ConversionCandidate]
    ) {
        self.clauses = clauses
        self.fullCandidates = fullCandidates
    }
}

/// 文節伸縮（`Shift + ←` / `Shift + →`）後の再変換および残余読み再分割の結果。
public struct ResizedClauseConversionResult: Equatable, Sendable {
    /// 伸縮後の注目文節に対する候補リスト。
    public let focusedCandidates: [ConversionCandidate]
    /// 注目文節の後ろに続く残余かな塊を再変換・再分割した文節列（残余なしなら空配列）。
    public let trailingClauses: [ConversionClause]

    public init(
        focusedCandidates: [ConversionCandidate],
        trailingClauses: [ConversionClause]
    ) {
        self.focusedCandidates = focusedCandidates
        self.trailingClauses = trailingClauses
    }
}

/// 変換エンジンの境界となるプロトコル。
/// コントローラ層は外部変換エンジンを直接呼ばず、必ずこのプロトコルを経由する。
public protocol ContextAwareConverter: Sendable {
    /// 未確定セグメント列と入力文脈から変換候補リストを生成する。
    func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate]
}

/// 初回一括変換＋文節分割および注目文節の再変換に対応する拡張プロトコル。
public protocol ClauseAwareConverter: ContextAwareConverter {
    /// 初回一括変換を実行し、文節分割済み結果（＋オプトイン後処理適用済み）を返す。
    func convertWithClauses(
        segments: [CompositionSegment],
        context: InputContext
    ) -> InitialConversionResult

    /// 注目文節の単一かな読みを合成済み文脈で再変換する。
    func reconvertClause(
        reading: String,
        context: InputContext
    ) -> [ConversionCandidate]

    /// 文節伸縮後の注目文節再変換と、直後の残余かな塊の再分割をまとめて実行する。
    func reconvertResizedClause(
        focusedReading: String,
        trailingKanaReading: String?,
        baseContext: InputContext,
        precedingSessionText: String,
        followingAfterTrailingText: String
    ) -> ResizedClauseConversionResult
}

public extension ContextAwareConverter {
    /// 単一のかな読み文字列から変換候補リストを生成する便宜メソッド。
    func convert(reading: String, context: InputContext = .empty) -> [ConversionCandidate] {
        guard !reading.isEmpty else {
            return []
        }
        return convert(segments: [.kana(reading)], context: context)
    }

    /// `ClauseAwareConverter` 非準拠の変換器（単体テスト用スタブ等）でも安全に初回文節結果へ変換する既定実装。
    func convertWithClausesFallback(
        segments: [CompositionSegment],
        context: InputContext = .empty
    ) -> InitialConversionResult {
        if let clauseAware = self as? any ClauseAwareConverter {
            return clauseAware.convertWithClauses(segments: segments, context: context)
        }
        let fullReading = segments.joinedText
        guard !fullReading.isEmpty else {
            return InitialConversionResult(clauses: [], fullCandidates: [])
        }
        let safeContext = context.isSecureField ? .secure : context
        let candidates = convert(segments: segments, context: safeContext)
        let primaryText = candidates.first?.text ?? fullReading
        let clause = ConversionClause(
            reading: fullReading,
            originalSurface: primaryText,
            kind: segments.allSatisfy { if case .alphanumeric = $0 { return true } else { return false } }
                ? .alphanumeric
                : .kana,
            candidates: candidates.isEmpty
                ? [ConversionCandidate(text: fullReading, reading: fullReading)]
                : candidates,
            selectedIndex: 0,
            candidatesState: .loaded
        )
        return InitialConversionResult(clauses: [clause], fullCandidates: candidates)
    }
}

public extension ClauseAwareConverter {
    func reconvertClause(
        reading: String,
        context: InputContext
    ) -> [ConversionCandidate] {
        guard !reading.isEmpty else {
            return []
        }
        let safeContext = context.isSecureField ? .secure : context
        return convert(segments: [.kana(reading)], context: safeContext)
    }

    func reconvertResizedClause(
        focusedReading: String,
        trailingKanaReading: String?,
        baseContext: InputContext,
        precedingSessionText: String,
        followingAfterTrailingText: String
    ) -> ResizedClauseConversionResult {
        guard !focusedReading.isEmpty else {
            return ResizedClauseConversionResult(focusedCandidates: [], trailingClauses: [])
        }

        let focusedContext: InputContext
        if baseContext.isSecureField {
            focusedContext = .secure
        } else {
            let followingForFocused = (trailingKanaReading ?? "") + followingAfterTrailingText
            focusedContext = ClauseContextComposer.compose(
                baseContext: baseContext,
                precedingSessionText: precedingSessionText,
                followingSessionText: followingForFocused
            )
        }

        let focusedCandidates = reconvertClause(reading: focusedReading, context: focusedContext)
        let primaryFocusedSurface = focusedCandidates.first?.text ?? focusedReading

        guard let trailingKanaReading, !trailingKanaReading.isEmpty else {
            return ResizedClauseConversionResult(
                focusedCandidates: focusedCandidates,
                trailingClauses: []
            )
        }

        let trailingContext: InputContext
        if baseContext.isSecureField {
            trailingContext = .secure
        } else {
            trailingContext = ClauseContextComposer.compose(
                baseContext: baseContext,
                precedingSessionText: precedingSessionText + primaryFocusedSurface,
                followingSessionText: followingAfterTrailingText
            )
        }

        let trailingResult = convertWithClauses(
            segments: [.kana(trailingKanaReading)],
            context: trailingContext
        )
        return ResizedClauseConversionResult(
            focusedCandidates: focusedCandidates,
            trailingClauses: trailingResult.clauses
        )
    }
}

/// ベース変換器が全文候補ごとの文節分割情報を `ContextRerankingConverter` へ引き渡すための内部表現。
internal struct SegmentedCandidate: Equatable, Sendable {
    let candidate: ConversionCandidate
    let clauses: [ConversionClause]
}

/// ベース変換器が全文候補ごとの文節分割情報と Zenzai 使用有無・保護件数を `ContextRerankingConverter` へ引き渡すための内部表現。
internal struct SegmentedConversionOutput: Equatable, Sendable {
    let candidates: [SegmentedCandidate]
    let usedZenzai: Bool
    let protectedPrimaryCount: Int

    init(
        candidates: [SegmentedCandidate],
        usedZenzai: Bool,
        protectedPrimaryCount: Int = AzooKeyConverter.defaultZenzaiProtectedPrimaryCount
    ) {
        self.candidates = candidates
        self.usedZenzai = usedZenzai
        self.protectedPrimaryCount = max(0, protectedPrimaryCount)
    }
}

/// リランカーによる全文候補順位変更後も 1 位候補の文節境界を正確に引き継ぐための内部プロトコル。
internal protocol SegmentedCandidateProvidingConverter: ClauseAwareConverter {
    var candidateLimit: Int { get }
    var clauseCandidateLimit: Int { get }

    func convertWithSegmentedCandidatesOutput(
        segments: [CompositionSegment],
        context: InputContext
    ) -> SegmentedConversionOutput

    func completeSingleClauseUserDictionaryCandidates(
        in candidates: [ConversionCandidate],
        reading: String,
        maxCount: Int,
        context: InputContext
    ) -> [ConversionCandidate]
}

internal extension SegmentedCandidateProvidingConverter {
    var clauseCandidateLimit: Int {
        candidateLimit
    }

    func completeSingleClauseUserDictionaryCandidates(
        in candidates: [ConversionCandidate],
        reading: String,
        maxCount: Int,
        context: InputContext
    ) -> [ConversionCandidate] {
        candidates
    }
}
