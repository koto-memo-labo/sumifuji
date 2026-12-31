import SumiFujiStorage
import Testing
@testable import IMECore

@Suite("JIS かな入力・濁点合成・入力方式切替のテスト")
struct JISKanaInputTests {
    // MARK: - 全 48 物理キー・重複チェック

    @Test("JIS かな標準配列の全 48 物理キーが重複なく正確な仮想キーコードで定義されている")
    func verifiesAll48KeysAndNoDuplicates() {
        #expect(JISKanaMapper.mappings.count == 48)
        let allCodes = JISKanaMapper.mappings.map(\.keyCode)
        #expect(Set(allCodes).count == 48)
        #expect(JISKanaMapper.mappingByKeyCode.count == 48)

        // 全 48 キー（HIToolbox/Events.h の仮想キーコード値と通常・Shift 出力の完全照合）
        let expected: [(UInt16, String, String)] = [
            // 数字行（13 キー）
            (0x12, "ぬ", "ぬ"), // kVK_ANSI_1 (18)
            (0x13, "ふ", "ふ"), // kVK_ANSI_2 (19)
            (0x14, "あ", "ぁ"), // kVK_ANSI_3 (20)
            (0x15, "う", "ぅ"), // kVK_ANSI_4 (21)
            (0x17, "え", "ぇ"), // kVK_ANSI_5 (23)
            (0x16, "お", "ぉ"), // kVK_ANSI_6 (22)
            (0x1A, "や", "ゃ"), // kVK_ANSI_7 (26)
            (0x1C, "ゆ", "ゅ"), // kVK_ANSI_8 (28)
            (0x19, "よ", "ょ"), // kVK_ANSI_9 (25)
            (0x1D, "わ", "を"), // kVK_ANSI_0 (29)
            (0x1B, "ほ", "ほ"), // kVK_ANSI_Minus (27)
            (0x18, "へ", "へ"), // kVK_ANSI_Equal (24, JIS ^)
            (0x5D, "ー", "ー"), // kVK_JIS_Yen (93, JIS ¥)

            // 上段（12 キー）
            (0x0C, "た", "た"), // kVK_ANSI_Q (12)
            (0x0D, "て", "て"), // kVK_ANSI_W (13)
            (0x0E, "い", "ぃ"), // kVK_ANSI_E (14)
            (0x0F, "す", "す"), // kVK_ANSI_R (15)
            (0x11, "か", "か"), // kVK_ANSI_T (17)
            (0x10, "ん", "ん"), // kVK_ANSI_Y (16)
            (0x20, "な", "な"), // kVK_ANSI_U (32)
            (0x22, "に", "に"), // kVK_ANSI_I (34)
            (0x1F, "ら", "ら"), // kVK_ANSI_O (31)
            (0x23, "せ", "せ"), // kVK_ANSI_P (35)
            (0x21, "゛", "゛"), // kVK_ANSI_LeftBracket (33, JIS @)
            (0x1E, "゜", "「"), // kVK_ANSI_RightBracket (30, JIS [)

            // 中段（12 キー）
            (0x00, "ち", "ち"), // kVK_ANSI_A (0)
            (0x01, "と", "と"), // kVK_ANSI_S (1)
            (0x02, "し", "し"), // kVK_ANSI_D (2)
            (0x03, "は", "は"), // kVK_ANSI_F (3)
            (0x05, "き", "き"), // kVK_ANSI_G (5)
            (0x04, "く", "く"), // kVK_ANSI_H (4)
            (0x26, "ま", "ま"), // kVK_ANSI_J (38)
            (0x28, "の", "の"), // kVK_ANSI_K (40)
            (0x25, "り", "り"), // kVK_ANSI_L (37)
            (0x29, "れ", "れ"), // kVK_ANSI_Semicolon (41)
            (0x27, "け", "け"), // kVK_ANSI_Quote (39, JIS :)
            (0x2A, "む", "」"), // kVK_ANSI_Backslash (42, JIS ])

            // 下段（11 キー）
            (0x06, "つ", "っ"), // kVK_ANSI_Z (6)
            (0x07, "さ", "さ"), // kVK_ANSI_X (7)
            (0x08, "そ", "そ"), // kVK_ANSI_C (8)
            (0x09, "ひ", "ひ"), // kVK_ANSI_V (9)
            (0x0B, "こ", "こ"), // kVK_ANSI_B (11)
            (0x2D, "み", "み"), // kVK_ANSI_N (45)
            (0x2E, "も", "も"), // kVK_ANSI_M (46)
            (0x2B, "ね", "、"), // kVK_ANSI_Comma (43)
            (0x2F, "る", "。"), // kVK_ANSI_Period (47)
            (0x2C, "め", "・"), // kVK_ANSI_Slash (44)
            (0x5E, "ろ", "ろ"), // kVK_JIS_Underscore (94, JIS _)
        ]

        #expect(expected.count == 48)
        for (code, expectedNormal, expectedShifted) in expected {
            let normalUnit = JISKanaMapper.map(physicalKeyCode: code, isShiftPressed: false)
            let shiftedUnit = JISKanaMapper.map(physicalKeyCode: code, isShiftPressed: true)
            #expect(normalUnit?.kana == expectedNormal)
            #expect(shiftedUnit?.kana == expectedShifted)
        }
    }

    @Test("JIS 固有キー（kVK_JIS_Yen = 93 / kVK_JIS_Underscore = 94）は characters が空（.other）でも確実にかな入力される")
    func handlesJISSynergyKeysEvenWithOtherKeyCode() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))

        // characters あり
        let yenChar = sm.handle(KeyEvent(key: .character("¥"), physicalKeyCode: JISKanaKeyCode.jisYen))
        #expect(yenChar == .handled([.updateMarkedText("ー")]))

        // characters 空想定（.other + physicalKeyCode のみ）
        let underscoreOther = sm.handle(KeyEvent(key: .other, physicalKeyCode: JISKanaKeyCode.jisUnderscore))
        #expect(underscoreOther == .handled([.updateMarkedText("ーろ")]))

        let yenOther = sm.handle(KeyEvent(key: .other, modifiers: .shift, physicalKeyCode: JISKanaKeyCode.jisYen))
        #expect(yenOther == .handled([.updateMarkedText("ーろー")]))
    }

    // MARK: - 濁点・半濁点の後置合成

    @Test("濁点（21 文字）および半濁点（5 文字）が NFC 単一スカラーとして後置合成される")
    func combinesAll21DakutenAnd5HandakutenToNFC() {
        let dakutenCases: [(UInt16, String)] = [
            (JISKanaKeyCode.ansiT, "が"), (JISKanaKeyCode.ansiG, "ぎ"), (JISKanaKeyCode.ansiH, "ぐ"),
            (JISKanaKeyCode.ansiQuote, "げ"), (JISKanaKeyCode.ansiB, "ご"),
            (JISKanaKeyCode.ansiX, "ざ"), (JISKanaKeyCode.ansiD, "じ"), (JISKanaKeyCode.ansiR, "ず"),
            (JISKanaKeyCode.ansiP, "ぜ"), (JISKanaKeyCode.ansiC, "ぞ"),
            (JISKanaKeyCode.ansiQ, "だ"), (JISKanaKeyCode.ansiA, "ぢ"), (JISKanaKeyCode.ansiZ, "づ"),
            (JISKanaKeyCode.ansiW, "で"), (JISKanaKeyCode.ansiS, "ど"),
            (JISKanaKeyCode.ansiF, "ば"), (JISKanaKeyCode.ansiV, "び"), (JISKanaKeyCode.ansi2, "ぶ"),
            (JISKanaKeyCode.ansiEqual, "べ"), (JISKanaKeyCode.ansiMinus, "ぼ"),
            (JISKanaKeyCode.ansi4, "ゔ"),
        ]
        #expect(dakutenCases.count == 21)

        for (baseCode, expectedCombined) in dakutenCases {
            var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
            _ = sm.handle(KeyEvent(key: .other, physicalKeyCode: baseCode))
            let action = sm.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket))
            #expect(action == .handled([.updateMarkedText(expectedCombined)]))
            #expect(sm.state.displayText == expectedCombined)
            #expect(sm.state.displayText.unicodeScalars.count == 1)
        }

        let handakutenCases: [(UInt16, String)] = [
            (JISKanaKeyCode.ansiF, "ぱ"),
            (JISKanaKeyCode.ansiV, "ぴ"),
            (JISKanaKeyCode.ansi2, "ぷ"),
            (JISKanaKeyCode.ansiEqual, "ぺ"),
            (JISKanaKeyCode.ansiMinus, "ぽ"),
        ]
        #expect(handakutenCases.count == 5)

        for (baseCode, expectedCombined) in handakutenCases {
            var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
            _ = sm.handle(KeyEvent(key: .other, physicalKeyCode: baseCode))
            let action = sm.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket))
            #expect(action == .handled([.updateMarkedText(expectedCombined)]))
            #expect(sm.state.displayText == expectedCombined)
            #expect(sm.state.displayText.unicodeScalars.count == 1)
        }
    }

    @Test("結合不可の直前文字や idle 状態では濁点・半濁点がそのまま出力される")
    func outputsRawMarksWhenNonCombinable() {
        // idle から ゛ / ゜
        var idleSM = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
        #expect(
            idleSM.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket))
                == .handled([.updateMarkedText("゛")])
        )
        #expect(
            idleSM.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket))
                == .handled([.updateMarkedText("゛゜")])
        )

        // あ + ゛ → あ゛、か + ゜ → か゜、が + ゛ → が゛、ぱ + ゜ → ぱ゜
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
        _ = sm.handle(KeyEvent(key: .character("3"), physicalKeyCode: JISKanaKeyCode.ansi3)) // あ
        _ = sm.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket)) // ゛
        _ = sm.handle(KeyEvent(key: .character("t"), physicalKeyCode: JISKanaKeyCode.ansiT)) // か
        _ = sm.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket)) // ゜
        _ = sm.handle(KeyEvent(key: .character("t"), physicalKeyCode: JISKanaKeyCode.ansiT)) // か
        _ = sm.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket)) // が
        _ = sm.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket)) // が゛
        _ = sm.handle(KeyEvent(key: .character("f"), physicalKeyCode: JISKanaKeyCode.ansiF)) // は
        _ = sm.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket)) // ぱ
        _ = sm.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket)) // ぱ゜
        #expect(sm.state.displayText == "あ゛か゜が゛ぱ゜")
    }

    // MARK: - Shift 競合回避・Backspace・種別変換・変換操作

    @Test("かな入力時は Shift + 英字 で一時英数モードへ遷移せず小書き文字やかなを入力する")
    func shiftDoesNotTriggerAlphanumericModeInKanaMode() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))

        // idle からの Shift + E → ぃ（composingKana のまま）
        let shiftE = sm.handle(KeyEvent(key: .character("E"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiE))
        #expect(shiftE == .handled([.updateMarkedText("ぃ")]))
        if case .composingKana = sm.state {
            // OK
        } else {
            Issue.record("かな入力時は Shift + 英字 でも composingKana であるべき")
        }

        // Shift + Z → っ、Shift + 0 → を、Shift + [ → 「、Shift + ] → 」、Shift + , . / → 、。・
        _ = sm.handle(KeyEvent(key: .character("Z"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiZ))
        _ = sm.handle(KeyEvent(key: .character("0"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansi0))
        _ = sm.handle(KeyEvent(key: .character("{"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiRightBracket))
        _ = sm.handle(KeyEvent(key: .character("}"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiBackslash))
        _ = sm.handle(KeyEvent(key: .character("<"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiComma))
        _ = sm.handle(KeyEvent(key: .character(">"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiPeriod))
        _ = sm.handle(KeyEvent(key: .character("?"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiSlash))

        #expect(sm.state.displayText == "ぃっを「」、。・")
    }

    @Test("Backspace で合成済み濁点・半濁点文字が 1 打で削除され、空になると idle に戻る")
    func backspaceDeletesComposedDakutenCharacterInSinglePress() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
        _ = sm.handle(KeyEvent(key: .character("t"), physicalKeyCode: JISKanaKeyCode.ansiT)) // か
        _ = sm.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket)) // が
        _ = sm.handle(KeyEvent(key: .character("f"), physicalKeyCode: JISKanaKeyCode.ansiF)) // は
        _ = sm.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket)) // ぱ
        #expect(sm.state.displayText == "がぱ")

        #expect(sm.handle(KeyEvent(key: .backspace)) == .handled([.updateMarkedText("が")]))
        #expect(sm.handle(KeyEvent(key: .backspace)) == .handled([.clearMarkedText]))
        #expect(sm.state == .idle)
    }

    @Test("かな入力時の F6〜F10 および Ctrl+J/K/L 種別変換が生打鍵と整合して動作する")
    func textTransformsWorkInKanaMode() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
        // a(ち) + t(か) + @(゛) + f(は) + [(゜) → "ちがぱ"、生打鍵 "at@f["
        _ = sm.handle(KeyEvent(key: .character("a"), physicalKeyCode: JISKanaKeyCode.ansiA))
        _ = sm.handle(KeyEvent(key: .character("t"), physicalKeyCode: JISKanaKeyCode.ansiT))
        _ = sm.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket))
        _ = sm.handle(KeyEvent(key: .character("f"), physicalKeyCode: JISKanaKeyCode.ansiF))
        _ = sm.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket))
        #expect(sm.state.displayText == "ちがぱ")

        // F7: 全角カタカナ
        #expect(sm.handle(KeyEvent(key: .functionKey(7))) == .handled([.updateMarkedText("チガパ"), .hideCandidates]))
        // F8: 半角カタカナ（濁点・半濁点展開）
        #expect(sm.handle(KeyEvent(key: .functionKey(8))) == .handled([.updateMarkedText("ﾁｶﾞﾊﾟ"), .hideCandidates]))
        // F6: ひらがな
        #expect(sm.handle(KeyEvent(key: .functionKey(6))) == .handled([.updateMarkedText("ちがぱ"), .hideCandidates]))
        // F10 / Ctrl+L: 半角英数（生打鍵復元＋ケース循環）
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("at@f["), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .character("l"), modifiers: .control)) == .handled([.updateMarkedText("AT@F["), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .functionKey(10))) == .handled([.updateMarkedText("At@f["), .hideCandidates]))
        // F9: 全角英数
        #expect(sm.handle(KeyEvent(key: .functionKey(9))) == .handled([.updateMarkedText("ａｔ＠ｆ［"), .hideCandidates]))
        // Ctrl+K: 全角カタカナ、Ctrl+J: ひらがな
        #expect(sm.handle(KeyEvent(key: .character("k"), modifiers: .control)) == .handled([.updateMarkedText("チガパ"), .hideCandidates]))
        #expect(sm.handle(KeyEvent(key: .character("j"), modifiers: .control)) == .handled([.updateMarkedText("ちがぱ"), .hideCandidates]))
    }

    @Test("かな入力中でも idle 時の辞書ショートカットと変換中の文節操作・確定後次入力が正常に動作する")
    func shortcutAndConversionInteropInKanaMode() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))

        // idle 時ショートカット（Ctrl+Shift+D）
        let openDict = sm.handle(KeyEvent(key: .character("d"), modifiers: [.control, .shift], physicalKeyCode: JISKanaKeyCode.ansiD))
        #expect(openDict == .handled([.openUserDictionary]))
        #expect(sm.state == .idle)

        // かな入力 → Space 変換 → 文節適用 → Shift+← 伸縮 → JIS 固有キー(.other)で確定＋新規開始
        _ = sm.handle(KeyEvent(key: .character("g"), physicalKeyCode: JISKanaKeyCode.ansiG)) // き
        _ = sm.handle(KeyEvent(key: .character("9"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansi9)) // ょ
        _ = sm.handle(KeyEvent(key: .character("4"), physicalKeyCode: JISKanaKeyCode.ansi4)) // う
        #expect(sm.state.displayText == "きょう")

        let convAction = sm.handle(KeyEvent(key: .space))
        #expect(convAction == .handled([
            .requestConversion(segments: [.kana("きょう")]),
            .updateMarkedText("きょう"),
        ]))

        let clause = ConversionClause(
            reading: "きょう",
            originalSurface: "今日",
            kind: .kana,
            candidates: [
                ConversionCandidate(text: "今日", reading: "きょう"),
                ConversionCandidate(text: "京", reading: "きょう"),
            ],
            selectedIndex: 0,
            candidatesState: .loaded
        )
        _ = sm.applyInitialConversion(InitialConversionResult(clauses: [clause], fullCandidates: clause.candidates))

        // 変換中の Shift + Space は前候補（後戻し）として正常に動作する
        let prevCand = sm.handle(KeyEvent(key: .space, modifiers: .shift))
        if case .handled = prevCand {
            #expect(sm.state.displayText == "京")
        } else {
            Issue.record("変換中の Shift+Space が処理されるべき")
        }

        // 変換中に JIS 固有キー（.other + kVK_JIS_Yen）を打つと確定後に「ー」から新規入力が始まる
        let nextInput = sm.handle(KeyEvent(key: .other, physicalKeyCode: JISKanaKeyCode.jisYen))
        #expect(nextInput == .handled([.commitText("京"), .updateMarkedText("ー")]))
    }

    @Test("US キーボードやテンキー等の JIS かな未定義キーはクラッシュせず文字フォールバックされる")
    func unmappedPhysicalKeyFallsBackSafely() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
        // kVK_ANSI_Grave (0x32) やテンキー kVK_ANSI_Keypad1 (0x53)
        #expect(sm.handle(KeyEvent(key: .character("`"), physicalKeyCode: 0x32)) == .handled([.updateMarkedText("`")]))
        #expect(sm.handle(KeyEvent(key: .character("1"), physicalKeyCode: 0x53)) == .handled([.updateMarkedText("`1")]))
        // Tab 等（.other + 非 JIS かなコード）はパススルー
        #expect(sm.handle(KeyEvent(key: .other, physicalKeyCode: 0x30)) == .passThrough)
    }

    // MARK: - 入力途中での入力方式切替（idle 境界安全反映）

    @Test("未確定・一時英数・変換中に設定が切り替わっても現セッションを壊さず idle 復帰時に安全反映される")
    func defersInputModeSwitchUntilIdleBoundary() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .romaji))

        // ローマ字入力で "sh"（pending 中）
        _ = sm.handle(KeyEvent(key: .character("s"), physicalKeyCode: JISKanaKeyCode.ansiS))
        _ = sm.handle(KeyEvent(key: .character("h"), physicalKeyCode: JISKanaKeyCode.ansiH))
        #expect(sm.state.displayText == "sh")

        // 途中でかな入力へ設定更新 → セッション中はローマ字継続
        sm.updateInputConfiguration(InputConfiguration(inputMode: .kana))
        #expect(sm.inputConfiguration.inputMode == .romaji)

        // "i" を打つとローマ字のまま "し" が完成する（pending 破綻なし）
        _ = sm.handle(KeyEvent(key: .character("i"), physicalKeyCode: JISKanaKeyCode.ansiI))
        #expect(sm.state.displayText == "し")

        // Enter で確定 → idle 復帰と同時にかな入力へ自動反映
        let commit = sm.handle(KeyEvent(key: .enter))
        #expect(commit == .handled([.commitText("し")]))
        #expect(sm.state == .idle)
        #expect(sm.inputConfiguration.inputMode == .kana)

        // 直後の 1 打目から即座にかな入力（a キー → "ち"）が効く
        #expect(sm.handle(KeyEvent(key: .character("a"), physicalKeyCode: JISKanaKeyCode.ansiA)) == .handled([.updateMarkedText("ち")]))

        // 変換中にローマ字へ戻す設定変更 → 変換確定と同時に次文字がローマ字として処理される
        _ = sm.handle(KeyEvent(key: .space))
        sm.updateInputConfiguration(InputConfiguration(inputMode: .romaji))
        #expect(sm.inputConfiguration.inputMode == .kana)

        let commitAndType = sm.handle(KeyEvent(key: .character("a"), physicalKeyCode: JISKanaKeyCode.ansiA))
        #expect(commitAndType == .handled([.commitText("ち"), .updateMarkedText("あ")]))
        #expect(sm.inputConfiguration.inputMode == .romaji)
    }

    @Test("Esc や Backspace 全削除、reset() による idle 復帰でも保留中の入力方式が自動反映される")
    func appliesDeferredInputModeOnEscapeBackspaceAndReset() {
        // Esc 復帰
        var smEsc = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .romaji))
        _ = smEsc.handle(KeyEvent(key: .character("k"), physicalKeyCode: JISKanaKeyCode.ansiK))
        smEsc.updateInputConfiguration(InputConfiguration(inputMode: .kana))
        _ = smEsc.handle(KeyEvent(key: .escape))
        #expect(smEsc.state == .idle)
        #expect(smEsc.inputConfiguration.inputMode == .kana)

        // Backspace 全削除復帰
        var smBS = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .romaji))
        _ = smBS.handle(KeyEvent(key: .character("a"), physicalKeyCode: JISKanaKeyCode.ansiA))
        smBS.updateInputConfiguration(InputConfiguration(inputMode: .kana))
        _ = smBS.handle(KeyEvent(key: .backspace))
        #expect(smBS.state == .idle)
        #expect(smBS.inputConfiguration.inputMode == .kana)

        // reset() 復帰
        var smReset = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .romaji))
        _ = smReset.handle(KeyEvent(key: .character("A"), modifiers: .shift, physicalKeyCode: JISKanaKeyCode.ansiA))
        smReset.updateInputConfiguration(InputConfiguration(inputMode: .kana))
        smReset.reset()
        #expect(smReset.state == .idle)
        #expect(smReset.inputConfiguration.inputMode == .kana)
    }

    @Test("JIS かな入力時の全角数字設定はテンキー等未マップ数字のみ全角化し、数字行かな・未マップ記号・生打鍵保持を壊さない")
    func fullWidthNumberModeInJISKanaModeAppliesOnlyToUnmappedDigits() {
        var sm = InputStateMachine(
            inputConfiguration: InputConfiguration(inputMode: .kana, numberWidthMode: .fullWidth)
        )

        // 数字行の物理キー（kVK_ANSI_1 = 0x12）は JIS かな配列の「ぬ」のまま
        #expect(
            sm.handle(KeyEvent(key: .character("1"), physicalKeyCode: JISKanaKeyCode.ansi1))
                == .handled([.updateMarkedText("ぬ")])
        )

        // テンキー（未マップ物理キーコード 0x52〜0x5C）の数字 0〜9 は全角 ０〜９ に変換される
        let keypadCodes: [(String, UInt16)] = [
            ("0", 0x52), ("1", 0x53), ("2", 0x54), ("3", 0x55), ("4", 0x56),
            ("5", 0x57), ("6", 0x58), ("7", 0x59), ("8", 0x5B), ("9", 0x5C),
        ]
        for (digit, code) in keypadCodes {
            _ = sm.handle(KeyEvent(key: .character(digit), physicalKeyCode: code))
        }
        #expect(sm.state.displayText == "ぬ０１２３４５６７８９")

        // 未マップ記号（US 配列 ` やテンキー +）は現行どおり半角のまま維持される
        _ = sm.handle(KeyEvent(key: .character("`"), physicalKeyCode: 0x32))
        _ = sm.handle(KeyEvent(key: .character("+"), physicalKeyCode: 0x45))
        #expect(sm.state.displayText == "ぬ０１２３４５６７８９`+")

        // RomajiOutputUnit.romaji に元の半角数字が保持されているため F10 / Ctrl+L で半角数字が復元される
        #expect(
            sm.handle(KeyEvent(key: .functionKey(10)))
                == .handled([.updateMarkedText("10123456789`+"), .hideCandidates])
        )
        #expect(
            sm.handle(KeyEvent(key: .functionKey(8)))
                == .handled([.updateMarkedText("ﾇ0123456789`+"), .hideCandidates])
        )
    }
}
