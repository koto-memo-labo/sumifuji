import Foundation
import Testing
@testable import IMECore

@Suite("文節フォーカス・伸縮・非同期候補反映のステートマシンテスト")
struct ClauseConversionStateMachineTests {
    private func makeThreeClauseSessionMachine() -> (InputStateMachine, UInt64) {
        var sm = InputStateMachine()
        for ch in "kyouhaiitenki" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        let initialResult = InitialConversionResult(
            clauses: [
                ConversionClause(reading: "きょうは", originalSurface: "今日は", candidatesState: .initialOnly),
                ConversionClause(reading: "いい", originalSurface: "いい", candidatesState: .initialOnly),
                ConversionClause(reading: "てんき", originalSurface: "天気", candidatesState: .initialOnly),
            ],
            fullCandidates: [
                ConversionCandidate(text: "今日はいい天気", reading: "きょうはいいてんき"),
            ]
        )
        _ = sm.applyInitialConversion(initialResult)

        let revision: UInt64
        if case .converting(let session) = sm.state {
            revision = session.clauseRevision
        } else {
            revision = 0
        }
        return (sm, revision)
    }

    @Test("判断 2: 複数文節時は初回一括変換で太下線＋細下線のみ表示し候補ウィンドウを閉じる")
    func multiClauseInitialConversionHidesCandidatesUntilSecondSpaceOrDown() {
        var sm = InputStateMachine()
        for ch in "kyouhaiitenki" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        let initialResult = InitialConversionResult(
            clauses: [
                ConversionClause(reading: "きょうは", originalSurface: "今日は", candidatesState: .initialOnly),
                ConversionClause(reading: "いい", originalSurface: "いい", candidatesState: .initialOnly),
                ConversionClause(reading: "てんき", originalSurface: "天気", candidatesState: .initialOnly),
            ],
            fullCandidates: [ConversionCandidate(text: "今日はいい天気", reading: "きょうはいいてんき")]
        )

        let applied = sm.applyInitialConversion(initialResult)
        let expectedPresentation = MarkedTextPresentation(
            spans: [
                MarkedTextSpan(text: "今日は", isFocused: true, clauseIndex: 0),
                MarkedTextSpan(text: "いい", isFocused: false, clauseIndex: 1),
                MarkedTextSpan(text: "天気", isFocused: false, clauseIndex: 2),
            ],
            selectionUTF16Offset: 3,
            anchorUTF16Offset: 0
        )
        #expect(applied == .handled([.updateMarkedClauses(expectedPresentation), .hideCandidates]))

        // 2 回目の Space で候補ウィンドウを開き、未取得の第 1 文節の再変換を要求する
        let secondSpace = sm.handle(KeyEvent(key: .space))
        guard case .handled(let effects) = secondSpace else {
            Issue.record("2 回目の Space は handled であるべき")
            return
        }
        #expect(effects.contains { effect in
            if case .requestClauseConversion(.reconvertFocusedClause(let idx, let reading, _, _)) = effect {
                return idx == 0 && reading == "きょうは"
            }
            return false
        })
        #expect(effects.contains { effect in
            if case .updateClauseCandidates(_, let selected, let anchor) = effect {
                return selected == 0 && anchor == 0
            }
            return false
        })
        #expect(sm.state.displayText == "今日はいい天気")
    }

    @Test("判断 2: 単一文節時は従来どおり初回一括変換から候補ウィンドウを表示する")
    func singleClauseInitialConversionShowsCandidatesImmediately() {
        var sm = InputStateMachine()
        for ch in "nihon" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        let candidates = [
            ConversionCandidate(text: "日本", reading: "にほん"),
            ConversionCandidate(text: "二本", reading: "にほん"),
        ]
        let initialResult = InitialConversionResult(
            clauses: [
                ConversionClause(
                    reading: "にほん",
                    originalSurface: "日本",
                    candidates: candidates,
                    candidatesState: .loaded
                ),
            ],
            fullCandidates: candidates
        )

        let applied = sm.applyInitialConversion(initialResult)
        let expectedPresentation = MarkedTextPresentation(
            spans: [MarkedTextSpan(text: "日本", isFocused: true, clauseIndex: 0)],
            selectionUTF16Offset: 2,
            anchorUTF16Offset: 0
        )
        #expect(
            applied == .handled([
                .updateMarkedClauses(expectedPresentation),
                .updateClauseCandidates(candidates, selectedIndex: 0, anchorUTF16Offset: 0),
            ])
        )

        // 候補ウィンドウが既に開いているため次の Space で即座に第 2 候補へ進む
        _ = sm.handle(KeyEvent(key: .space))
        #expect(sm.state.displayText == "二本")
    }

    @Test("判断 1: → / ← で未取得文節へ移動直後にプリフェッチ開始し、表示固定のままキャッシュ更新する")
    func arrowMovePrefetchesUnloadedClauseAndCachesWithoutChangingSurface() {
        var (sm, revision) = makeThreeClauseSessionMachine()

        // 先頭での ← は No-op
        #expect(sm.handle(KeyEvent(key: .leftArrow)) == .handled([]))

        // → で第 2 文節（.initialOnly）へ移動 → バックグラウンド再変換（プリフェッチ）が即座に発火
        let moveRight1 = sm.handle(KeyEvent(key: .rightArrow))
        guard case .handled(let effects1) = moveRight1 else {
            Issue.record("→ は handled であるべき")
            return
        }
        #expect(effects1.count == 2)
        if case .requestClauseConversion(.reconvertFocusedClause(let idx, let reading, _, let reqRev)) = effects1[0] {
            #expect(idx == 1)
            #expect(reading == "いい")
            #expect(reqRev == revision)
        } else {
            Issue.record("未取得文節への移動で reconvertFocusedClause が発行されるべき")
        }
        if case .updateMarkedClauses(let presentation) = effects1[1] {
            #expect(presentation.anchorUTF16Offset == "今日は".utf16.count)
            #expect(presentation.spans[1].isFocused == true)
        } else {
            Issue.record("updateMarkedClauses が発行されるべき")
        }

        // プリフェッチ結果到着: 候補ウィンドウはまだ閉じているため静かにキャッシュのみ更新、surface は固定
        let prefetchApplied = sm.applyClauseCandidates(
            [
                ConversionCandidate(text: "良い", reading: "いい"),
                ConversionCandidate(text: "好い", reading: "いい"),
            ],
            forClauseIndex: 1,
            reading: "いい",
            revision: revision
        )
        #expect(prefetchApplied == .handled([]))
        #expect(sm.state.displayText == "今日はいい天気")

        // 取得済みの第 2 文節で ↓ を押すと追加再変換なしで候補ウィンドウが開き、元表記「いい」が先頭維持
        let openCandidates = sm.handle(KeyEvent(key: .downArrow))
        #expect(
            openCandidates == .handled([
                .updateClauseCandidates(
                    [
                        ConversionCandidate(text: "いい", reading: "いい"),
                        ConversionCandidate(text: "良い", reading: "いい"),
                        ConversionCandidate(text: "好い", reading: "いい"),
                    ],
                    selectedIndex: 0,
                    anchorUTF16Offset: 3
                ),
            ])
        )

        // さらに ↓ で第 2 候補「良い」へ移動
        _ = sm.handle(KeyEvent(key: .downArrow))
        #expect(sm.state.displayText == "今日は良い天気")

        // 第 3 文節へ移動 → 第 2 文節へ戻る際はキャッシュ済み（.loaded）のため再変換を発行しない
        _ = sm.handle(KeyEvent(key: .rightArrow))
        #expect(sm.handle(KeyEvent(key: .rightArrow)) == .handled([])) // 末尾での → は No-op

        let backToSecond = sm.handle(KeyEvent(key: .leftArrow))
        if case .handled(let backEffects) = backToSecond {
            let hasReconvert = backEffects.contains {
                if case .requestClauseConversion = $0 { return true }
                return false
            }
            #expect(hasReconvert == false)
        } else {
            Issue.record("← は handled であるべき")
        }
    }

    @Test("サロゲートペア（絵文字）を含む前文節でも anchorUTF16Offset が UTF-16 単位で正確")
    func anchorUTF16OffsetHandlesSurrogatePairsAccurately() {
        var sm = InputStateMachine()
        for ch in "ai" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        let emojiSurface = "🚀✨" // "🚀" は UTF-16 で 2 コード単位、"✨" は 1 コード単位 → 計 3
        let result = InitialConversionResult(
            clauses: [
                ConversionClause(reading: "あ", originalSurface: emojiSurface, candidatesState: .loaded),
                ConversionClause(reading: "い", originalSurface: "目標", candidatesState: .loaded),
            ],
            fullCandidates: [ConversionCandidate(text: "\(emojiSurface)目標", reading: "あい")]
        )
        _ = sm.applyInitialConversion(result)

        let moveRight = sm.handle(KeyEvent(key: .rightArrow))
        if case .handled(let effects) = moveRight,
           case .updateMarkedClauses(let presentation) = effects.first {
            #expect(presentation.anchorUTF16Offset == emojiSurface.utf16.count)
            #expect(presentation.anchorUTF16Offset == 3)
        } else {
            Issue.record("updateMarkedClauses が返るべき")
        }
    }

    @Test("自動リランク差し替え後の再変換でも現在 surface と originalSurface（元 1 位）が保持・重複排除される")
    func preservesCurrentAndOriginalSurfaceAfterAutoRerank() {
        var clause = ConversionClause(
            reading: "こうせい",
            originalSurface: "構成",
            candidatesState: .initialOnly
        ).replacingPrimarySurfaceWithAutoRerank("校正")

        #expect(clause.surface == "校正")
        #expect(clause.originalSurface == "構成")
        #expect(clause.wasAutoReranked == true)

        clause.applyCandidates(
            [
                ConversionCandidate(text: "公正", reading: "こうせい"),
                ConversionCandidate(text: "校正", reading: "こうせい"),
                ConversionCandidate(text: "厚生", reading: "こうせい"),
            ],
            preservingCurrentSurface: true
        )

        #expect(clause.candidates.map(\.text) == ["校正", "構成", "公正", "厚生"])
        #expect(clause.surface == "校正")
    }

    @Test("Shift + ← / Shift + → による文節伸縮と残余再分割・境界ガード（最小長・末尾・固定英字）")
    func clauseResizeShrinkExpandAndBoundaries() {
        let initialSession = ConversionSession(
            originalSegments: [.kana("きょうは"), .alphanumeric("Git"), .kana("を")],
            candidates: [ConversionCandidate(text: "きょうはGitを", reading: "きょうはGitを")]
        )
        var sm = InputStateMachine(state: .converting(initialSession))

        let initial = InitialConversionResult(
            clauses: [
                ConversionClause(reading: "きょうは", originalSurface: "今日は", kind: .kana),
                ConversionClause.fixedAlphanumeric("Git"),
                ConversionClause(reading: "を", originalSurface: "を", kind: .kana),
            ],
            fullCandidates: [ConversionCandidate(text: "今日はGitを", reading: "きょうはGitを")]
        )
        _ = sm.applyInitialConversion(initial)

        // 右隣が固定英字区間（Git）のときの Shift + → は No-op
        #expect(sm.handle(KeyEvent(key: .rightArrow, modifiers: .shift)) == .handled([]))

        // Shift + ← で「きょうは」を 1 文字縮める → 「きょう」＋残余「は」（固定英字 Git は跨がない）
        let shrinkAction = sm.handle(KeyEvent(key: .leftArrow, modifiers: .shift))
        guard case .handled(let shrinkEffects) = shrinkAction,
              case .requestClauseConversion(.resizeClause(
                  let clauseIndex,
                  let focusedReading,
                  let trailingReading,
                  _,
                  let revision
              )) = shrinkEffects.first else {
            Issue.record("Shift + ← で resizeClause が発行されるべき")
            return
        }
        #expect(clauseIndex == 0)
        #expect(focusedReading == "きょう")
        #expect(trailingReading == "は")

        if case .converting(let session) = sm.state {
            // 非同期完了前でも全読み連結の不変条件が保たれていること
            #expect(session.clauses.map(\.reading).joined() == "きょうはGitを")
            #expect(session.clauses.map(\.kind) == [.kana, .kana, .alphanumeric, .kana])
        } else {
            Issue.record("converting 状態であるべき")
        }

        // 伸縮再変換結果を反映
        let resizedApplied = sm.applyResizedClauses(
            focusedCandidates: [
                ConversionCandidate(text: "今日", reading: "きょう"),
                ConversionCandidate(text: "京", reading: "きょう"),
            ],
            trailingClauses: [
                ConversionClause(reading: "は", originalSurface: "は", kind: .kana),
            ],
            forClauseIndex: 0,
            focusedReading: "きょう",
            trailingKanaReading: "は",
            revision: revision
        )
        if case .handled(let applyEffects) = resizedApplied {
            #expect(!applyEffects.isEmpty)
        }
        #expect(sm.state.displayText == "今日はGitを")

        // Shift + → で再び「は」を吸収して「きょうは」へ伸ばす（残余なし）
        let expandAction = sm.handle(KeyEvent(key: .rightArrow, modifiers: .shift))
        guard case .handled(let expandEffects) = expandAction,
              case .requestClauseConversion(.resizeClause(
                  let expIndex,
                  let expReading,
                  let expTrailing,
                  _,
                  let expRevision
              )) = expandEffects.first else {
            Issue.record("Shift + → で resizeClause が発行されるべき")
            return
        }
        #expect(expIndex == 0)
        #expect(expReading == "きょうは")
        #expect(expTrailing == nil)

        _ = sm.applyResizedClauses(
            focusedCandidates: [ConversionCandidate(text: "今日は", reading: "きょうは")],
            trailingClauses: [],
            forClauseIndex: 0,
            focusedReading: "きょうは",
            trailingKanaReading: nil,
            revision: expRevision
        )

        // 固定英字区間（Git）にフォーカス移動した状態では Shift + ← / → ともに No-op
        _ = sm.handle(KeyEvent(key: .rightArrow))
        #expect(sm.handle(KeyEvent(key: .leftArrow, modifiers: .shift)) == .handled([]))
        #expect(sm.handle(KeyEvent(key: .rightArrow, modifiers: .shift)) == .handled([]))

        // 末尾の 1 文字文節「を」では Shift + ←（最小長 1）も Shift + →（末尾）も No-op
        _ = sm.handle(KeyEvent(key: .rightArrow))
        #expect(sm.handle(KeyEvent(key: .leftArrow, modifiers: .shift)) == .handled([]))
        #expect(sm.handle(KeyEvent(key: .rightArrow, modifiers: .shift)) == .handled([]))
    }

    @Test("確定・Esc・Backspace・追加入力・F7 種別変換（全体適用）・遅延結果ガード・修飾キー透過")
    func commitEscapeBackspaceTransformStaleGuardsAndModifierPassThrough() {
        // 1. 複数文節で一部候補変更後に Enter 確定
        var (sm1, rev1) = makeThreeClauseSessionMachine()
        _ = sm1.handle(KeyEvent(key: .rightArrow))
        _ = sm1.applyClauseCandidates(
            [ConversionCandidate(text: "良い", reading: "いい")],
            forClauseIndex: 1,
            reading: "いい",
            revision: rev1
        )
        _ = sm1.handle(KeyEvent(key: .space)) // 候補ウィンドウ表示
        _ = sm1.handle(KeyEvent(key: .space)) // 「良い」を選択
        #expect(sm1.handle(KeyEvent(key: .enter)) == .handled([.commitText("今日は良い天気")]))
        #expect(sm1.state == .idle)

        // 2. Esc で元の KanaComposition へ復帰
        var (sm2, _) = makeThreeClauseSessionMachine()
        #expect(sm2.handle(KeyEvent(key: .escape)) == .handled([.updateMarkedText("きょうはいいてんき")]))
        if case .composingKana(let comp) = sm2.state {
            #expect(comp.displayText == "きょうはいいてんき")
        } else {
            Issue.record("Esc で composingKana へ戻るべき")
        }

        // 3. Backspace で元読み末尾 1 文字削除
        var (sm3, _) = makeThreeClauseSessionMachine()
        #expect(sm3.handle(KeyEvent(key: .backspace)) == .handled([.updateMarkedText("きょうはいいてん")]))

        // 4. 変換中の通常文字追加入力で全選択文節を確定し新規入力を開始
        var (sm4, _) = makeThreeClauseSessionMachine()
        let typing = sm4.handle(KeyEvent(key: .character("a")))
        #expect(typing == .handled([.commitText("今日はいい天気"), .updateMarkedText("あ")]))

        // 5. 古い revision・不一致 reading・種別変換中（F7 全体適用後）の遅延適用は安全に無視される
        var (sm5, rev5) = makeThreeClauseSessionMachine()
        let staleRevision = sm5.applyClauseCandidates(
            [ConversionCandidate(text: "京は", reading: "きょうは")],
            forClauseIndex: 0,
            reading: "きょうは",
            revision: rev5 &+ 99
        )
        #expect(staleRevision == .handled([]))

        let mismatchedReading = sm5.applyClauseCandidates(
            [ConversionCandidate(text: "別読み", reading: "べつ")],
            forClauseIndex: 0,
            reading: "べつ",
            revision: rev5
        )
        #expect(mismatchedReading == .handled([]))

        // 判断 3（案 B）: F7 は全体へ適用
        #expect(sm5.handle(KeyEvent(key: .functionKey(7))) == .handled([.updateMarkedText("キョウハイイテンキ"), .hideCandidates]))
        let lateDuringTransform = sm5.applyClauseCandidates(
            [ConversionCandidate(text: "京は", reading: "きょうは")],
            forClauseIndex: 0,
            reading: "きょうは",
            revision: rev5
        )
        #expect(lateDuringTransform == .handled([]))
        #expect(sm5.state.displayText == "キョウハイイテンキ")

        // 6. Cmd / Option / Ctrl と ← / → の併用は透過する
        var (sm6, _) = makeThreeClauseSessionMachine()
        #expect(sm6.handle(KeyEvent(key: .leftArrow, modifiers: .command)) == .passThrough)
        #expect(sm6.handle(KeyEvent(key: .rightArrow, modifiers: .command)) == .passThrough)
        #expect(sm6.handle(KeyEvent(key: .leftArrow, modifiers: .option)) == .passThrough)
        #expect(sm6.handle(KeyEvent(key: .rightArrow, modifiers: .control)) == .passThrough)
    }

    @Test("AzooKeyConverter の reconvertResizedClause が注目文節再変換と残余再分割を安全に実行する")
    func reconvertResizedClauseEndToEnd() {
        let converter = AzooKeyConverter()
        let resized = converter.reconvertResizedClause(
            focusedReading: "きょう",
            trailingKanaReading: "はいいてんき",
            baseContext: .empty,
            precedingSessionText: "",
            followingAfterTrailingText: ""
        )

        #expect(!resized.focusedCandidates.isEmpty)
        #expect(!resized.trailingClauses.isEmpty)
        #expect(resized.trailingClauses.map(\.reading).joined() == "はいいてんき")

        // 機密入力欄でもエラーなく動作する
        let secureResized = converter.reconvertResizedClause(
            focusedReading: "きょう",
            trailingKanaReading: "はいいてんき",
            baseContext: .secure,
            precedingSessionText: "秘密",
            followingAfterTrailingText: "秘密"
        )
        #expect(!secureResized.focusedCandidates.isEmpty)
        #expect(secureResized.trailingClauses.map(\.reading).joined() == "はいいてんき")
    }

    @Test("初回変換到着前は ← / → / Shift+← / Shift+→ をすべて No-op で抑止し到着反映を壊さない")
    func initialConversionPendingGuardsResizeAndArrowKeys() {
        var sm = InputStateMachine()
        for ch in "kyouhaiitenki" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        // applyInitialConversion 到着前はすべて No-op
        #expect(sm.handle(KeyEvent(key: .leftArrow)) == .handled([]))
        #expect(sm.handle(KeyEvent(key: .rightArrow)) == .handled([]))
        #expect(sm.handle(KeyEvent(key: .leftArrow, modifiers: .shift)) == .handled([]))
        #expect(sm.handle(KeyEvent(key: .rightArrow, modifiers: .shift)) == .handled([]))

        // その後、初回一括変換が正常に反映されること
        let initialResult = InitialConversionResult(
            clauses: [
                ConversionClause(reading: "きょうは", originalSurface: "今日は", candidatesState: .initialOnly),
                ConversionClause(reading: "いい", originalSurface: "いい", candidatesState: .initialOnly),
                ConversionClause(reading: "てんき", originalSurface: "天気", candidatesState: .initialOnly),
            ],
            fullCandidates: [ConversionCandidate(text: "今日はいい天気", reading: "きょうはいいてんき")]
        )
        let applied = sm.applyInitialConversion(initialResult)
        if case .handled(let effects) = applied {
            #expect(effects.count == 2)
        } else {
            Issue.record("applyInitialConversion が handled を返すべき")
        }
        #expect(sm.state.displayText == "今日はいい天気")
    }

    @Test("プリフェッチ完了前に別文節へ移動すると離脱元が .initialOnly に戻り再訪時に再取得できる")
    func focusMoveAwayFromLoadingClauseResetsToInitialOnlyForRetry() {
        var (sm, _) = makeThreeClauseSessionMachine()

        // 第 2 文節へ移動 → .loading になりプリフェッチ発行
        let firstMove = sm.handle(KeyEvent(key: .rightArrow))
        guard case .handled(let firstEffects) = firstMove else {
            Issue.record("→ は handled であるべき")
            return
        }
        #expect(firstEffects.contains {
            if case .requestClauseConversion(.reconvertFocusedClause(let idx, _, _, _)) = $0 {
                return idx == 1
            }
            return false
        })

        // 結果到着前に第 3 文節へ移動 → 離脱した第 2 文節は .initialOnly に戻る
        _ = sm.handle(KeyEvent(key: .rightArrow))
        if case .converting(let session) = sm.state {
            #expect(session.clauses[1].candidatesState == .initialOnly)
            #expect(session.clauses[2].candidatesState == .loading)
        } else {
            Issue.record("converting 状態であるべき")
        }

        // 再び第 2 文節へ戻ると再変換が確実に再発行される
        let backMove = sm.handle(KeyEvent(key: .leftArrow))
        guard case .handled(let backEffects) = backMove else {
            Issue.record("← は handled であるべき")
            return
        }
        #expect(backEffects.contains {
            if case .requestClauseConversion(.reconvertFocusedClause(let idx, let reading, _, _)) = $0 {
                return idx == 1 && reading == "いい"
            }
            return false
        })
    }

    @Test("初回変換開始直後は仮候補ウィンドウを出さず、到着前の Space / ↑ / ↓ でも表示しない")
    func beginConversionDefersCandidatesUntilInitialConversionArrives() {
        var multiSM = InputStateMachine()
        for ch in "kyouhaiitenki" {
            _ = multiSM.handle(KeyEvent(key: .character(String(ch))))
        }

        let startAction = multiSM.handle(KeyEvent(key: .space))
        #expect(
            startAction == .handled([
                .requestConversion(segments: [.kana("きょうはいいてんき")]),
                .updateMarkedText("きょうはいいてんき"),
            ])
        )

        // 到着前の候補ナビゲーション連打でも仮候補ウィンドウを出さない
        #expect(multiSM.handle(KeyEvent(key: .space)) == .handled([]))
        #expect(multiSM.handle(KeyEvent(key: .space, modifiers: .shift)) == .handled([]))
        #expect(multiSM.handle(KeyEvent(key: .downArrow)) == .handled([]))
        #expect(multiSM.handle(KeyEvent(key: .upArrow)) == .handled([]))

        // 複数文節到着時は非表示のまま維持
        let multiApplied = multiSM.applyInitialConversion(
            InitialConversionResult(
                clauses: [
                    ConversionClause(reading: "きょうは", originalSurface: "今日は", candidatesState: .initialOnly),
                    ConversionClause(reading: "いいてんき", originalSurface: "いい天気", candidatesState: .initialOnly),
                ],
                fullCandidates: [ConversionCandidate(text: "今日はいい天気", reading: "きょうはいいてんき")]
            )
        )
        if case .handled(let effects) = multiApplied {
            #expect(effects.contains(.hideCandidates))
        } else {
            Issue.record("applyInitialConversion が handled を返すべき")
        }

        // 単一文節到着時は初めて候補ウィンドウを表示する
        var singleSM = InputStateMachine()
        for ch in "nihon" {
            _ = singleSM.handle(KeyEvent(key: .character(String(ch))))
        }
        #expect(
            singleSM.handle(KeyEvent(key: .space)) == .handled([
                .requestConversion(segments: [.kana("にほん")]),
                .updateMarkedText("にほん"),
            ])
        )
        let singleCandidates = [
            ConversionCandidate(text: "日本", reading: "にほん"),
            ConversionCandidate(text: "二本", reading: "にほん"),
        ]
        let singleApplied = singleSM.applyInitialConversion(
            InitialConversionResult(
                clauses: [
                    ConversionClause(
                        reading: "にほん",
                        originalSurface: "日本",
                        candidates: singleCandidates,
                        candidatesState: .loaded
                    ),
                ],
                fullCandidates: singleCandidates
            )
        )
        if case .handled(let effects) = singleApplied {
            #expect(
                effects.contains(
                    .updateClauseCandidates(singleCandidates, selectedIndex: 0, anchorUTF16Offset: 0)
                )
            )
        } else {
            Issue.record("単一文節の applyInitialConversion が handled を返すべき")
        }
    }
}
