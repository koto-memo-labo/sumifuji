import Foundation

/// 文節の種別（かな文節か、Shift 一時英数による固定英字区間か）。
public enum ClauseKind: Equatable, Hashable, Sendable {
    /// かな漢字変換および伸縮・再変換の対象となる通常文節。
    case kana
    /// Shift 一時英数等で固定保持される英字区間（伸縮・Zenzai 対象外）。
    case alphanumeric
}

/// 各文節の候補リスト取得状態（`Bool` フラグ乱立を避ける `enum` 管理）。
public enum ClauseCandidatesState: Equatable, Hashable, Sendable {
    /// 初回一括変換の 1 位（または後処理差し替え済み初期候補）のみ保持している状態。
    /// ユーザーが注目文節へ移動・候補展開すると `.loading` → `.loaded` へ遷移する。
    case initialOnly
    /// 注目文節の再変換・候補取得を非同期実行中の状態。
    case loading
    /// 注目文節の候補リストを取得済みでキャッシュ利用可能な状態。
    case loaded
}

/// 文節単位で適用中の種別変換（F6〜F10 / Ctrl+J,K,L）と表示表記。
public struct AppliedClauseTransform: Equatable, Hashable, Sendable {
    /// 適用中の種別変換および英数ケースモード。
    public let transform: ActiveTransform
    /// 種別変換後の表示・確定表記。
    public let surface: String

    public init(transform: ActiveTransform, surface: String) {
        self.transform = transform
        self.surface = surface
    }
}

/// 1 文節を表す値型モデル。
/// `surface` は `appliedTransform`（適用時）または `candidates` と `selectedIndex` から算出されるため、
/// 選択候補と表示表記の不整合が発生しない。
public struct ConversionClause: Equatable, Hashable, Sendable {
    /// この文節に対応する元の読み文字列（例: "きょうは" / 固定英字なら "GitHub"）。
    public let reading: String
    /// 初回一括変換（または文節伸縮後の初回変換）で得られた元の第 1 位表記。
    /// 将来の Step 3-3 自動リランク差し替え後も元の Zenzai 1 位を第 2 候補として保持・識別するために維持する。
    public let originalSurface: String
    /// 文節種別（`.alphanumeric` は伸縮・再変換の対象外）。
    public let kind: ClauseKind
    /// この文節の変換候補リスト（空にはならない不変条件を維持）。
    public private(set) var candidates: [ConversionCandidate]
    /// 現在選択中の候補インデックス（常に `candidates.indices` 内）。
    public private(set) var selectedIndex: Int
    /// 候補リストの取得状態。
    public var candidatesState: ClauseCandidatesState
    /// 将来の自動リランク差し替え（Step 3-3）で 1 位が変更されたか。
    public var wasAutoReranked: Bool
    /// この文節へ直接適用中の種別変換（通常候補表示中は `nil`）。
    public private(set) var appliedTransform: AppliedClauseTransform?

    public init(
        reading: String,
        originalSurface: String,
        kind: ClauseKind = .kana,
        candidates: [ConversionCandidate] = [],
        selectedIndex: Int = 0,
        candidatesState: ClauseCandidatesState = .initialOnly,
        wasAutoReranked: Bool = false,
        appliedTransform: AppliedClauseTransform? = nil
    ) {
        self.reading = reading
        let fallbackSurface = originalSurface.isEmpty ? reading : originalSurface
        self.originalSurface = fallbackSurface
        self.kind = kind
        self.candidatesState = kind == .alphanumeric ? .loaded : candidatesState
        self.wasAutoReranked = wasAutoReranked
        self.appliedTransform = appliedTransform

        let normalized = Self.normalizeCandidates(
            candidates,
            reading: reading,
            fallbackSurface: fallbackSurface
        )
        self.candidates = normalized
        if normalized.indices.contains(selectedIndex) {
            self.selectedIndex = selectedIndex
        } else {
            self.selectedIndex = 0
        }
    }

    /// 固定英字区間（Shift 一時英数）用の文節を生成する。
    public static func fixedAlphanumeric(_ text: String) -> ConversionClause {
        ConversionClause(
            reading: text,
            originalSurface: text,
            kind: .alphanumeric,
            candidates: [ConversionCandidate(text: text, reading: text)],
            selectedIndex: 0,
            candidatesState: .loaded,
            wasAutoReranked: false
        )
    }

    /// 通常候補リスト上で現在選択中の候補（種別変換の上書きを含まない）。
    private var selectedCandidate: ConversionCandidate {
        if candidates.indices.contains(selectedIndex) {
            return candidates[selectedIndex]
        }
        return ConversionCandidate(text: originalSurface, reading: reading)
    }

    /// 現在選択中の候補（文節種別変換の適用中はその変換後表記を反映）。
    public var currentCandidate: ConversionCandidate {
        if let appliedTransform {
            return ConversionCandidate(text: appliedTransform.surface, reading: reading)
        }
        return selectedCandidate
    }

    /// 現在表示・確定対象となっている表記。
    public var surface: String {
        currentCandidate.text
    }

    /// この文節へ種別変換（F6〜F10 / Ctrl+J,K,L）を適用する。通常候補リストキャッシュは破壊しない。
    public mutating func applyTransform(_ transform: ActiveTransform, surface: String) {
        appliedTransform = AppliedClauseTransform(transform: transform, surface: surface)
    }

    /// この文節の種別変換を解除し、通常候補の選択表記へ戻す。
    public mutating func clearTransform() {
        appliedTransform = nil
    }

    /// 既存の文節種別変換状態を引き継ぐ（伸縮結果の非同期反映時など）。
    internal mutating func restoreAppliedTransform(_ applied: AppliedClauseTransform) {
        appliedTransform = applied
    }

    /// 次の候補へ選択を移動する（末尾なら先頭へ循環）。
    public mutating func selectNext() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % candidates.count
    }

    /// 前の候補へ選択を移動する（先頭なら末尾へ循環）。
    public mutating func selectPrevious() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + candidates.count) % candidates.count
    }

    /// 注目文節の再変換で取得した候補リストを適用する。
    /// - Parameters:
    ///   - newCandidates: 再変換で得られた候補リスト。
    ///   - preservingCurrentSurface: `true`（単純フォーカス移動・候補展開時）の場合、
    ///     現在選択中の通常候補表記を先頭（インデックス 0）に維持して表示のチラつきを防ぎ、
    ///     `originalSurface` も重複排除しつつ必ずリスト内（`selectedCandidate.text != originalSurface` 時は第 2 候補）へ保持する。
    public mutating func applyCandidates(
        _ newCandidates: [ConversionCandidate],
        preservingCurrentSurface: Bool
    ) {
        let currentSurface = self.selectedCandidate.text
        var merged: [ConversionCandidate] = []
        var seen = Set<String>()

        func appendIfUnique(_ candidate: ConversionCandidate) {
            guard !candidate.text.isEmpty, seen.insert(candidate.text).inserted else {
                return
            }
            merged.append(ConversionCandidate(text: candidate.text, reading: reading))
        }

        if preservingCurrentSurface {
            appendIfUnique(ConversionCandidate(text: currentSurface, reading: reading))
            if originalSurface != currentSurface {
                appendIfUnique(ConversionCandidate(text: originalSurface, reading: reading))
            }
            for candidate in newCandidates {
                appendIfUnique(candidate)
            }
        } else {
            for candidate in newCandidates {
                appendIfUnique(candidate)
            }
            if merged.isEmpty {
                appendIfUnique(ConversionCandidate(text: originalSurface, reading: reading))
            } else if !seen.contains(originalSurface) {
                let insertIndex = min(1, merged.count)
                merged.insert(ConversionCandidate(text: originalSurface, reading: reading), at: insertIndex)
                seen.insert(originalSurface)
            }
        }

        if merged.isEmpty {
            merged = [ConversionCandidate(text: reading, reading: reading)]
        }

        self.candidates = merged
        self.selectedIndex = 0
        self.candidatesState = .loaded
    }

    /// Step 3-3 などの自動リランク後処理で、1 位を差し替えつつ元の `originalSurface` を第 2 候補として保持した文節を構築する。
    public func replacingPrimarySurfaceWithAutoRerank(
        _ promotedSurface: String,
        additionalCandidates: [ConversionCandidate] = []
    ) -> ConversionClause {
        guard !promotedSurface.isEmpty, promotedSurface != originalSurface else {
            var copy = self
            if !additionalCandidates.isEmpty {
                copy.applyCandidates(additionalCandidates, preservingCurrentSurface: true)
            }
            return copy
        }

        var merged: [ConversionCandidate] = []
        var seen = Set<String>()

        func appendIfUnique(_ text: String) {
            guard !text.isEmpty, seen.insert(text).inserted else {
                return
            }
            merged.append(ConversionCandidate(text: text, reading: reading))
        }

        appendIfUnique(promotedSurface)
        appendIfUnique(originalSurface)
        for candidate in additionalCandidates {
            appendIfUnique(candidate.text)
        }
        for candidate in candidates {
            appendIfUnique(candidate.text)
        }

        return ConversionClause(
            reading: reading,
            originalSurface: originalSurface,
            kind: kind,
            candidates: merged,
            selectedIndex: 0,
            candidatesState: .loaded,
            wasAutoReranked: true
        )
    }

    private static func normalizeCandidates(
        _ raw: [ConversionCandidate],
        reading: String,
        fallbackSurface: String
    ) -> [ConversionCandidate] {
        var result: [ConversionCandidate] = []
        var seen = Set<String>()

        for candidate in raw {
            guard !candidate.text.isEmpty, seen.insert(candidate.text).inserted else {
                continue
            }
            result.append(ConversionCandidate(text: candidate.text, reading: reading))
        }

        if result.isEmpty {
            result.append(ConversionCandidate(text: fallbackSurface, reading: reading))
        }
        return result
    }
}

/// AppKit 非依存の未確定文字列スパン（App 層で `NSAttributedString` の太下線／細下線へ変換する）。
public struct MarkedTextSpan: Equatable, Hashable, Sendable {
    /// 表示する文字列。
    public let text: String
    /// 注目文節かどうか（`true` なら太下線、`false` なら細下線）。
    public let isFocused: Bool
    /// `NSAttributedString.Key.markedClauseSegment` へ割り当てる文節番号。
    public let clauseIndex: Int

    public init(text: String, isFocused: Bool, clauseIndex: Int) {
        self.text = text
        self.isFocused = isFocused
        self.clauseIndex = clauseIndex
    }
}

/// App 層の `setMarkedText` へ渡す属性付き未確定文字列の純粋データ表現。
public struct MarkedTextPresentation: Equatable, Hashable, Sendable {
    /// 文節ごとの表示スパン列。
    public let spans: [MarkedTextSpan]
    /// カーソル位置（未確定文字列先頭からの UTF-16 オフセット）。
    public let selectionUTF16Offset: Int
    /// 候補ウィンドウをアンカーする注目文節先頭の UTF-16 オフセット。
    public let anchorUTF16Offset: Int

    public init(
        spans: [MarkedTextSpan],
        selectionUTF16Offset: Int,
        anchorUTF16Offset: Int
    ) {
        self.spans = spans
        self.selectionUTF16Offset = max(0, selectionUTF16Offset)
        self.anchorUTF16Offset = max(0, anchorUTF16Offset)
    }

    /// 全スパンを連結した表示文字列。
    public var fullText: String {
        spans.map(\.text).joined()
    }
}

/// 注目文節の非同期再変換（または伸縮再分割）を要求するリクエストモデル。
public enum ClauseConversionRequest: Equatable, Hashable, Sendable {
    /// 注目文節のみを前後文節の表記を文脈合成して再変換する（フォーカス移動プリフェッチ・候補展開時）。
    case reconvertFocusedClause(
        clauseIndex: Int,
        reading: String,
        clauses: [ConversionClause],
        revision: UInt64
    )
    /// `Shift + ←` / `Shift + →` で読み境界を変更した注目文節と、その直後の残余かな塊を再変換・再分割する。
    case resizeClause(
        clauseIndex: Int,
        focusedReading: String,
        trailingKanaReading: String?,
        clausesSnapshot: [ConversionClause],
        revision: UInt64
    )
}
