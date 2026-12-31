import SumiFujiStorage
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

    @Test("Shift + 記号は idle / composingKana いずれでも一時英数へ移行せず composingKana として全角記号化する")
    func shiftSymbolDoesNotEnterAlphanumeric() {
        // idle からの Shift + 記号は composingKana（未確定）になり既定全角記号へ変換される
        var idleSM = InputStateMachine()
        let exclamation = idleSM.handle(KeyEvent(key: .character("!"), modifiers: .shift))
        #expect(exclamation == .handled([.updateMarkedText("！")]))
        if case .composingKana(let composition) = idleSM.state {
            #expect(composition.displayText == "！")
        } else {
            Issue.record("idle からの Shift + 記号は composingKana 状態であるべき")
        }

        // composingKana 途中の Shift + 記号（(, ? など）も composingKana のまま既定全角記号へ変換される
        var kanaSM = InputStateMachine()
        kanaSM.typeCharacters("a")
        let openParen = kanaSM.handle(KeyEvent(key: .character("("), modifiers: .shift))
        #expect(openParen == .handled([.updateMarkedText("あ（")]))
        let question = kanaSM.handle(KeyEvent(key: .character("?"), modifiers: .shift))
        #expect(question == .handled([.updateMarkedText("あ（？")]))
        if case .composingKana(let composition) = kanaSM.state {
            #expect(composition.displayText == "あ（？")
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

        // Space 変換開始: k を消さずに末尾へ残して変換へ渡す（初回変換到着まで仮候補ウィンドウは出さない）
        var spaceSM = InputStateMachine()
        spaceSM.typeCharacters("ak")
        let convertAction = spaceSM.handle(KeyEvent(key: .space))
        let expectedSegments: [CompositionSegment] = [.kana("あk")]
        #expect(
            convertAction == .handled([
                .requestConversion(segments: expectedSegments),
                .updateMarkedText("あk"),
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
        #expect(
            spaceAction == .handled([
                .requestConversion(segments: expectedSegments),
                .updateMarkedText("きょうはGit"),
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

    @Test("F6〜F10 の各種別変換と相互切替")
    func functionKeyTextTransforms() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")

        #expect(sm.handle(KeyEvent(key: .functionKey(7))) == .handled([.updateMarkedText("キョウハ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(8))) == .handled([.updateMarkedText("ｷｮｳﾊ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ｋｙｏｕｈａ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouha"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(6))) == .handled([.updateMarkedText("きょうは"), .hideCandidates]))

        // Enter で現在表示中の種別変換結果を確定
        #expect(sm.handle(KeyEvent(key: .enter)) == .handled([.commitText("きょうは")]))
        #expect(sm.state == .idle)
    }

    @Test("Ctrl + J / K / L による種別変換（大小文字不問）と idle 時のパススルー")
    func controlJKLTextTransformsAndIdlePassThrough() {
        var sm = InputStateMachine()

        // idle 状態では F6〜F10 および Ctrl+J/K/L はすべてパススルー
        for fn in 6...10 {
            #expect(sm.handle(KeyEvent(key: .functionKey(fn))) == .passThrough)
        }
        #expect(sm.handle(KeyEvent(key: .character("j"), modifiers: .control)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("k"), modifiers: .control)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("l"), modifiers: .control)) == .passThrough)

        // 未確定中は Ctrl+K（全角カナ）→ Ctrl+L（半角英数）→ Ctrl+J（ひらがな）が機能する
        sm.typeCharacters("nihon")
        #expect(sm.handle(KeyEvent(key: .character("k"), modifiers: .control)) == .handled([.updateMarkedText("ニホン"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .character("L"), modifiers: .control)) == .handled([.updateMarkedText("nihon"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .character("j"), modifiers: .control)) == .handled([.updateMarkedText("にほん"), .hideCandidates]))
    }

    @Test("F9 / F10 / Ctrl+L の連続押下で 小文字 → 大文字 → 先頭大文字 をトグルする")
    func alphanumericTransformCaseToggle() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")

        // F9 トグル: 小文字 → 大文字 → 先頭大文字 → 小文字
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ｋｙｏｕｈａ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ＫＹＯＵＨＡ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("Ｋｙｏｕｈａ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ｋｙｏｕｈａ"), .hideCandidates]))

        // F10 / Ctrl+L へ切り替えると小文字から開始し、連続押下でトグルする
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouha"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .character("l"), modifiers: .control)) == .handled([.updateMarkedText("KYOUHA"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("Kyouha"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouha"), .hideCandidates]))
    }

    @Test("Shift 一時英数混在（きょうはGitHub）での F6〜F10 種別変換")
    func textTransformsWithMixedAlphanumeric() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")
        _ = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        sm.typeCharacters("it")
        _ = sm.handle(KeyEvent(key: .character("H"), modifiers: .shift))
        sm.typeCharacters("ub")
        #expect(sm.state.displayText == "きょうはGitHub")

        // composingAlphanumeric から直接 F7 / F8 / F6 / F9 / F10 を発動できる
        #expect(sm.handle(KeyEvent(key: .functionKey(7))) == .handled([.updateMarkedText("キョウハGitHub"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(8))) == .handled([.updateMarkedText("ｷｮｳﾊGitHub"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(6))) == .handled([.updateMarkedText("きょうはGitHub"), .hideCandidates]))
        // F10: 元の大小文字 → 小文字 → 大文字 → 先頭大文字 → 元の大小文字
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouhaGitHub"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouhagithub"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("KYOUHAGITHUB"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("Kyouhagithub"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouhaGitHub"), .hideCandidates]))
        // F9 へ切り替えると全角の元の大小文字から開始し、同じく 4 状態で循環する
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ｋｙｏｕｈａＧｉｔＨｕｂ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ｋｙｏｕｈａｇｉｔｈｕｂ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ＫＹＯＵＨＡＧＩＴＨＵＢ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("Ｋｙｏｕｈａｇｉｔｈｕｂ"), .hideCandidates]))
    }

    @Test("要件 1: Shift 一時英数（Apple / APPLE / iPhone）での F10 / Ctrl+L / F9 元の大小文字優先・重複除去ローテーション")
    func shiftAlphanumericCaseRotationDeduplicationAndSwitch() {
        // 1. Apple（Shift+A + pple）: Apple → apple → APPLE → Apple（重複なし 3 状態）
        var appleSM = InputStateMachine()
        _ = appleSM.handle(KeyEvent(key: .character("A"), modifiers: .shift))
        appleSM.typeCharacters("pple")
        #expect(appleSM.state.displayText == "Apple")

        #expect(appleSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("Apple"), .hideCandidates]))
        #expect(appleSM.handle(KeyEvent(key: .character("l"), modifiers: .control)) == .handled([.updateMarkedText("apple"), .hideCandidates]))
        #expect(appleSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("APPLE"), .hideCandidates]))
        #expect(appleSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("Apple"), .hideCandidates]))

        // F9 へ切替: Ａｐｐｌｅ → ａｐｐｌｅ → ＡＰＰＬＥ → Ａｐｐｌｅ
        #expect(appleSM.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("Ａｐｐｌｅ"), .hideCandidates]))
        #expect(appleSM.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ａｐｐｌｅ"), .hideCandidates]))
        #expect(appleSM.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ＡＰＰＬＥ"), .hideCandidates]))
        #expect(appleSM.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("Ａｐｐｌｅ"), .hideCandidates]))

        // F9 の途中（ａｐｐｌｅ）から F10 へ切り替えると 1 回目は元の Apple に戻る
        _ = appleSM.handle(KeyEvent(key: .functionKey(9))) // ａｐｐｌｅ
        #expect(appleSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("Apple"), .hideCandidates]))

        // 2. APPLE（すべて大文字）: APPLE → apple → Apple → APPLE
        var upperSM = InputStateMachine()
        for letter in ["A", "P", "P", "L", "E"] {
            _ = upperSM.handle(KeyEvent(key: .character(letter), modifiers: .shift))
        }
        #expect(upperSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("APPLE"), .hideCandidates]))
        #expect(upperSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("apple"), .hideCandidates]))
        #expect(upperSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("Apple"), .hideCandidates]))
        #expect(upperSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("APPLE"), .hideCandidates]))

        // 3. iPhone（先頭小文字＋途中大文字）: iPhone → iphone → IPHONE → Iphone → iPhone（4 状態）
        var iphoneSM = InputStateMachine(
            state: .composingAlphanumeric(AlphanumericComposition(alphanumericText: "iPhone"))
        )
        #expect(iphoneSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("iPhone"), .hideCandidates]))
        #expect(iphoneSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("iphone"), .hideCandidates]))
        #expect(iphoneSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("IPHONE"), .hideCandidates]))
        #expect(iphoneSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("Iphone"), .hideCandidates]))
        #expect(iphoneSM.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("iPhone"), .hideCandidates]))
    }

    @Test("Backspace 後の生ローマ字整合性（通常かな・拗音1文字削除・一時英数削除後）")
    func rawRomajiConsistencyAfterBackspace() {
        // 1. 通常かな1文字削除: kyouha (きょうは) → BS (きょう) → F10 (kyou)
        var sm1 = InputStateMachine()
        sm1.typeCharacters("kyouha")
        _ = sm1.handle(KeyEvent(key: .backspace))
        #expect(sm1.state.displayText == "きょう")
        #expect(sm1.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyou"), .hideCandidates]))

        // 2. 拗音の一部削除: kyou (きょう) → BS (きょ) → BS (き) → F10 (ki)
        var sm2 = InputStateMachine()
        sm2.typeCharacters("kyou")
        _ = sm2.handle(KeyEvent(key: .backspace))
        #expect(sm2.state.displayText == "きょ")
        _ = sm2.handle(KeyEvent(key: .backspace))
        #expect(sm2.state.displayText == "き")
        #expect(sm2.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("ki"), .hideCandidates]))

        // 3. 一時英数をすべて消し切ってかな未確定へ戻った後: きょうはGo → BS×2 → F10 (kyouha)
        var sm3 = InputStateMachine()
        sm3.typeCharacters("kyouha")
        _ = sm3.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        sm3.typeCharacters("o")
        _ = sm3.handle(KeyEvent(key: .backspace))
        _ = sm3.handle(KeyEvent(key: .backspace))
        #expect(sm3.state.displayText == "きょうは")
        #expect(sm3.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouha"), .hideCandidates]))

        // 4. 促音を含む削除: kitte (きって) → BS (きっ) → F10 (kit)
        var sm4 = InputStateMachine()
        sm4.typeCharacters("kitte")
        _ = sm4.handle(KeyEvent(key: .backspace))
        #expect(sm4.state.displayText == "きっ")
        #expect(sm4.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kit"), .hideCandidates]))
    }

    @Test("種別変換からの Esc 復帰・Backspace 削除・Space 漢字変換復帰、および遅延 applyCandidates の上書き防止")
    func transformEscapeBackspaceSpaceAndLateCandidatesGuard() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")

        // Space で漢字変換を開始した直後（applyCandidates 到着前）に F7 でカタカナへ切替
        _ = sm.handle(KeyEvent(key: .space))
        #expect(sm.handle(KeyEvent(key: .functionKey(7))) == .handled([.updateMarkedText("キョウハ"), .hideCandidates]))

        // 遅れて到着した漢字変換の applyCandidates は無視され、種別変換表示が上書きされないこと
        let lateApply = sm.applyCandidates([
            ConversionCandidate(text: "今日は", reading: "きょうは"),
        ])
        #expect(lateApply == .handled([]))
        #expect(sm.state.displayText == "キョウハ")

        // 種別変換中の Esc で元の未確定へ戻り、生ローマ字も維持されていること
        #expect(sm.handle(KeyEvent(key: .escape)) == .handled([.updateMarkedText("きょうは")]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyouha"), .hideCandidates]))

        // 種別変換中に Space を押すと元の未確定から漢字変換へ切り替わること
        let toKanji = sm.handle(KeyEvent(key: .space))
        let expectedSegments: [CompositionSegment] = [.kana("きょうは")]
        #expect(
            toKanji == .handled([
                .requestConversion(segments: expectedSegments),
                .updateMarkedText("きょうは"),
            ])
        )
        let kanjiApplied = sm.applyCandidates([
            ConversionCandidate(text: "今日は", reading: "きょうは"),
        ])
        #expect(kanjiApplied == .handled([
            .updateMarkedText("今日は"),
            .updateCandidates([ConversionCandidate(text: "今日は", reading: "きょうは")], selectedIndex: 0),
        ]))

        // 漢字変換中から F8 へ切替 → Backspace で変換キャンセル＆末尾1文字削除 → F10 が kyou になること
        #expect(sm.handle(KeyEvent(key: .functionKey(8))) == .handled([.updateMarkedText("ｷｮｳﾊ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .backspace)) == .handled([.updateMarkedText("きょう")]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("kyou"), .hideCandidates]))
    }

    // MARK: - ユーザー辞書ショートカット（Step 4C-2）

    @Test("既定ショートカット Ctrl+Shift+D が idle 時のみ反応し、未確定・変換中は透過する")
    func defaultUserDictionaryShortcutIdleOnlyAndPassThroughWhileComposing() {
        var sm = InputStateMachine()

        // idle 時は大文字・小文字いずれの d でも openUserDictionary を発火し idle のまま維持
        #expect(
            sm.handle(KeyEvent(key: .character("d"), modifiers: [.control, .shift]))
                == .handled([.openUserDictionary])
        )
        #expect(sm.state == .idle)
        #expect(
            sm.handle(KeyEvent(key: .character("D"), modifiers: [.control, .shift]))
                == .handled([.openUserDictionary])
        )
        #expect(sm.state == .idle)

        // 他アプリ定番ショートカットは idle 時も確実に透過する
        #expect(sm.handle(KeyEvent(key: .character("d"), modifiers: .command)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("d"), modifiers: [.command, .shift])) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("d"), modifiers: .control)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("d"), modifiers: .option)) == .passThrough)
        #expect(sm.handle(KeyEvent(key: .character("j"), modifiers: .control)) == .passThrough)

        // composingKana 中は透過し、未確定文字列を壊さない
        sm.typeCharacters("ka")
        #expect(sm.state.displayText == "か")
        #expect(
            sm.handle(KeyEvent(key: .character("d"), modifiers: [.control, .shift]))
                == .passThrough
        )
        #expect(sm.state.displayText == "か")

        // composingAlphanumeric 中も透過する
        _ = sm.handle(KeyEvent(key: .character("A"), modifiers: .shift))
        #expect(sm.state.displayText == "かA")
        #expect(
            sm.handle(KeyEvent(key: .character("d"), modifiers: [.control, .shift]))
                == .passThrough
        )
        #expect(sm.state.displayText == "かA")

        // converting 中も透過する
        _ = sm.handle(KeyEvent(key: .space))
        #expect(
            sm.handle(KeyEvent(key: .character("d"), modifiers: [.control, .shift]))
                == .passThrough
        )
    }

    @Test("Option を含むカスタムショートカットおよび無効化設定が動的に反映される")
    func customOptionShortcutsAndDisabledSetting() throws {
        // Ctrl+Option+D
        let ctrlOptD = try UserDictionaryShortcutSetting.validate(
            key: "d",
            modifiers: [.control, .option],
            enabled: true
        ).get()
        var sm = InputStateMachine(
            shortcuts: ShortcutConfiguration(settings: SumiFujiSettings(userDictionaryShortcut: ctrlOptD))
        )
        #expect(
            sm.handle(KeyEvent(key: .character("d"), modifiers: [.control, .option]))
                == .handled([.openUserDictionary])
        )
        // 旧既定キー Ctrl+Shift+D は透過する
        #expect(
            sm.handle(KeyEvent(key: .character("d"), modifiers: [.control, .shift]))
                == .passThrough
        )

        // Option 単体 + 数字（Option+1）へ動的変更
        let opt1 = try UserDictionaryShortcutSetting.validate(
            key: "1",
            modifiers: [.option],
            enabled: true
        ).get()
        sm.updateShortcuts(ShortcutConfiguration(settings: SumiFujiSettings(userDictionaryShortcut: opt1)))
        #expect(
            sm.handle(KeyEvent(key: .character("1"), modifiers: .option))
                == .handled([.openUserDictionary])
        )
        // 未確定中は Option+1 でも透過する
        sm.typeCharacters("a")
        #expect(sm.handle(KeyEvent(key: .character("1"), modifiers: .option)) == .passThrough)
        _ = sm.handle(KeyEvent(key: .escape))
        #expect(sm.state == .idle)

        // 明示無効化（enabled: false）時は idle でも透過する
        let disabled = UserDictionaryShortcutSetting(enabled: false, key: "1", modifiers: [.option])
        sm.updateShortcuts(ShortcutConfiguration(settings: SumiFujiSettings(userDictionaryShortcut: disabled)))
        #expect(sm.handle(KeyEvent(key: .character("1"), modifiers: .option)) == .passThrough)
    }

    // MARK: - 記号全角化・全角数字設定と Shift 一時英数・種別変換の整合

    @Test("Shift 一時英数（GPT-4 / V1.0 / Foo_bar）は全角記号・全角数字モードでも半角のまま維持される")
    func shiftAlphanumericRemainsHalfWidthUnderFullWidthNumbersAndSymbols() {
        var sm = InputStateMachine(
            inputConfiguration: InputConfiguration(inputMode: .romaji, numberWidthMode: .fullWidth)
        )

        // GPT-4
        _ = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        _ = sm.handle(KeyEvent(key: .character("P"), modifiers: .shift))
        _ = sm.handle(KeyEvent(key: .character("T"), modifiers: .shift))
        sm.typeCharacters("-4")
        #expect(sm.handle(KeyEvent(key: .enter)) == .handled([.commitText("GPT-4")]))

        // V1.0
        _ = sm.handle(KeyEvent(key: .character("V"), modifiers: .shift))
        sm.typeCharacters("1.0")
        #expect(sm.handle(KeyEvent(key: .enter)) == .handled([.commitText("V1.0")]))

        // Foo_bar(1)!
        _ = sm.handle(KeyEvent(key: .character("F"), modifiers: .shift))
        sm.typeCharacters("oo")
        _ = sm.handle(KeyEvent(key: .character("_"), modifiers: .shift))
        sm.typeCharacters("bar")
        _ = sm.handle(KeyEvent(key: .character("("), modifiers: .shift))
        sm.typeCharacters("1")
        _ = sm.handle(KeyEvent(key: .character(")"), modifiers: .shift))
        _ = sm.handle(KeyEvent(key: .character("!"), modifiers: .shift))
        #expect(sm.handle(KeyEvent(key: .enter)) == .handled([.commitText("Foo_bar(1)!")]))
    }

    @Test("全角記号・全角数字を含む未確定入力に対する F6〜F10 / Ctrl+L 種別変換の整合")
    func textTransformsWithFullWidthSymbolsAndDigits() {
        var sm = InputStateMachine(
            inputConfiguration: InputConfiguration(inputMode: .romaji, numberWidthMode: .fullWidth)
        )
        sm.typeCharacters("a~'\"\u{00A5}\\1")
        #expect(sm.state.displayText == "あ\u{301C}\u{2019}\u{201D}\u{FFE5}＼１")

        // F7: 全角カタカナ（記号・数字は維持）
        #expect(
            sm.handle(KeyEvent(key: .functionKey(7)))
                == .handled([.updateMarkedText("ア\u{301C}\u{2019}\u{201D}\u{FFE5}＼１"), .hideCandidates])
        )
        // F8: 半角カタカナ（非 U+FFxx 記号も含め半角化）
        #expect(
            sm.handle(KeyEvent(key: .functionKey(8)))
                == .handled([.updateMarkedText("ｱ~'\"\u{00A5}\\1"), .hideCandidates])
        )
        // F9: 全角英数（¥ → ￥ 含む）
        #expect(
            sm.handle(KeyEvent(key: .functionKey(9)))
                == .handled([.updateMarkedText("ａ～＇＂\u{FFE5}＼１"), .hideCandidates])
        )
        // F10 / Ctrl+L: 半角英数（元の生打鍵を復元）
        #expect(
            sm.handle(KeyEvent(key: .functionKey(10)))
                == .handled([.updateMarkedText("a~'\"\u{00A5}\\1"), .hideCandidates])
        )
        // F6: ひらがな復帰
        #expect(
            sm.handle(KeyEvent(key: .functionKey(6)))
                == .handled([.updateMarkedText("あ\u{301C}\u{2019}\u{201D}\u{FFE5}＼１"), .hideCandidates])
        )
    }
}
