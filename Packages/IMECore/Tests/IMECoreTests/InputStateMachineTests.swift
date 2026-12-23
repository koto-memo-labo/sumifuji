import Testing
@testable import IMECore

@Suite("入力状態ステートマシンのテスト")
struct InputStateMachineTests {
    @Test("基本的なかな入力と Enter 確定")
    func basicKanaCompositionAndCommit() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")

        #expect(sm.state.displayText == "きょうは")
        if case .composingKana(let composition) = sm.state {
            #expect(composition.segments == [.kana("きょうは")])
            #expect(composition.romajiBuffer.isEmpty)
        } else {
            Issue.record("composingKana 状態であるべき")
        }

        let action = sm.handle(KeyEvent(key: .enter))
        #expect(action == .handled([.commitText("きょうは")]))
        #expect(sm.state == .idle)
    }

    @Test("Google日本語入力準拠: かな未確定途中の Shift + 英字で一時英数へ移行")
    func shiftAlphaMidKanaComposition() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")

        // Shift + G で一時英数へ移行
        let shiftG = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        #expect(shiftG == .handled([.updateMarkedText("きょうはG")]))
        if case .composingAlphanumeric(let alpha) = sm.state {
            #expect(alpha.prefixSegments == [.kana("きょうは")])
            #expect(alpha.alphanumericText == "G")
        } else {
            Issue.record("composingAlphanumeric 状態であるべき")
        }

        // 続けて itHub を入力
        sm.typeCharacters("it")
        _ = sm.handle(KeyEvent(key: .character("H"), modifiers: .shift))
        sm.typeCharacters("ub")

        #expect(sm.state.displayText == "きょうはGitHub")

        // Enter でそのまま確定して idle へ
        let enterAction = sm.handle(KeyEvent(key: .enter))
        #expect(enterAction == .handled([.commitText("きょうはGitHub")]))
        #expect(sm.state == .idle)
    }

    @Test("未確定末尾に n がある状態での Shift + 英字は n を「ん」に確定してから移行")
    func shiftAlphaAfterTrailingN() {
        var sm = InputStateMachine()
        sm.typeCharacters("nihon")
        #expect(sm.state.displayText == "にほn")

        let action = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        #expect(action == .handled([.updateMarkedText("にほんG")]))
        if case .composingAlphanumeric(let alpha) = sm.state {
            #expect(alpha.prefixSegments == [.kana("にほん")])
            #expect(alpha.alphanumericText == "G")
        } else {
            Issue.record("composingAlphanumeric 状態であるべき")
        }
    }

    @Test("idle 状態からの Shift + 英字と数字・記号混在の一時英数入力")
    func shiftAlphaFromIdleWithDigitsAndSymbols() {
        var sm = InputStateMachine()
        let first = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        #expect(first == .handled([.updateMarkedText("G")]))

        _ = sm.handle(KeyEvent(key: .character("P"), modifiers: .shift))
        _ = sm.handle(KeyEvent(key: .character("T"), modifiers: .shift))
        sm.typeCharacters("-4")
        _ = sm.handle(KeyEvent(key: .character("_"), modifiers: .shift))
        sm.typeCharacters("ok")

        #expect(sm.state.displayText == "GPT-4_ok")
        if case .composingAlphanumeric(let alpha) = sm.state {
            #expect(alpha.prefixSegments.isEmpty)
            #expect(alpha.alphanumericText == "GPT-4_ok")
        } else {
            Issue.record("composingAlphanumeric 状態であるべき")
        }
    }

    @Test("Shift + 記号は idle / composingKana いずれでも一時英数へ移行せず composingKana として扱う")
    func shiftSymbolDoesNotEnterAlphanumeric() {
        // idle からの Shift + 記号は composingKana（未確定）になる
        var idleSM = InputStateMachine()
        let exclamation = idleSM.handle(KeyEvent(key: .character("!"), modifiers: .shift))
        #expect(exclamation == .handled([.updateMarkedText("!")]))
        if case .composingKana(let composition) = idleSM.state {
            #expect(composition.displayText == "!")
        } else {
            Issue.record("idle からの Shift + 記号は composingKana 状態であるべき")
        }

        // composingKana 途中の Shift + 記号（(, ? など）も composingKana のまま
        var kanaSM = InputStateMachine()
        kanaSM.typeCharacters("a")
        let openParen = kanaSM.handle(KeyEvent(key: .character("("), modifiers: .shift))
        #expect(openParen == .handled([.updateMarkedText("あ(")]))
        let question = kanaSM.handle(KeyEvent(key: .character("?"), modifiers: .shift))
        #expect(question == .handled([.updateMarkedText("あ(?")]))
        if case .composingKana(let composition) = kanaSM.state {
            #expect(composition.displayText == "あ(?")
        } else {
            Issue.record("composingKana 途中の Shift + 記号は composingKana のままであるべき")
        }
    }

    @Test("Backspace で一時英数部分をすべて消し切った際にかな未確定へ復帰する")
    func backspaceReturnsFromAlphanumericToKana() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")
        _ = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        sm.typeCharacters("o")
        #expect(sm.state.displayText == "きょうはGo")

        // 1文字削除ではまだ composingAlphanumeric のまま
        let bs1 = sm.handle(KeyEvent(key: .backspace))
        #expect(bs1 == .handled([.updateMarkedText("きょうはG")]))
        if case .composingAlphanumeric = sm.state {
            // 期待通り
        } else {
            Issue.record("まだ英字が残っているため composingAlphanumeric のままであるべき")
        }

        // 英字の最後の1文字を消すと composingKana へ復帰
        let bs2 = sm.handle(KeyEvent(key: .backspace))
        #expect(bs2 == .handled([.updateMarkedText("きょうは")]))
        if case .composingKana(let composition) = sm.state {
            #expect(composition.displayText == "きょうは")
        } else {
            Issue.record("英字を消し切ったため composingKana に復帰するべき")
        }

        // 復帰後にローマ字を入力するとかな変換される
        let nextKana = sm.handle(KeyEvent(key: .character("a")))
        #expect(nextKana == .handled([.updateMarkedText("きょうはあ")]))
    }

    @Test("idle から開始した一時英数を Backspace で全消去すると idle へ復帰する")
    func backspaceClearsStandaloneAlphanumericToIdle() {
        var sm = InputStateMachine()
        _ = sm.handle(KeyEvent(key: .character("A"), modifiers: .shift))
        #expect(sm.state.displayText == "A")

        let bs = sm.handle(KeyEvent(key: .backspace))
        #expect(bs == .handled([.clearMarkedText]))
        #expect(sm.state == .idle)
    }

    @Test("composingKana の Backspace はローマ字バッファを優先削除し空で idle へ戻る")
    func backspaceInComposingKana() {
        var sm = InputStateMachine()
        sm.typeCharacters("ak")
        #expect(sm.state.displayText == "あk")

        // まずローマ字バッファの k が消える
        let bs1 = sm.handle(KeyEvent(key: .backspace))
        #expect(bs1 == .handled([.updateMarkedText("あ")]))

        // 次にかなの「あ」が消えて idle へ
        let bs2 = sm.handle(KeyEvent(key: .backspace))
        #expect(bs2 == .handled([.clearMarkedText]))
        #expect(sm.state == .idle)
    }

    @Test("未変換子音（n 以外）を残した状態での Enter 確定と Space 変換開始")
    func trailingUnconvertedConsonantOnEnterAndSpace() {
        // Enter 確定: k を消さずに末尾へ残して確定
        var enterSM = InputStateMachine()
        enterSM.typeCharacters("ak")
        let commitAction = enterSM.handle(KeyEvent(key: .enter))
        #expect(commitAction == .handled([.commitText("あk")]))
        #expect(enterSM.state == .idle)

        // Space 変換開始: k を消さずに末尾へ残して変換へ渡す
        var spaceSM = InputStateMachine()
        spaceSM.typeCharacters("ak")
        let convertAction = spaceSM.handle(KeyEvent(key: .space))
        let expectedSegments: [CompositionSegment] = [.kana("あk")]
        let expectedCandidate = ConversionCandidate(text: "あk", reading: "あk")
        #expect(
            convertAction == .handled([
                .requestConversion(segments: expectedSegments),
                .updateMarkedText("あk"),
                .updateCandidates([expectedCandidate], selectedIndex: 0),
            ])
        )
        if case .converting(let session) = spaceSM.state {
            #expect(session.originalSegments == expectedSegments)
            #expect(session.currentText == "あk")
        } else {
            Issue.record("converting 状態であるべき")
        }
    }

    @Test("末尾 n の状態での Enter 確定と Space 変換開始は「ん」に確定される")
    func trailingNOnEnterAndSpace() {
        var enterSM = InputStateMachine()
        enterSM.typeCharacters("nihon")
        #expect(enterSM.handle(KeyEvent(key: .enter)) == .handled([.commitText("にほん")]))

        var spaceSM = InputStateMachine()
        spaceSM.typeCharacters("nihon")
        _ = spaceSM.handle(KeyEvent(key: .space))
        if case .converting(let session) = spaceSM.state {
            #expect(session.originalText == "にほん")
        } else {
            Issue.record("converting 状態であるべき")
        }
    }

    @Test("Esc によるキャンセル遷移（composingKana / composingAlphanumeric / converting）")
    func escapeTransitions() {
        // composingKana → idle
        var kanaSM = InputStateMachine()
        kanaSM.typeCharacters("kyou")
        #expect(kanaSM.handle(KeyEvent(key: .escape)) == .handled([.clearMarkedText]))
        #expect(kanaSM.state == .idle)

        // composingAlphanumeric → idle
        var alphaSM = InputStateMachine()
        alphaSM.typeCharacters("kyou")
        _ = alphaSM.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        #expect(alphaSM.handle(KeyEvent(key: .escape)) == .handled([.clearMarkedText]))
        #expect(alphaSM.state == .idle)

        // converting → composingKana（元の未確定文字列を復元）
        var convertSM = InputStateMachine()
        convertSM.typeCharacters("kyouha")
        _ = convertSM.handle(KeyEvent(key: .space))
        _ = convertSM.applyCandidates([
            ConversionCandidate(text: "今日は", reading: "きょうは"),
            ConversionCandidate(text: "きょうは", reading: "きょうは"),
        ])
        let escAction = convertSM.handle(KeyEvent(key: .escape))
        #expect(escAction == .handled([.updateMarkedText("きょうは")]))
        if case .composingKana(let composition) = convertSM.state {
            #expect(composition.displayText == "きょうは")
        } else {
            Issue.record("converting から Esc で composingKana に戻るべき")
        }
    }

    @Test("converting 状態の受け皿: 候補適用・前後移動・確定・Backspace・空候補フォールバック")
    func convertingStateTransitions() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")
        _ = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        sm.typeCharacters("it")

        // composingAlphanumeric から Space で converting へ遷移しセグメント構造を保持
        let spaceAction = sm.handle(KeyEvent(key: .space))
        let expectedSegments: [CompositionSegment] = [.kana("きょうは"), .alphanumeric("Git")]
        let fallbackCandidate = ConversionCandidate(text: "きょうはGit", reading: "きょうはGit")
        #expect(
            spaceAction == .handled([
                .requestConversion(segments: expectedSegments),
                .updateMarkedText("きょうはGit"),
                .updateCandidates([fallbackCandidate], selectedIndex: 0),
            ])
        )

        // 外部変換エンジンから候補を適用
        let candidates = [
            ConversionCandidate(text: "今日はGit", reading: "きょうはGit"),
            ConversionCandidate(text: "京はGit", reading: "きょうはGit"),
            ConversionCandidate(text: "きょうはGit", reading: "きょうはGit"),
        ]
        let applied = sm.applyCandidates(candidates)
        #expect(
            applied == .handled([
                .updateMarkedText("今日はGit"),
                .updateCandidates(candidates, selectedIndex: 0),
            ])
        )

        // Space / 下矢印で次候補へ移動し末尾から先頭へ巡回
        _ = sm.handle(KeyEvent(key: .space))
        #expect(sm.state.displayText == "京はGit")
        _ = sm.handle(KeyEvent(key: .downArrow))
        #expect(sm.state.displayText == "きょうはGit")
        _ = sm.handle(KeyEvent(key: .space))
        #expect(sm.state.displayText == "今日はGit")

        // Shift + Space / 上矢印で前候補へ移動（先頭から末尾へ巡回）
        _ = sm.handle(KeyEvent(key: .space, modifiers: .shift))
        #expect(sm.state.displayText == "きょうはGit")
        _ = sm.handle(KeyEvent(key: .upArrow))
        #expect(sm.state.displayText == "京はGit")

        // 空候補が適用されても元文字列へ安全フォールバックする
        _ = sm.applyCandidates([])
        #expect(sm.state.displayText == "きょうはGit")

        // converting 中の Backspace は変換をキャンセルして末尾1文字削除
        let bsAction = sm.handle(KeyEvent(key: .backspace))
        #expect(bsAction == .handled([.updateMarkedText("きょうはGi")]))
        if case .composingKana(let composition) = sm.state {
            #expect(composition.displayText == "きょうはGi")
        } else {
            Issue.record("converting での Backspace は composingKana へ戻るべき")
        }
    }

    @Test("converting 中に文字を追加入力すると選択中候補を確定して新規入力を開始する")
    func typingWhileConvertingCommitsAndStartsNext() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyou")
        _ = sm.handle(KeyEvent(key: .space))
        _ = sm.applyCandidates([ConversionCandidate(text: "今日", reading: "きょう")])

        let action = sm.handle(KeyEvent(key: .character("a")))
        #expect(action == .handled([.commitText("今日"), .updateMarkedText("あ")]))
        if case .composingKana(let composition) = sm.state {
            #expect(composition.displayText == "あ")
        } else {
            Issue.record("新規のかな未確定へ遷移するべき")
        }
    }

    @Test("修飾キーおよび idle 時の制御キーは確実にアプリ側へパススルーする")
    func passThroughShortcutsAndIdleControlKeys() {
        var sm = InputStateMachine()

        // idle 状態での制御キーはすべてパススルー
        #expect(sm.handle(KeyEvent(key: .space)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .enter)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .escape)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .backspace)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .upArrow)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .downArrow)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .leftArrow)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .rightArrow)) == .passThrough)

        // idle 状態での Cmd / Ctrl / Option はパススルー
        #expect(sm.handle(KeyEvent(key: .character("c"), modifiers: .command)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("t"), modifiers: .command)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("c"), modifiers: .control)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("a"), modifiers: .option)) == .passThrough)

        // 未確定状態でも Cmd / Option / 未割り当て Ctrl はパススルーし状態を壊さない
        sm.typeCharacters("a")
        #expect(sm.handle(KeyEvent(key: .character("c"), modifiers: .command)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("w"), modifiers: .command)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("x"), modifiers: .control)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("a"), modifiers: .option)) == .passThrough)
        #expect(sm.state.displayText == "あ")
    }
}
