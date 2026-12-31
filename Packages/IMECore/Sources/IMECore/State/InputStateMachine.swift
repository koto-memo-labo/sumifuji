import Foundation

/// ステートマシンがコントローラ／UI側へ指示する副作用。
public enum InputEffect: Equatable, Sendable {
    /// 未確定文字列の表示を更新する（未確定入力・種別変換・旧互換変換経路）。
    case updateMarkedText(String)
    /// 文節ごとの太下線／細下線付き未確定文字列の表示を更新する。
    case updateMarkedClauses(MarkedTextPresentation)
    /// 確定文字列をアプリへ挿入する。
    case commitText(String)
    /// 未確定文字列を消去する。
    case clearMarkedText
    /// 変換エンジンへ初回一括変換の候補取得を要求する。
    case requestConversion(segments: [CompositionSegment])
    /// 変換エンジンへ注目文節の再変換または文節伸縮再分割を要求する。
    case requestClauseConversion(ClauseConversionRequest)
    /// 変換候補リストおよび選択インデックスの表示を更新する（旧互換経路）。
    case updateCandidates([ConversionCandidate], selectedIndex: Int)
    /// 注目文節の候補リストおよび表示アンカー（UTF-16 オフセット）を更新する。
    case updateClauseCandidates([ConversionCandidate], selectedIndex: Int, anchorUTF16Offset: Int)
    /// 候補ウィンドウを非表示にする（複数文節の初回変換直後・種別変換切替時など）。
    case hideCandidates
    /// 設定アプリの「ユーザー辞書」タブを直接開く（選択中語句のプリフィル導線）。
    case openUserDictionary
}

/// キーイベント処理の結果。
public enum InputAction: Equatable, Sendable {
    /// IME では消費せず、OS や対象アプリ側へイベントを透過する。
    case passThrough
    /// IME がイベントを消費し、指定された副作用を実行する。
    case handled([InputEffect])
}

/// 入力状態（4状態）を管理し、キーイベントに応じた状態遷移を行うステートマシン。
public struct InputStateMachine: Equatable, Sendable {
    /// 現在の入力状態。
    public private(set) var state: InputState
    /// 現在のショートカット設定（`settings.json` の変更に合わせて動的に更新可能）。
    public var shortcuts: ShortcutConfiguration
    /// 現在のセッションで適用中の入力構成（ローマ字入力 / かな入力）。
    public private(set) var inputConfiguration: InputConfiguration
    /// 未確定・変換中に届いた最新の入力構成（`idle` 復帰時に安全適用する）。
    private var pendingInputConfiguration: InputConfiguration?

    public init(
        state: InputState = .idle,
        shortcuts: ShortcutConfiguration = .default,
        inputConfiguration: InputConfiguration = .default
    ) {
        self.state = state
        self.shortcuts = shortcuts
        self.inputConfiguration = inputConfiguration
        self.pendingInputConfiguration = nil
    }

    /// ショートカット設定を更新する。
    public mutating func updateShortcuts(_ shortcuts: ShortcutConfiguration) {
        self.shortcuts = shortcuts
    }

    /// 入力構成を更新する。
    /// `idle` 状態であれば即座に反映し、未確定・変換中であればセッション整合性を保つため
    /// 保留して次の `idle` 遷移時に自動反映する。
    public mutating func updateInputConfiguration(_ configuration: InputConfiguration) {
        if state == .idle {
            inputConfiguration = configuration
            pendingInputConfiguration = nil
        } else if configuration == inputConfiguration {
            pendingInputConfiguration = nil
        } else {
            pendingInputConfiguration = configuration
        }
    }

    /// キーイベントを処理し、状態遷移と副作用を返す。
    @discardableResult
    public mutating func handle(_ event: KeyEvent) -> InputAction {
        applyPendingInputConfigurationIfIdle()

        // idle 状態では、設定されたカスタムショートカット判定を shouldPassThroughModifierEvent より先に行う。
        // これにより Option を含むカスタムキー（Ctrl+Option+D / Option+D 等）にも反応でき、
        // 未確定・変換中は従来どおりアプリ側へ透過する。
        if state == .idle,
           let shortcut = shortcuts.openUserDictionary,
           shortcut.matches(event) {
            return .handled([.openUserDictionary])
        }

        if shouldPassThroughModifierEvent(event) {
            return .passThrough
        }

        let action: InputAction
        switch state {
        case .idle:
            action = handleIdle(event)
        case .composingKana(let composition):
            action = handleComposingKana(event, composition: composition)
        case .composingAlphanumeric(let composition):
            action = handleComposingAlphanumeric(event, composition: composition)
        case .converting(let session):
            action = handleConverting(event, session: session)
        }

        applyPendingInputConfigurationIfIdle()
        return action
    }

    /// 変換エンジンから取得した候補リストを現在の変換セッションへ反映する（旧互換 API）。
    /// 通常の漢字変換（`converting` かつ `activeTransform == nil`）以外で呼ばれた場合は
    /// 種別変換中の表示を上書きしないよう安全に無視し、空の `.handled([])` を返す。
    @discardableResult
    public mutating func applyCandidates(_ candidates: [ConversionCandidate]) -> InputAction {
        guard case .converting(var session) = state, session.activeTransform == nil else {
            return .handled([])
        }
        session.updateCandidates(candidates)
        state = .converting(session)
        return .handled([
            .updateMarkedText(session.currentText),
            .updateCandidates(session.candidates, selectedIndex: session.selectedIndex),
        ])
    }

    /// 初回一括変換の文節分割結果を現在の変換セッションへ反映する。
    /// - 単一文節時: 初回から候補ウィンドウを表示する。
    /// - 複数文節時: 太下線＋細下線の一括表示のみ行い、候補ウィンドウは閉じたままにする（2 回目 `Space` / `↓` で開く）。
    @discardableResult
    public mutating func applyInitialConversion(_ result: InitialConversionResult) -> InputAction {
        guard case .converting(var session) = state, session.activeTransform == nil else {
            return .handled([])
        }
        session.applyInitialConversion(result)
        state = .converting(session)

        var effects: [InputEffect] = [
            .updateMarkedClauses(session.markedTextPresentation),
        ]
        if session.isCandidateListVisible {
            let focused = session.focusedClause
            effects.append(
                .updateClauseCandidates(
                    focused.candidates,
                    selectedIndex: focused.selectedIndex,
                    anchorUTF16Offset: session.anchorUTF16Offset
                )
            )
        } else {
            effects.append(.hideCandidates)
        }
        return .handled(effects)
    }

    /// 注目文節の非同期再変換（プリフェッチ・候補展開）の結果を反映する。
    /// 表示中の `surface` は変更せず、候補リストのみ更新する。
    @discardableResult
    public mutating func applyClauseCandidates(
        _ candidates: [ConversionCandidate],
        forClauseIndex clauseIndex: Int,
        reading: String,
        revision: UInt64
    ) -> InputAction {
        guard case .converting(var session) = state,
              session.applyClauseCandidates(
                  candidates,
                  forClauseIndex: clauseIndex,
                  reading: reading,
                  revision: revision
              ) else {
            return .handled([])
        }
        state = .converting(session)

        guard session.isCandidateListVisible, clauseIndex == session.focusedClauseIndex else {
            return .handled([])
        }
        let focused = session.focusedClause
        return .handled([
            .updateClauseCandidates(
                focused.candidates,
                selectedIndex: focused.selectedIndex,
                anchorUTF16Offset: session.anchorUTF16Offset
            ),
        ])
    }

    /// 文節伸縮（`Shift + ←` / `Shift + →`）後の非同期再変換・残余再分割結果を反映する。
    @discardableResult
    public mutating func applyResizedClauses(
        focusedCandidates: [ConversionCandidate],
        trailingClauses: [ConversionClause],
        forClauseIndex clauseIndex: Int,
        focusedReading: String,
        trailingKanaReading: String?,
        revision: UInt64
    ) -> InputAction {
        guard case .converting(var session) = state,
              session.applyResizedClauses(
                  focusedCandidates: focusedCandidates,
                  trailingClauses: trailingClauses,
                  forClauseIndex: clauseIndex,
                  focusedReading: focusedReading,
                  trailingKanaReading: trailingKanaReading,
                  revision: revision
              ) else {
            return .handled([])
        }
        state = .converting(session)

        var effects: [InputEffect] = [
            .updateMarkedClauses(session.markedTextPresentation),
        ]
        if session.isCandidateListVisible {
            let focused = session.focusedClause
            effects.append(
                .updateClauseCandidates(
                    focused.candidates,
                    selectedIndex: focused.selectedIndex,
                    anchorUTF16Offset: session.anchorUTF16Offset
                )
            )
        }
        return .handled(effects)
    }

    /// 状態を強制的に `idle` へリセットする（フォーカス喪失時などの安全復帰用）。
    public mutating func reset() {
        state = .idle
        applyPendingInputConfigurationIfIdle()
    }

    private mutating func applyPendingInputConfigurationIfIdle() {
        guard state == .idle, let pending = pendingInputConfiguration else {
            return
        }
        inputConfiguration = pending
        pendingInputConfiguration = nil
    }

    /// かな入力モード時にキーイベントから 1 打鍵単位を解決する。
    /// 特殊キー（Space / Enter / Esc / Backspace / 矢印 / ファンクションキー等）および
    /// Shift 以外の修飾キー併用時は `nil` を返す。
    private func resolveKanaModeUnit(for event: KeyEvent) -> RomajiOutputUnit? {
        guard inputConfiguration.inputMode == .kana,
              event.modifiers.subtracting(.shift).isEmpty else {
            return nil
        }

        let isShiftPressed = event.modifiers.contains(.shift)
        switch event.key {
        case .character(let text) where !text.isEmpty:
            if let keyCode = event.physicalKeyCode,
               let mapped = JISKanaMapper.map(
                   physicalKeyCode: keyCode,
                   isShiftPressed: isShiftPressed,
                   rawCharacters: text
               ) {
                return mapped
            }
            let outputText: String
            if inputConfiguration.numberWidthMode == .fullWidth {
                outputText = Self.convertASCIIDigitsToFullWidth(text)
            } else {
                outputText = text
            }
            return RomajiOutputUnit(kana: outputText, romaji: text)

        case .other:
            // JIS 固有キー（¥ / _）等で event.characters が空になっても物理キーコードから確実に解決する。
            guard let keyCode = event.physicalKeyCode,
                  let mapped = JISKanaMapper.map(
                      physicalKeyCode: keyCode,
                      isShiftPressed: isShiftPressed,
                      rawCharacters: nil
                  ) else {
                return nil
            }
            return mapped

        case .character, .space, .enter, .escape, .backspace,
             .upArrow, .downArrow, .leftArrow, .rightArrow,
             .functionKey:
            return nil
        }
    }

    /// 文字列内の ASCII 数字（`0-9`）のみ全角数字（`０-９`）へ変換し、記号やその他文字はそのまま維持する。
    private static func convertASCIIDigitsToFullWidth(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value >= 0x30 && value <= 0x39, let fullWidth = UnicodeScalar(value + 0xFEE0) {
                result.unicodeScalars.append(fullWidth)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    // MARK: - 修飾キーのパススルー・種別変換判定

    private func shouldPassThroughModifierEvent(_ event: KeyEvent) -> Bool {
        // Cmd / Option を含むショートカットは状態にかかわらず常にアプリ側へ透過する。
        if event.modifiers.contains(.command) || event.modifiers.contains(.option) {
            return true
        }

        // Ctrl を含むショートカットは、未入力時は常に透過する。
        // 未確定・変換中は Ctrl + J / K / L の種別変換のみ処理し、それ以外はすべて透過する。
        if event.modifiers.contains(.control) {
            if state != .idle, event.modifiers == .control, resolveTransformKind(for: event) != nil {
                return false
            }
            return true
        }

        return false
    }

    private func resolveTransformKind(for event: KeyEvent) -> TextTransformKind? {
        if event.modifiers.isEmpty {
            switch event.key {
            case .functionKey(6):
                return .hiragana
            case .functionKey(7):
                return .fullWidthKatakana
            case .functionKey(8):
                return .halfWidthKatakana
            case .functionKey(9):
                return .fullWidthAlphanumeric
            case .functionKey(10):
                return .halfWidthAlphanumeric
            default:
                return nil
            }
        }

        if event.modifiers == .control, case .character(let text) = event.key {
            switch text.lowercased() {
            case "j":
                return .hiragana
            case "k":
                return .fullWidthKatakana
            case "l":
                return .halfWidthAlphanumeric
            default:
                return nil
            }
        }

        return nil
    }

    // MARK: - 各状態のイベント処理

    private mutating func handleIdle(_ event: KeyEvent) -> InputAction {
        if inputConfiguration.inputMode == .kana {
            guard let unit = resolveKanaModeUnit(for: event) else {
                return .passThrough
            }
            var composition = KanaComposition(
                romajiBuffer: RomajiBuffer(table: inputConfiguration.romajiTable)
            )
            composition.appendKanaUnitWithMarkComposition(unit)
            state = .composingKana(composition)
            return .handled([.updateMarkedText(composition.displayText)])
        }

        switch event.key {
        case .character(let text) where !text.isEmpty:
            if event.isShiftAsciiLetter {
                let uppercased = text.uppercased()
                let composition = AlphanumericComposition(
                    prefixSegments: [],
                    alphanumericText: uppercased,
                    prefixEntries: []
                )
                state = .composingAlphanumeric(composition)
                return .handled([.updateMarkedText(composition.displayText)])
            }

            // Shift + 記号や通常文字はすべてかな未確定として開始する。
            var composition = KanaComposition(
                romajiBuffer: RomajiBuffer(table: inputConfiguration.romajiTable)
            )
            for character in text {
                composition.appendCharacter(character)
            }
            state = .composingKana(composition)
            return .handled([.updateMarkedText(composition.displayText)])

        case .character, .space, .enter, .escape, .backspace,
             .upArrow, .downArrow, .leftArrow, .rightArrow,
             .functionKey, .other:
            return .passThrough
        }
    }

    private mutating func handleComposingKana(
        _ event: KeyEvent,
        composition initialComposition: KanaComposition
    ) -> InputAction {
        var composition = initialComposition

        if let transformKind = resolveTransformKind(for: event) {
            composition.flushRomajiBuffer()
            return applyTextTransform(
                transformKind,
                fromEntries: composition.entries,
                segments: composition.segments,
                previousTransform: nil
            )
        }

        if inputConfiguration.inputMode == .kana,
           let unit = resolveKanaModeUnit(for: event) {
            composition.appendKanaUnitWithMarkComposition(unit)
            state = .composingKana(composition)
            return .handled([.updateMarkedText(composition.displayText)])
        }

        switch event.key {
        case .character(let text) where !text.isEmpty:
            if event.isShiftAsciiLetter {
                // 未変換のローマ字（末尾 n → ん、その他の未変換子音はそのまま）を確定側へ退避してから一時英数へ移行する。
                composition.flushRomajiBuffer()
                let uppercased = text.uppercased()
                let alphaComposition = AlphanumericComposition(
                    prefixSegments: composition.segments,
                    alphanumericText: uppercased,
                    prefixEntries: composition.entries
                )
                state = .composingAlphanumeric(alphaComposition)
                return .handled([.updateMarkedText(alphaComposition.displayText)])
            }

            // Shift + 記号や通常文字は一時英数へ移行せず、かな未確定のまま処理する。
            for character in text {
                composition.appendCharacter(character)
            }
            state = .composingKana(composition)
            return .handled([.updateMarkedText(composition.displayText)])

        case .backspace:
            composition.deleteLast()
            if composition.isEmpty {
                state = .idle
                return .handled([.clearMarkedText])
            }
            state = .composingKana(composition)
            return .handled([.updateMarkedText(composition.displayText)])

        case .enter:
            composition.flushRomajiBuffer()
            let committed = composition.displayText
            state = .idle
            return .handled([.commitText(committed)])

        case .escape:
            state = .idle
            return .handled([.clearMarkedText])

        case .space:
            composition.flushRomajiBuffer()
            return beginConversion(from: composition.segments, entries: composition.entries)

        case .character, .upArrow, .downArrow, .leftArrow, .rightArrow, .functionKey, .other:
            return .passThrough
        }
    }

    private mutating func handleComposingAlphanumeric(
        _ event: KeyEvent,
        composition initialComposition: AlphanumericComposition
    ) -> InputAction {
        var composition = initialComposition

        if let transformKind = resolveTransformKind(for: event) {
            return applyTextTransform(
                transformKind,
                fromEntries: composition.allEntries,
                segments: composition.allSegments,
                previousTransform: nil
            )
        }

        switch event.key {
        case .character(let text) where !text.isEmpty:
            let appended = event.isShiftAsciiLetter ? text.uppercased() : text
            composition.alphanumericText.append(appended)
            state = .composingAlphanumeric(composition)
            return .handled([.updateMarkedText(composition.displayText)])

        case .backspace:
            if !composition.alphanumericText.isEmpty {
                composition.alphanumericText.removeLast()
            }
            if composition.alphanumericText.isEmpty {
                if composition.prefixSegments.isEmpty {
                    state = .idle
                    return .handled([.clearMarkedText])
                }
                let kanaComposition = KanaComposition(
                    segments: composition.prefixSegments,
                    romajiBuffer: RomajiBuffer(table: inputConfiguration.romajiTable),
                    entries: composition.prefixEntries
                )
                state = .composingKana(kanaComposition)
                return .handled([.updateMarkedText(kanaComposition.displayText)])
            }
            state = .composingAlphanumeric(composition)
            return .handled([.updateMarkedText(composition.displayText)])

        case .enter:
            let committed = composition.displayText
            state = .idle
            return .handled([.commitText(committed)])

        case .escape:
            state = .idle
            return .handled([.clearMarkedText])

        case .space:
            return beginConversion(from: composition.allSegments, entries: composition.allEntries)

        case .character, .upArrow, .downArrow, .leftArrow, .rightArrow, .functionKey, .other:
            return .passThrough
        }
    }

    private mutating func handleConverting(
        _ event: KeyEvent,
        session initialSession: ConversionSession
    ) -> InputAction {
        var session = initialSession

        if let transformKind = resolveTransformKind(for: event) {
            if session.presentationMode == .clause && session.activeTransform == nil {
                return applyClauseTextTransform(transformKind, session: &session)
            }
            return applyTextTransform(
                transformKind,
                fromEntries: session.originalEntries,
                segments: session.originalSegments,
                previousTransform: session.activeTransform
            )
        }

        switch event.key {
        case .space:
            // 種別変換中に Space を押した場合は、元の未確定文字列から通常の漢字変換へ切り替える。
            if session.activeTransform != nil {
                return beginConversion(
                    from: session.originalSegments,
                    entries: session.originalEntries
                )
            }
            return handleCandidateNavigation(
                direction: event.modifiers.contains(.shift) ? .previous : .next,
                session: &session
            )

        case .downArrow:
            if session.activeTransform != nil {
                return .handled([])
            }
            return handleCandidateNavigation(direction: .next, session: &session)

        case .upArrow:
            if session.activeTransform != nil {
                return .handled([])
            }
            return handleCandidateNavigation(direction: .previous, session: &session)

        case .leftArrow:
            if session.activeTransform != nil {
                return .handled([])
            }
            if event.modifiers == .shift {
                return handleClauseResize(direction: .shrink, session: &session)
            }
            if event.modifiers.isEmpty {
                return handleClauseFocusMove(direction: .left, session: &session)
            }
            return .passThrough

        case .rightArrow:
            if session.activeTransform != nil {
                return .handled([])
            }
            if event.modifiers == .shift {
                return handleClauseResize(direction: .expand, session: &session)
            }
            if event.modifiers.isEmpty {
                return handleClauseFocusMove(direction: .right, session: &session)
            }
            return .passThrough

        case .enter:
            let committed = session.currentText
            state = .idle
            return .handled([.commitText(committed)])

        case .escape:
            let kanaComposition = KanaComposition(
                segments: session.originalSegments,
                romajiBuffer: RomajiBuffer(table: inputConfiguration.romajiTable),
                entries: session.originalEntries
            )
            state = .composingKana(kanaComposition)
            return .handled([.updateMarkedText(kanaComposition.displayText)])

        case .backspace:
            var kanaComposition = KanaComposition(
                segments: session.originalSegments,
                romajiBuffer: RomajiBuffer(table: inputConfiguration.romajiTable),
                entries: session.originalEntries
            )
            kanaComposition.deleteLast()
            if kanaComposition.isEmpty {
                state = .idle
                return .handled([.clearMarkedText])
            }
            state = .composingKana(kanaComposition)
            return .handled([.updateMarkedText(kanaComposition.displayText)])

        case .character(let text) where !text.isEmpty:
            // 変換中に次の文字が入力された場合は、現在の選択候補を確定してから新規入力を開始する。
            let committed = session.currentText
            state = .idle
            applyPendingInputConfigurationIfIdle()
            let nextAction = handle(event)
            switch nextAction {
            case .handled(let nextEffects):
                return .handled([.commitText(committed)] + nextEffects)
            case .passThrough:
                return .handled([.commitText(committed)])
            }

        case .other:
            // かな入力中に JIS 固有キー（¥ / _）等で characters が空だった場合も確定後に新規入力を開始する。
            let effectiveNextMode = pendingInputConfiguration?.inputMode ?? inputConfiguration.inputMode
            if effectiveNextMode == .kana,
               event.modifiers.subtracting(.shift).isEmpty,
               let keyCode = event.physicalKeyCode,
               JISKanaMapper.contains(physicalKeyCode: keyCode) {
                let committed = session.currentText
                state = .idle
                applyPendingInputConfigurationIfIdle()
                let nextAction = handle(event)
                switch nextAction {
                case .handled(let nextEffects):
                    return .handled([.commitText(committed)] + nextEffects)
                case .passThrough:
                    return .handled([.commitText(committed)])
                }
            }
            return .passThrough

        case .character, .functionKey:
            return .passThrough
        }
    }

    private enum CandidateNavigationDirection {
        case next
        case previous
    }

    private enum ClauseFocusDirection {
        case left
        case right
    }

    private enum ClauseResizeDirection {
        case shrink
        case expand
    }

    private mutating func handleCandidateNavigation(
        direction: CandidateNavigationDirection,
        session: inout ConversionSession
    ) -> InputAction {
        // 初回一括変換の非同期結果到着前は仮候補ウィンドウを出さず待機する。
        if session.isAwaitingInitialConversion {
            return .handled([])
        }

        if session.presentationMode == .legacy {
            switch direction {
            case .next:
                session.selectNext()
            case .previous:
                session.selectPrevious()
            }
            state = .converting(session)
            return .handled([
                .updateMarkedText(session.currentText),
                .updateCandidates(session.candidates, selectedIndex: session.selectedIndex),
            ])
        }

        let clearedClauseTransform = session.clearFocusedClauseTransform()

        // 複数文節の初回一括表示直後や文節種別変換の解除直後など、候補ウィンドウが閉じている場合は
        // 選択インデックスを進めずに注目文節の候補ウィンドウを開く。
        if clearedClauseTransform || !session.isCandidateListVisible {
            session.showCandidateList()
            var effects: [InputEffect] = []
            let focused = session.focusedClause
            if focused.kind == .kana && focused.candidatesState == .initialOnly {
                session.markFocusedClauseLoading()
                effects.append(
                    .requestClauseConversion(
                        .reconvertFocusedClause(
                            clauseIndex: session.focusedClauseIndex,
                            reading: focused.reading,
                            clauses: session.clauses,
                            revision: session.clauseRevision
                        )
                    )
                )
            }
            if clearedClauseTransform {
                effects.append(.updateMarkedClauses(session.markedTextPresentation))
            }
            let updatedFocused = session.focusedClause
            effects.append(
                .updateClauseCandidates(
                    updatedFocused.candidates,
                    selectedIndex: updatedFocused.selectedIndex,
                    anchorUTF16Offset: session.anchorUTF16Offset
                )
            )
            state = .converting(session)
            return .handled(effects)
        }

        switch direction {
        case .next:
            session.selectNext()
        case .previous:
            session.selectPrevious()
        }
        state = .converting(session)
        let focused = session.focusedClause
        return .handled([
            .updateMarkedClauses(session.markedTextPresentation),
            .updateClauseCandidates(
                focused.candidates,
                selectedIndex: focused.selectedIndex,
                anchorUTF16Offset: session.anchorUTF16Offset
            ),
        ])
    }

    private mutating func handleClauseFocusMove(
        direction: ClauseFocusDirection,
        session: inout ConversionSession
    ) -> InputAction {
        let moved: Bool
        switch direction {
        case .left:
            moved = session.moveFocusLeft()
        case .right:
            moved = session.moveFocusRight()
        }
        guard moved else {
            return .handled([])
        }

        var effects: [InputEffect] = []
        let focused = session.focusedClause
        // 判断 1（案 A）: 未取得文節（.initialOnly）へ移動した直後にバックグラウンド再変換（候補プリフェッチ）を開始する。
        if focused.kind == .kana && focused.candidatesState == .initialOnly {
            session.markFocusedClauseLoading()
            effects.append(
                .requestClauseConversion(
                    .reconvertFocusedClause(
                        clauseIndex: session.focusedClauseIndex,
                        reading: focused.reading,
                        clauses: session.clauses,
                        revision: session.clauseRevision
                    )
                )
            )
        }

        effects.append(.updateMarkedClauses(session.markedTextPresentation))

        if session.isCandidateListVisible {
            let updatedFocused = session.focusedClause
            effects.append(
                .updateClauseCandidates(
                    updatedFocused.candidates,
                    selectedIndex: updatedFocused.selectedIndex,
                    anchorUTF16Offset: session.anchorUTF16Offset
                )
            )
        }

        state = .converting(session)
        return .handled(effects)
    }

    private mutating func handleClauseResize(
        direction: ClauseResizeDirection,
        session: inout ConversionSession
    ) -> InputAction {
        let plan: ConversionSession.ClauseResizePlan?
        switch direction {
        case .shrink:
            plan = session.shrinkFocusedClause()
        case .expand:
            plan = session.expandFocusedClause()
        }
        guard let plan else {
            return .handled([])
        }

        state = .converting(session)
        var effects: [InputEffect] = [
            .requestClauseConversion(
                .resizeClause(
                    clauseIndex: plan.clauseIndex,
                    focusedReading: plan.focusedReading,
                    trailingKanaReading: plan.trailingKanaReading,
                    clausesSnapshot: plan.clausesSnapshot,
                    revision: plan.revision
                )
            ),
            .updateMarkedClauses(session.markedTextPresentation),
        ]

        if session.isCandidateListVisible {
            let focused = session.focusedClause
            effects.append(
                .updateClauseCandidates(
                    focused.candidates,
                    selectedIndex: focused.selectedIndex,
                    anchorUTF16Offset: session.anchorUTF16Offset
                )
            )
        }

        return .handled(effects)
    }

    private mutating func beginConversion(
        from segments: [CompositionSegment],
        entries: [CompositionEntry]
    ) -> InputAction {
        let reading = segments.joinedText
        guard !reading.isEmpty else {
            state = .idle
            return .handled([.clearMarkedText])
        }
        let initialCandidate = ConversionCandidate(text: reading, reading: reading)
        let session = ConversionSession(
            originalSegments: segments,
            candidates: [initialCandidate],
            selectedIndex: 0,
            originalEntries: entries,
            activeTransform: nil,
            isCandidateListVisible: false
        )
        state = .converting(session)
        return .handled([
            .requestConversion(segments: segments),
            .updateMarkedText(session.currentText),
        ])
    }

    private mutating func applyClauseTextTransform(
        _ kind: TextTransformKind,
        session: inout ConversionSession
    ) -> InputAction {
        guard session.applyFocusedClauseTransform(kind: kind) != nil else {
            return .handled([])
        }
        state = .converting(session)
        return .handled([
            .updateMarkedClauses(session.markedTextPresentation),
            .hideCandidates,
        ])
    }

    private mutating func applyTextTransform(
        _ kind: TextTransformKind,
        fromEntries entries: [CompositionEntry],
        segments: [CompositionSegment],
        previousTransform: ActiveTransform?
    ) -> InputAction {
        let reading = segments.joinedText
        guard !reading.isEmpty else {
            state = .idle
            return .handled([.clearMarkedText])
        }

        let nextCaseMode = CharacterTransformer.nextAlphanumericCaseMode(
            for: entries.rawText,
            kind: kind,
            after: previousTransform
        )

        let transformed = CharacterTransformer.transform(
            entries: entries,
            kind: kind,
            caseMode: nextCaseMode
        )
        let candidate = ConversionCandidate(text: transformed, reading: reading)
        let session = ConversionSession(
            originalSegments: segments,
            candidates: [candidate],
            selectedIndex: 0,
            originalEntries: entries,
            activeTransform: ActiveTransform(kind: kind, caseMode: nextCaseMode)
        )
        state = .converting(session)
        return .handled([
            .updateMarkedText(transformed),
            .hideCandidates,
        ])
    }
}
