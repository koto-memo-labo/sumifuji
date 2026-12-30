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

    /// 表示文字（`Character`）範囲に対応する構成エントリ部分列を切り出す。
    /// 拗音などの複数文字かな単位が途中で分断された場合は、重なり部分の各文字を標準ローマ字へ安全にフォールバックする。
    func slice(characterRange targetRange: Range<Int>) -> [CompositionEntry] {
        guard targetRange.lowerBound >= 0, targetRange.lowerBound < targetRange.upperBound else {
            return []
        }

        var result: [CompositionEntry] = []
        var cursor = 0

        for entry in self where !entry.isEmpty {
            let entryLength = entry.text.count
            let entryStart = cursor
            let entryEnd = cursor + entryLength
            cursor = entryEnd

            if entryEnd <= targetRange.lowerBound {
                continue
            }
            if entryStart >= targetRange.upperBound {
                break
            }

            let overlapStart = Swift.max(entryStart, targetRange.lowerBound)
            let overlapEnd = Swift.min(entryEnd, targetRange.upperBound)

            if overlapStart == entryStart && overlapEnd == entryEnd {
                switch entry {
                case .kana(let unit):
                    result.appendKanaUnit(unit)
                case .alphanumeric(let text):
                    result.appendAlphanumeric(text)
                }
                continue
            }

            let localStart = overlapStart - entryStart
            let localEnd = overlapEnd - entryStart
            switch entry {
            case .alphanumeric(let text):
                let startIdx = text.index(text.startIndex, offsetBy: localStart)
                let endIdx = text.index(text.startIndex, offsetBy: localEnd)
                result.appendAlphanumeric(String(text[startIdx..<endIdx]))

            case .kana(let unit):
                let kana = unit.kana
                let startIdx = kana.index(kana.startIndex, offsetBy: localStart)
                let endIdx = kana.index(kana.startIndex, offsetBy: localEnd)
                for character in kana[startIdx..<endIdx] {
                    let single = String(character)
                    let fallback = CharacterTransformer.fallbackRomaji(forSingleKana: single)
                    result.appendKanaUnit(RomajiOutputUnit(kana: single, romaji: fallback))
                }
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

    /// かな入力の 1 打鍵単位を追加する。
    /// 濁点（`゛`）・半濁点（`゜`）かつ直前未確定文字と結合可能な場合のみ NFC 合成文字へ置換し、
    /// 結合不可の場合は記号をそのまま出力する。
    mutating func appendKanaUnitWithMarkComposition(_ unit: RomajiOutputUnit) {
        if !romajiBuffer.isEmpty {
            flushRomajiBuffer()
        }
        guard !unit.kana.isEmpty else {
            return
        }

        if unit.kana == "゛" || unit.kana == "゜",
           let lastEntry = entries.last,
           case .kana(let previousUnit) = lastEntry,
           let baseChar = previousUnit.kana.last,
           let combinedChar = JISKanaMapper.combine(base: baseChar, mark: unit.kana) {
            var updatedKana = previousUnit.kana
            updatedKana.removeLast()
            updatedKana.append(combinedChar)
            let updatedUnit = RomajiOutputUnit(
                kana: updatedKana,
                romaji: previousUnit.romaji + unit.romaji
            )
            entries[entries.count - 1] = .kana(updatedUnit)
            segments = entries.segments
            return
        }

        entries.appendKanaUnit(unit)
        segments.appendKana(unit.kana)
    }

    /// ローマ字バッファをフラッシュして区間および生ローマ字エントリへ統合する。
    mutating func flushRomajiBuffer() {
        let flushedUnits = romajiBuffer.flushUnits()
        guard !flushedUnits.isEmpty else {
            return
        }
        for flushed in flushedUnits {
            entries.appendKanaUnit(flushed)
            segments.appendKana(flushed.kana)
        }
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

/// 変換セッションの表示・副作用モード。
public enum ConversionPresentationMode: Equatable, Hashable, Sendable {
    /// 既存の単一候補リスト互換モード（`applyCandidates(_:)` 経由）。
    case legacy
    /// 文節フォーカス対応モード（`applyInitialConversion(_:)` 経由）。
    case clause
}

/// 変換中状態のデータ。
public struct ConversionSession: Equatable, Sendable {
    /// 文節伸縮操作の実行計画。
    public struct ClauseResizePlan: Equatable, Hashable, Sendable {
        public let clauseIndex: Int
        public let focusedReading: String
        public let trailingKanaReading: String?
        public let clausesSnapshot: [ConversionClause]
        public let revision: UInt64
    }

    /// 変換開始前の未確定区間（Esc / Backspace での復元用）。
    public let originalSegments: [CompositionSegment]
    /// 変換開始前の生ローマ字対応付きエントリ列（種別変換および Esc / Backspace 復元用）。
    public let originalEntries: [CompositionEntry]
    /// 文節配列（空にはならない不変条件を維持）。
    public private(set) var clauses: [ConversionClause]
    /// 現在フォーカス中の文節インデックス（常に `clauses.indices` 内）。
    public private(set) var focusedClauseIndex: Int
    /// 候補ウィンドウが表示中（または表示要求済み）かどうか。
    public private(set) var isCandidateListVisible: Bool
    /// 文節構成の変更世代（初回反映・文節伸縮ごとにインクリメント）。
    public private(set) var clauseRevision: UInt64
    /// 副作用の出力モード（旧互換 `.legacy` または文節対応 `.clause`）。
    public private(set) var presentationMode: ConversionPresentationMode
    /// F6〜F10 / Ctrl+J/K/L による種別変換が適用中の場合はその情報（通常変換中は `nil`）。
    public private(set) var activeTransform: ActiveTransform?

    public init(
        originalSegments: [CompositionSegment],
        candidates: [ConversionCandidate],
        selectedIndex: Int = 0,
        originalEntries: [CompositionEntry]? = nil,
        activeTransform: ActiveTransform? = nil,
        isCandidateListVisible: Bool? = nil
    ) {
        let resolvedEntries = originalEntries ?? [CompositionEntry].fromSegments(originalSegments)
        self.originalEntries = resolvedEntries
        self.originalSegments = originalEntries != nil ? resolvedEntries.segments : originalSegments
        let fallbackText = self.originalSegments.joinedText
        let effectiveCandidates = candidates.isEmpty
            ? [ConversionCandidate(text: fallbackText, reading: fallbackText)]
            : candidates
        let clampedIndex = effectiveCandidates.indices.contains(selectedIndex) ? selectedIndex : 0
        let primarySurface = effectiveCandidates[clampedIndex].text
        let singleClause = ConversionClause(
            reading: fallbackText,
            originalSurface: primarySurface,
            kind: .kana,
            candidates: effectiveCandidates,
            selectedIndex: clampedIndex,
            candidatesState: .loaded
        )
        self.clauses = [singleClause]
        self.focusedClauseIndex = 0
        self.isCandidateListVisible = isCandidateListVisible ?? (activeTransform == nil)
        self.clauseRevision = 0
        self.presentationMode = .legacy
        self.activeTransform = activeTransform
    }

    /// 初回一括変換の非同期結果がまだ到着していない待機状態かどうか。
    public var isAwaitingInitialConversion: Bool {
        presentationMode == .legacy
            && clauseRevision == 0
            && activeTransform == nil
            && !isCandidateListVisible
    }

    /// 変換前の元の未確定文字列。
    public var originalText: String {
        originalSegments.joinedText
    }

    /// 現在フォーカス中の文節。
    public var focusedClause: ConversionClause {
        if clauses.indices.contains(focusedClauseIndex) {
            return clauses[focusedClauseIndex]
        }
        return clauses.first ?? ConversionClause(reading: originalText, originalSurface: originalText)
    }

    /// 現在フォーカス中（または単一文節）の変換候補リスト（後方互換プロパティ）。
    public var candidates: [ConversionCandidate] {
        focusedClause.candidates
    }

    /// 現在フォーカス中（または単一文節）の選択中候補インデックス（後方互換プロパティ）。
    public var selectedIndex: Int {
        focusedClause.selectedIndex
    }

    /// 現在選択中の候補（注目文節の選択候補）。
    public var currentCandidate: ConversionCandidate? {
        guard clauses.indices.contains(focusedClauseIndex) else {
            return nil
        }
        return clauses[focusedClauseIndex].currentCandidate
    }

    /// 現在選択中の全表記を連結した文字列。
    public var currentText: String {
        guard !clauses.isEmpty else {
            return originalText
        }
        return clauses.map(\.surface).joined()
    }

    /// 候補ウィンドウをアンカーすべき注目文節先頭の UTF-16 オフセット。
    public var anchorUTF16Offset: Int {
        guard clauses.indices.contains(focusedClauseIndex) else {
            return 0
        }
        var offset = 0
        for index in 0..<focusedClauseIndex {
            offset += clauses[index].surface.utf16.count
        }
        return offset
    }

    /// App 層の `setMarkedText` へ渡す属性付き未確定文字列モデル。
    public var markedTextPresentation: MarkedTextPresentation {
        let spans = clauses.enumerated().map { index, clause in
            MarkedTextSpan(
                text: clause.surface,
                isFocused: (index == focusedClauseIndex),
                clauseIndex: index
            )
        }
        let anchor = anchorUTF16Offset
        let focusedLength = focusedClause.surface.utf16.count
        return MarkedTextPresentation(
            spans: spans,
            selectionUTF16Offset: anchor + focusedLength,
            anchorUTF16Offset: anchor
        )
    }

    /// 注目文節の次の候補へ選択を移動する（末尾なら先頭へ戻る）。
    mutating func selectNext() {
        guard clauses.indices.contains(focusedClauseIndex) else { return }
        clauses[focusedClauseIndex].selectNext()
    }

    /// 注目文節の前の候補へ選択を移動する（先頭なら末尾へ戻る）。
    mutating func selectPrevious() {
        guard clauses.indices.contains(focusedClauseIndex) else { return }
        clauses[focusedClauseIndex].selectPrevious()
    }

    /// 変換エンジンから受け取った単一候補リストで差し替える（旧互換 `applyCandidates` 用）。
    mutating func updateCandidates(_ newCandidates: [ConversionCandidate]) {
        let fallbackText = originalText
        let effective = newCandidates.isEmpty
            ? [ConversionCandidate(text: fallbackText, reading: fallbackText)]
            : newCandidates
        let primarySurface = effective[0].text
        clauses = [
            ConversionClause(
                reading: fallbackText,
                originalSurface: primarySurface,
                kind: .kana,
                candidates: effective,
                selectedIndex: 0,
                candidatesState: .loaded
            ),
        ]
        focusedClauseIndex = 0
        isCandidateListVisible = true
        presentationMode = .legacy
        clauseRevision &+= 1
    }

    /// 初回一括変換の文節分割結果を反映する。
    /// - 単一文節時: 初回から候補ウィンドウを表示（`isCandidateListVisible = true`）。
    /// - 複数文節時: 太下線＋細下線の一括表示のみ行い、候補ウィンドウは閉じたまま開始（`isCandidateListVisible = false`）。
    mutating func applyInitialConversion(_ result: InitialConversionResult) {
        let fallbackText = originalText
        let resolvedClauses: [ConversionClause]

        if !result.clauses.isEmpty,
           result.clauses.map(\.reading).joined() == fallbackText {
            if result.clauses.count == 1,
               result.clauses[0].kind == .kana,
               !result.fullCandidates.isEmpty {
                var single = result.clauses[0]
                if single.candidatesState != .loaded {
                    single.applyCandidates(result.fullCandidates, preservingCurrentSurface: true)
                }
                resolvedClauses = [single]
            } else {
                resolvedClauses = result.clauses
            }
        } else {
            let fallbackCandidates = result.fullCandidates.isEmpty
                ? [ConversionCandidate(text: fallbackText, reading: fallbackText)]
                : result.fullCandidates
            let primarySurface = fallbackCandidates[0].text
            resolvedClauses = [
                ConversionClause(
                    reading: fallbackText,
                    originalSurface: primarySurface,
                    kind: .kana,
                    candidates: fallbackCandidates,
                    selectedIndex: 0,
                    candidatesState: .loaded
                ),
            ]
        }

        clauses = resolvedClauses
        focusedClauseIndex = 0
        isCandidateListVisible = (resolvedClauses.count <= 1)
        presentationMode = .clause
        clauseRevision &+= 1
    }

    /// 注目文節を 1 つ左へ移動する（先頭なら `false`）。
    mutating func moveFocusLeft() -> Bool {
        guard focusedClauseIndex > 0 else {
            return false
        }
        if clauses.indices.contains(focusedClauseIndex),
           clauses[focusedClauseIndex].candidatesState == .loading {
            clauses[focusedClauseIndex].candidatesState = .initialOnly
        }
        focusedClauseIndex -= 1
        presentationMode = .clause
        return true
    }

    /// 注目文節を 1 つ右へ移動する（末尾なら `false`）。
    mutating func moveFocusRight() -> Bool {
        guard focusedClauseIndex + 1 < clauses.count else {
            return false
        }
        if clauses.indices.contains(focusedClauseIndex),
           clauses[focusedClauseIndex].candidatesState == .loading {
            clauses[focusedClauseIndex].candidatesState = .initialOnly
        }
        focusedClauseIndex += 1
        presentationMode = .clause
        return true
    }

    /// 注目文節の候補取得状態を `.loading` へマークする。
    mutating func markFocusedClauseLoading() {
        guard clauses.indices.contains(focusedClauseIndex) else { return }
        clauses[focusedClauseIndex].candidatesState = .loading
    }

    /// 候補ウィンドウの表示状態を有効にする。
    mutating func showCandidateList() {
        isCandidateListVisible = true
    }

    /// 候補ウィンドウの表示状態を非表示にする。
    mutating func hideCandidateList() {
        isCandidateListVisible = false
    }

    /// 指定文節の読みに対応する元の構成エントリ列（生打鍵付き）を返す。
    /// 境界不整合など異常系では読み文字列から安全なフォールバックエントリを構築する。
    public func entries(forClauseAt clauseIndex: Int) -> [CompositionEntry] {
        guard clauses.indices.contains(clauseIndex) else {
            return []
        }
        let targetClause = clauses[clauseIndex]
        guard !targetClause.reading.isEmpty else {
            return []
        }

        let startOffset = clauses[..<clauseIndex].reduce(0) { $0 + $1.reading.count }
        let endOffset = startOffset + targetClause.reading.count
        let sliced = originalEntries.slice(characterRange: startOffset..<endOffset)
        if sliced.joinedText == targetClause.reading {
            return sliced
        }

        switch targetClause.kind {
        case .alphanumeric:
            return [.alphanumeric(targetClause.reading)]
        case .kana:
            return [CompositionEntry].fromSegments([.kana(targetClause.reading)])
        }
    }

    /// 注目文節のみへ種別変換（F6〜F10 / Ctrl+J,K,L）を適用し、変換後の表記を返す。
    @discardableResult
    mutating func applyFocusedClauseTransform(kind: TextTransformKind) -> String? {
        guard clauses.indices.contains(focusedClauseIndex) else {
            return nil
        }
        let clauseEntries = entries(forClauseAt: focusedClauseIndex)
        guard !clauseEntries.isEmpty else {
            return nil
        }

        let previousTransform = clauses[focusedClauseIndex].appliedTransform?.transform
        let nextCaseMode = CharacterTransformer.nextAlphanumericCaseMode(
            for: clauseEntries.rawText,
            kind: kind,
            after: previousTransform
        )
        let transformed = CharacterTransformer.transform(
            entries: clauseEntries,
            kind: kind,
            caseMode: nextCaseMode
        )
        clauses[focusedClauseIndex].applyTransform(
            ActiveTransform(kind: kind, caseMode: nextCaseMode),
            surface: transformed
        )
        isCandidateListVisible = false
        return transformed
    }

    /// 注目文節の種別変換を解除する。実際に解除された場合は `true`。
    @discardableResult
    mutating func clearFocusedClauseTransform() -> Bool {
        guard clauses.indices.contains(focusedClauseIndex),
              clauses[focusedClauseIndex].appliedTransform != nil else {
            return false
        }
        clauses[focusedClauseIndex].clearTransform()
        return true
    }

    /// 注目文節の非同期再変換（プリフェッチ・候補展開）の結果を反映する。
    /// 表示中の `surface` は固定し、`originalSurface` を保持しつつ候補リストのみ更新する。
    @discardableResult
    mutating func applyClauseCandidates(
        _ newCandidates: [ConversionCandidate],
        forClauseIndex clauseIndex: Int,
        reading: String,
        revision: UInt64
    ) -> Bool {
        guard activeTransform == nil,
              revision == clauseRevision,
              clauses.indices.contains(clauseIndex),
              clauses[clauseIndex].reading == reading else {
            return false
        }
        clauses[clauseIndex].applyCandidates(newCandidates, preservingCurrentSurface: true)
        return true
    }

    /// 注目文節の読みを 1 文字縮める（`Shift + ←`）。最小長 1 文字または固定英字区間は No-op（`nil`）。
    mutating func shrinkFocusedClause() -> ClauseResizePlan? {
        guard activeTransform == nil,
              presentationMode == .clause,
              clauses.indices.contains(focusedClauseIndex) else {
            return nil
        }
        let target = clauses[focusedClauseIndex]
        guard target.kind == .kana, target.reading.count > 1 else {
            return nil
        }

        var shrunkReading = target.reading
        guard let pushedChar = shrunkReading.popLast() else {
            return nil
        }

        let trailingRange = contiguousTrailingKanaRange(after: focusedClauseIndex)
        let existingTrailingReading = clauses[trailingRange].map(\.reading).joined()
        let combinedTrailingReading = String(pushedChar) + existingTrailingReading

        let newFocusedClause = ConversionClause(
            reading: shrunkReading,
            originalSurface: shrunkReading,
            kind: .kana,
            candidates: [ConversionCandidate(text: shrunkReading, reading: shrunkReading)],
            selectedIndex: 0,
            candidatesState: .loading
        )
        let pendingTrailingClause = ConversionClause(
            reading: combinedTrailingReading,
            originalSurface: combinedTrailingReading,
            kind: .kana,
            candidates: [ConversionCandidate(text: combinedTrailingReading, reading: combinedTrailingReading)],
            selectedIndex: 0,
            candidatesState: .loading
        )

        clauses[focusedClauseIndex] = newFocusedClause
        clauses.replaceSubrange(trailingRange, with: [pendingTrailingClause])
        presentationMode = .clause
        clauseRevision &+= 1

        return ClauseResizePlan(
            clauseIndex: focusedClauseIndex,
            focusedReading: shrunkReading,
            trailingKanaReading: combinedTrailingReading,
            clausesSnapshot: clauses,
            revision: clauseRevision
        )
    }

    /// 注目文節の読みを 1 文字伸ばす（`Shift + →`）。末尾や右隣が固定英字区間の場合は No-op（`nil`）。
    mutating func expandFocusedClause() -> ClauseResizePlan? {
        guard activeTransform == nil,
              presentationMode == .clause,
              clauses.indices.contains(focusedClauseIndex),
              focusedClauseIndex + 1 < clauses.count else {
            return nil
        }
        let target = clauses[focusedClauseIndex]
        let nextClause = clauses[focusedClauseIndex + 1]
        guard target.kind == .kana,
              nextClause.kind == .kana,
              let pulledChar = nextClause.reading.first else {
            return nil
        }

        let expandedReading = target.reading + String(pulledChar)
        let trailingRange = contiguousTrailingKanaRange(after: focusedClauseIndex)
        let combinedBefore = clauses[trailingRange].map(\.reading).joined()
        let remainingTrailing = String(combinedBefore.dropFirst())

        let newFocusedClause = ConversionClause(
            reading: expandedReading,
            originalSurface: expandedReading,
            kind: .kana,
            candidates: [ConversionCandidate(text: expandedReading, reading: expandedReading)],
            selectedIndex: 0,
            candidatesState: .loading
        )

        clauses[focusedClauseIndex] = newFocusedClause
        if remainingTrailing.isEmpty {
            clauses.removeSubrange(trailingRange)
        } else {
            let pendingTrailingClause = ConversionClause(
                reading: remainingTrailing,
                originalSurface: remainingTrailing,
                kind: .kana,
                candidates: [ConversionCandidate(text: remainingTrailing, reading: remainingTrailing)],
                selectedIndex: 0,
                candidatesState: .loading
            )
            clauses.replaceSubrange(trailingRange, with: [pendingTrailingClause])
        }

        presentationMode = .clause
        clauseRevision &+= 1

        return ClauseResizePlan(
            clauseIndex: focusedClauseIndex,
            focusedReading: expandedReading,
            trailingKanaReading: remainingTrailing.isEmpty ? nil : remainingTrailing,
            clausesSnapshot: clauses,
            revision: clauseRevision
        )
    }

    /// 文節伸縮後の非同期再変換・残余再分割結果を反映する。
    @discardableResult
    mutating func applyResizedClauses(
        focusedCandidates: [ConversionCandidate],
        trailingClauses: [ConversionClause],
        forClauseIndex clauseIndex: Int,
        focusedReading: String,
        trailingKanaReading: String?,
        revision: UInt64
    ) -> Bool {
        guard activeTransform == nil,
              revision == clauseRevision,
              clauseIndex == focusedClauseIndex,
              clauses.indices.contains(clauseIndex),
              clauses[clauseIndex].reading == focusedReading else {
            return false
        }

        let effectiveFocused = focusedCandidates.isEmpty
            ? [ConversionCandidate(text: focusedReading, reading: focusedReading)]
            : focusedCandidates
        let newPrimarySurface = effectiveFocused[0].text
        let existingTransform = clauses[clauseIndex].appliedTransform
        var updatedFocused = ConversionClause(
            reading: focusedReading,
            originalSurface: newPrimarySurface,
            kind: .kana,
            candidates: effectiveFocused,
            selectedIndex: 0,
            candidatesState: .loaded
        )
        if let existingTransform {
            updatedFocused.restoreAppliedTransform(existingTransform)
        }
        clauses[clauseIndex] = updatedFocused

        if let trailingKanaReading, !trailingKanaReading.isEmpty {
            let pendingIndex = clauseIndex + 1
            guard clauses.indices.contains(pendingIndex),
                  clauses[pendingIndex].reading == trailingKanaReading else {
                return true
            }

            let resolvedTrailing: [ConversionClause]
            if !trailingClauses.isEmpty,
               trailingClauses.map(\.reading).joined() == trailingKanaReading {
                resolvedTrailing = trailingClauses
            } else {
                resolvedTrailing = [
                    ConversionClause(
                        reading: trailingKanaReading,
                        originalSurface: trailingKanaReading,
                        kind: .kana,
                        candidates: [ConversionCandidate(text: trailingKanaReading, reading: trailingKanaReading)],
                        selectedIndex: 0,
                        candidatesState: .initialOnly
                    ),
                ]
            }
            clauses.replaceSubrange(pendingIndex..<(pendingIndex + 1), with: resolvedTrailing)
        }

        return true
    }

    /// `clauseIndex` の直後から次の `.alphanumeric` 手前（または配列末尾）までの連続かな文節範囲を返す。
    private func contiguousTrailingKanaRange(after clauseIndex: Int) -> Range<Int> {
        let start = clauseIndex + 1
        var end = start
        while end < clauses.count, clauses[end].kind == .kana {
            end += 1
        }
        return start..<end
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
