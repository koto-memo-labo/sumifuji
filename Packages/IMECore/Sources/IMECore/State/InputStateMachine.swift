import Foundation

/// ステートマシンがコントローラ／UI側へ指示する副作用。
public enum InputEffect: Equatable, Sendable {
    /// 未確定文字列の表示を更新する。
    case updateMarkedText(String)
    /// 確定文字列をアプリへ挿入する。
    case commitText(String)
    /// 未確定文字列を消去する。
    case clearMarkedText
    /// 変換エンジンへ候補取得を要求する。
    case requestConversion(segments: [CompositionSegment])
    /// 変換候補リストおよび選択インデックスの表示を更新する。
    case updateCandidates([ConversionCandidate], selectedIndex: Int)
    /// 候補ウィンドウを非表示にする（種別変換切替時など）。
    case hideCandidates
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

    public init(state: InputState = .idle) {
        self.state = state
    }

    /// キーイベントを処理し、状態遷移と副作用を返す。
    @discardableResult
    public mutating func handle(_ event: KeyEvent) -> InputAction {
        if shouldPassThroughModifierEvent(event) {
            return .passThrough
        }

        switch state {
        case .idle:
            return handleIdle(event)
        case .composingKana(let composition):
            return handleComposingKana(event, composition: composition)
        case .composingAlphanumeric(let composition):
            return handleComposingAlphanumeric(event, composition: composition)
        case .converting(let session):
            return handleConverting(event, session: session)
        }
    }

    /// 変換エンジンから取得した候補リストを現在の変換セッションへ反映する。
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

    /// 状態を強制的に `idle` へリセットする（フォーカス喪失時などの安全復帰用）。
    public mutating func reset() {
        state = .idle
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
            var composition = KanaComposition()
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
                    romajiBuffer: RomajiBuffer(),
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
            if event.modifiers.contains(.shift) {
                session.selectPrevious()
            } else {
                session.selectNext()
            }
            state = .converting(session)
            return .handled([
                .updateMarkedText(session.currentText),
                .updateCandidates(session.candidates, selectedIndex: session.selectedIndex),
            ])

        case .downArrow:
            if session.activeTransform != nil {
                return .handled([])
            }
            session.selectNext()
            state = .converting(session)
            return .handled([
                .updateMarkedText(session.currentText),
                .updateCandidates(session.candidates, selectedIndex: session.selectedIndex),
            ])

        case .upArrow:
            if session.activeTransform != nil {
                return .handled([])
            }
            session.selectPrevious()
            state = .converting(session)
            return .handled([
                .updateMarkedText(session.currentText),
                .updateCandidates(session.candidates, selectedIndex: session.selectedIndex),
            ])

        case .enter:
            let committed = session.currentText
            state = .idle
            return .handled([.commitText(committed)])

        case .escape:
            let kanaComposition = KanaComposition(
                segments: session.originalSegments,
                romajiBuffer: RomajiBuffer(),
                entries: session.originalEntries
            )
            state = .composingKana(kanaComposition)
            return .handled([.updateMarkedText(kanaComposition.displayText)])

        case .backspace:
            var kanaComposition = KanaComposition(
                segments: session.originalSegments,
                romajiBuffer: RomajiBuffer(),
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
            let nextAction = handle(event)
            switch nextAction {
            case .handled(let nextEffects):
                return .handled([.commitText(committed)] + nextEffects)
            case .passThrough:
                return .handled([.commitText(committed)])
            }

        case .character, .leftArrow, .rightArrow, .functionKey, .other:
            return .passThrough
        }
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
            activeTransform: nil
        )
        state = .converting(session)
        return .handled([
            .requestConversion(segments: segments),
            .updateMarkedText(session.currentText),
            .updateCandidates(session.candidates, selectedIndex: session.selectedIndex),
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

        let isAlphanumericToggle = (kind == .fullWidthAlphanumeric || kind == .halfWidthAlphanumeric)
        let nextCaseMode: AlphanumericCaseMode
        if let previousTransform, previousTransform.kind == kind, isAlphanumericToggle {
            nextCaseMode = previousTransform.caseMode.next()
        } else {
            nextCaseMode = .lowercase
        }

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
