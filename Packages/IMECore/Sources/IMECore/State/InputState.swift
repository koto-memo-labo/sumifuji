import Foundation

/// 未確定文字列を構成する区間（かな区間または一時英数区間）。
public enum CompositionSegment: Equatable, Hashable, Sendable {
    case kana(String)
    case alphanumeric(String)

    /// この区間の表示文字列。
    public var text: String {
        switch self {
        case .kana(let value), .alphanumeric(let value):
            return value
        }
    }

    /// 区間が空かどうか。
    public var isEmpty: Bool {
        text.isEmpty
    }
}

/// かな変換単位（生ローマ字付き）と一時英数区間を保持する内部構成要素。
/// `Backspace` 削除時や F9/F10 の生ローマ字復元において表示文字との整合性を保つ。
public enum CompositionEntry: Equatable, Hashable, Sendable {
    case kana(RomajiOutputUnit)
    case alphanumeric(String)

    /// 表示用の文字列。
    public var text: String {
        switch self {
        case .kana(let unit):
            return unit.kana
        case .alphanumeric(let value):
            return value
        }
    }

    /// 生キー入力文字列（英数変換時の復元ソース）。
    public var rawText: String {
        switch self {
        case .kana(let unit):
            return unit.romaji
        case .alphanumeric(let value):
            return value
        }
    }

    /// エントリが空かどうか。
    public var isEmpty: Bool {
        text.isEmpty
    }
}

extension Array where Element == CompositionSegment {
    /// 全区間を連結した文字列を返す。
    public var joinedText: String {
        map(\.text).joined()
    }

    /// かな文字列を末尾区間へ追加する（末尾がかな区間なら結合する）。
    mutating func appendKana(_ text: String) {
        guard !text.isEmpty else { return }
        if case .kana(let existing) = last {
            self[count - 1] = .kana(existing + text)
        } else {
            append(.kana(text))
        }
    }

    /// 英数文字列を末尾区間へ追加する（末尾が英数区間なら結合する）。
    mutating func appendAlphanumeric(_ text: String) {
        guard !text.isEmpty else { return }
        if case .alphanumeric(let existing) = last {
            self[count - 1] = .alphanumeric(existing + text)
        } else {
            append(.alphanumeric(text))
        }
    }

    /// 末尾区間の最後の1文字を削除する。空になった区間は配列から除去する。
    @discardableResult
    mutating func deleteLastCharacter() -> Bool {
        while let lastSegment = last {
            switch lastSegment {
            case .kana(var value):
                guard !value.isEmpty else {
                    removeLast()
                    continue
                }
                value.removeLast()
                if value.isEmpty {
                    removeLast()
                } else {
                    self[count - 1] = .kana(value)
                }
                return true

            case .alphanumeric(var value):
                guard !value.isEmpty else {
                    removeLast()
                    continue
                }
                value.removeLast()
                if value.isEmpty {
                    removeLast()
                } else {
                    self[count - 1] = .alphanumeric(value)
                }
                return true
            }
        }
        return false
    }
}

extension Array where Element == CompositionEntry {
    /// 全エントリの表示文字列を連結する。
    public var joinedText: String {
        map(\.text).joined()
    }

    /// 全エントリの生キー入力列を連結する。
    public var rawText: String {
        map(\.rawText).joined()
    }

    /// 隣接する同種区間を統合した `CompositionSegment` 配列へ変換する。
    public var segments: [CompositionSegment] {
        var result: [CompositionSegment] = []
        for entry in self where !entry.isEmpty {
            switch entry {
            case .kana(let unit):
                result.appendKana(unit.kana)
            case .alphanumeric(let text):
                result.appendAlphanumeric(text)
            }
        }
        return result
    }

    /// かな変換単位を末尾へ追加する。
    mutating func appendKanaUnit(_ unit: RomajiOutputUnit) {
        guard !unit.kana.isEmpty else { return }
        append(.kana(unit))
    }

    /// 英数文字列を末尾へ追加する（末尾が英数エントリなら結合する）。
    mutating func appendAlphanumeric(_ text: String) {
        guard !text.isEmpty else { return }
        if case .alphanumeric(let existing) = last {
            self[count - 1] = .alphanumeric(existing + text)
        } else {
            append(.alphanumeric(text))
        }
    }

    /// 末尾の1表示文字を削除し、生ローマ字との整合性を保つ。
    @discardableResult
    mutating func deleteLastCharacter() -> Bool {
        while let lastEntry = last {
            switch lastEntry {
            case .kana(let unit):
                guard !unit.kana.isEmpty else {
                    removeLast()
                    continue
                }
                if unit.kana.count <= 1 {
                    removeLast()
                } else {
                    var reducedKana = unit.kana
                    reducedKana.removeLast()
                    let fallbackRomaji = CharacterTransformer.fallbackRomaji(forSingleKana: reducedKana)
                    self[count - 1] = .kana(RomajiOutputUnit(kana: reducedKana, romaji: fallbackRomaji))
                }
                return true

            case .alphanumeric(var value):
                guard !value.isEmpty else {
                    removeLast()
                    continue
                }
                value.removeLast()
                if value.isEmpty {
                    removeLast()
                } else {
                    self[count - 1] = .alphanumeric(value)
                }
                return true
            }
        }
        return false
    }

    /// 既存の `CompositionSegment` 配列から互換エントリ列を構築する。
    static func fromSegments(_ segments: [CompositionSegment]) -> [CompositionEntry] {
        var result: [CompositionEntry] = []
        for segment in segments where !segment.isEmpty {
            switch segment {
            case .kana(let text):
                for character in text {
                    let kana = String(character)
                    let romaji = CharacterTransformer.fallbackRomaji(forSingleKana: kana)
                    result.append(.kana(RomajiOutputUnit(kana: kana, romaji: romaji)))
                }
            case .alphanumeric(let text):
                result.appendAlphanumeric(text)
            }
        }
        return result
    }
}

/// 変換候補の最小表現。
public struct ConversionCandidate: Equatable, Hashable, Sendable {
    /// 候補として表示・確定する文字列。
    public let text: String
    /// 対応する元の読み文字列。
    public let reading: String

    public init(text: String, reading: String) {
        self.text = text
        self.reading = reading
    }
}

/// かな未確定状態のデータ。
public struct KanaComposition: Equatable, Sendable {
    /// かな変換済みの未確定区間（過去の一時英数区間を含む場合がある）。
    public var segments: [CompositionSegment]
    /// 変換途中のローマ字バッファ。
    public var romajiBuffer: RomajiBuffer
    /// `segments` と同期する生ローマ字対応付きエントリ列。
    public var entries: [CompositionEntry]

    public init(
        segments: [CompositionSegment] = [],
        romajiBuffer: RomajiBuffer = RomajiBuffer(),
        entries: [CompositionEntry]? = nil
    ) {
        let resolvedEntries = entries ?? [CompositionEntry].fromSegments(segments)
        self.entries = resolvedEntries
        self.segments = entries != nil ? resolvedEntries.segments : segments
        self.romajiBuffer = romajiBuffer
    }

    /// 画面に表示する未確定文字列全体。
    public var displayText: String {
        segments.joinedText + romajiBuffer.pending
    }

    /// 未確定文字列もローマ字バッファも空かどうか。
    public var isEmpty: Bool {
        segments.allSatisfy(\.isEmpty) && romajiBuffer.isEmpty
    }

    /// 1文字をローマ字バッファへ追加し、確定したかなを区間および生ローマ字エントリへ反映する。
    mutating func appendCharacter(_ character: Character) {
        let units = romajiBuffer.appendWithUnits(character)
        guard !units.isEmpty else { return }
        for unit in units {
            entries.appendKanaUnit(unit)
            segments.appendKana(unit.kana)
        }
    }

    /// ローマ字バッファをフラッシュして区間および生ローマ字エントリへ統合する。
    mutating func flushRomajiBuffer() {
        guard let flushed = romajiBuffer.flushUnit() else {
            return
        }
        entries.appendKanaUnit(flushed)
        segments.appendKana(flushed.kana)
    }

    /// 末尾の1文字を削除する（ローマ字バッファを優先）。
    mutating func deleteLast() {
        if romajiBuffer.deleteLast() {
            return
        }
        if entries.deleteLastCharacter() {
            segments = entries.segments
        } else {
            segments.deleteLastCharacter()
        }
    }
}

/// Shift一時英数入力状態のデータ。
public struct AlphanumericComposition: Equatable, Sendable {
    /// 一時英数へ移行する前までの未確定区間。
    public var prefixSegments: [CompositionSegment]
    /// `prefixSegments` と同期する前段の生ローマ字対応付きエントリ列。
    public var prefixEntries: [CompositionEntry]
    /// 現在の一時英数モードで入力中の文字列。
    public var alphanumericText: String

    public init(
        prefixSegments: [CompositionSegment] = [],
        alphanumericText: String,
        prefixEntries: [CompositionEntry]? = nil
    ) {
        let resolvedEntries = prefixEntries ?? [CompositionEntry].fromSegments(prefixSegments)
        self.prefixEntries = resolvedEntries
        self.prefixSegments = prefixEntries != nil ? resolvedEntries.segments : prefixSegments
        self.alphanumericText = alphanumericText
    }

    /// 画面に表示する未確定文字列全体（前段の未確定区間＋一時英数）。
    public var displayText: String {
        prefixSegments.joinedText + alphanumericText
    }

    /// 前段区間と一時英数区間を統合したセグメント配列を返す。
    public var allSegments: [CompositionSegment] {
        var result = prefixSegments
        result.appendAlphanumeric(alphanumericText)
        return result
    }

    /// 前段エントリと一時英数区間を統合したエントリ配列を返す。
    public var allEntries: [CompositionEntry] {
        var result = prefixEntries
        result.appendAlphanumeric(alphanumericText)
        return result
    }
}

/// 変換中状態のデータ。
public struct ConversionSession: Equatable, Sendable {
    /// 変換開始前の未確定区間（Esc / Backspace での復元用）。
    public let originalSegments: [CompositionSegment]
    /// 変換開始前の生ローマ字対応付きエントリ列（種別変換および Esc / Backspace 復元用）。
    public let originalEntries: [CompositionEntry]
    /// 変換候補リスト（空にはならない不変条件を維持）。
    public private(set) var candidates: [ConversionCandidate]
    /// 現在選択中の候補インデックス。
    public private(set) var selectedIndex: Int
    /// F6〜F10 / Ctrl+J/K/L による種別変換が適用中の場合はその情報（通常変換中は `nil`）。
    public private(set) var activeTransform: ActiveTransform?

    public init(
        originalSegments: [CompositionSegment],
        candidates: [ConversionCandidate],
        selectedIndex: Int = 0,
        originalEntries: [CompositionEntry]? = nil,
        activeTransform: ActiveTransform? = nil
    ) {
        let resolvedEntries = originalEntries ?? [CompositionEntry].fromSegments(originalSegments)
        self.originalEntries = resolvedEntries
        self.originalSegments = originalEntries != nil ? resolvedEntries.segments : originalSegments
        let fallbackText = self.originalSegments.joinedText
        let effectiveCandidates = candidates.isEmpty
            ? [ConversionCandidate(text: fallbackText, reading: fallbackText)]
            : candidates
        self.candidates = effectiveCandidates
        if selectedIndex >= 0 && selectedIndex < effectiveCandidates.count {
            self.selectedIndex = selectedIndex
        } else {
            self.selectedIndex = 0
        }
        self.activeTransform = activeTransform
    }

    /// 変換前の元の未確定文字列。
    public var originalText: String {
        originalSegments.joinedText
    }

    /// 現在選択中の候補。
    public var currentCandidate: ConversionCandidate? {
        guard candidates.indices.contains(selectedIndex) else {
            return nil
        }
        return candidates[selectedIndex]
    }

    /// 現在選択中の候補テキスト（万一取得できない場合は元の文字列へフォールバック）。
    public var currentText: String {
        currentCandidate?.text ?? originalText
    }

    /// 次の候補へ選択を移動する（末尾なら先頭へ戻る）。
    mutating func selectNext() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % candidates.count
    }

    /// 前の候補へ選択を移動する（先頭なら末尾へ戻る）。
    mutating func selectPrevious() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + candidates.count) % candidates.count
    }

    /// 変換エンジンから受け取った候補リストで差し替える（空配列時は元文字列へフォールバック）。
    mutating func updateCandidates(_ newCandidates: [ConversionCandidate]) {
        if newCandidates.isEmpty {
            let fallbackText = originalText
            candidates = [ConversionCandidate(text: fallbackText, reading: fallbackText)]
        } else {
            candidates = newCandidates
        }
        selectedIndex = 0
    }
}

/// SPEC.md に沿った4状態の入力ステートマシン状態。
public enum InputState: Equatable, Sendable {
    /// 未入力。
    case idle
    /// かな未確定（ローマ字バッファを保持）。
    case composingKana(KanaComposition)
    /// Shift一時英数（未確定文字列を維持したまま英字を追記）。
    case composingAlphanumeric(AlphanumericComposition)
    /// 変換中（候補リストと選択インデックスを保持）。
    case converting(ConversionSession)

    /// 現在の未確定／変換中表示文字列（`idle` の場合は空文字）。
    public var displayText: String {
        switch self {
        case .idle:
            return ""
        case .composingKana(let composition):
            return composition.displayText
        case .composingAlphanumeric(let composition):
            return composition.displayText
        case .converting(let session):
            return session.currentText
        }
    }
}
