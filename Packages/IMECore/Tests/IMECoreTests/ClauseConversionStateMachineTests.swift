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

        // 文節変換中（.clause モード）の F7 は注目文節（第 1 文節）のみへ適用し、他文節は維持する
        let f7Action = sm5.handle(KeyEvent(key: .functionKey(7)))
        #expect(
            f7Action == .handled([
                .updateMarkedClauses(
                    MarkedTextPresentation(
                        spans: [
                            MarkedTextSpan(text: "キョウハ", isFocused: true, clauseIndex: 0),
                            MarkedTextSpan(text: "いい", isFocused: false, clauseIndex: 1),
                            MarkedTextSpan(text: "天気", isFocused: false, clauseIndex: 2),
                        ],
                        selectionUTF16Offset: "キョウハ".utf16.count,
                        anchorUTF16Offset: 0
                    )
                ),
                .hideCandidates,
            ])
        )
        // 種別変換適用後に届いたプリフェッチは表示を上書きせず裏側の候補キャッシュのみ静かに更新する
        let lateDuringTransform = sm5.applyClauseCandidates(
            [ConversionCandidate(text: "京は", reading: "きょうは")],
            forClauseIndex: 0,
            reading: "きょうは",
            revision: rev5
        )
        #expect(lateDuringTransform == .handled([]))
        #expect(sm5.state.displayText == "キョウハいい天気")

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

    // MARK: - 要件 2：複数文節変換中の注目文節単位種別変換

    @Test("複数文節変換中に注目文節のみへ F6〜F10 / Ctrl+J,K,L を適用し、他文節維持・別文節移動・確定ができる")
    func clauseLevelTextTransformsPreserveOtherClausesAndCommit() {
        var (sm, _) = makeThreeClauseSessionMachine()
        #expect(sm.state.displayText == "今日はいい天気")

        // 第 2 文節（「いい」）へ移動し F7（全角カタカナ）→ 「今日はイイ天気」
        _ = sm.handle(KeyEvent(key: .rightArrow))
        let f7Second = sm.handle(KeyEvent(key: .functionKey(7)))
        #expect(
            f7Second == .handled([
                .updateMarkedClauses(
                    MarkedTextPresentation(
                        spans: [
                            MarkedTextSpan(text: "今日は", isFocused: false, clauseIndex: 0),
                            MarkedTextSpan(text: "イイ", isFocused: true, clauseIndex: 1),
                            MarkedTextSpan(text: "天気", isFocused: false, clauseIndex: 2),
                        ],
                        selectionUTF16Offset: "今日はイイ".utf16.count,
                        anchorUTF16Offset: "今日は".utf16.count
                    )
                ),
                .hideCandidates,
            ])
        )

        // 第 3 文節（「天気」）へ移動し F8（半角カタカナ）→ 「今日はイイﾃﾝｷ」
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.handle(KeyEvent(key: .functionKey(8)))
        #expect(sm.state.displayText == "今日はイイﾃﾝｷ")

        // 第 1 文節（「今日は」）へ戻り Ctrl+J（ひらがな）→ 「きょうはイイﾃﾝｷ」
        _ = sm.handle(KeyEvent(key: .leftArrow))
        _ = sm.handle(KeyEvent(key: .leftArrow))
        _ = sm.handle(KeyEvent(key: .character("j"), modifiers: .control))
        #expect(sm.state.displayText == "きょうはイイﾃﾝｷ")

        // Enter で全表記を連結確定して idle へ
        #expect(sm.handle(KeyEvent(key: .enter)) == .handled([.commitText("きょうはイイﾃﾝｷ")]))
        #expect(sm.state == .idle)
    }

    @Test("文節単位で F10 / Ctrl+L / F9 を連続押下すると該当文節のみ大小文字ローテーションし、アンカー位置も再計算される")
    func clauseLevelAlphanumericRotationAndAnchorRecalculation() {
        var (sm, _) = makeThreeClauseSessionMachine()

        // 第 1 文節（「きょうは」）で F10 / Ctrl+L 連続押下
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "kyouhaいい天気")
        _ = sm.handle(KeyEvent(key: .character("l"), modifiers: .control))
        #expect(sm.state.displayText == "KYOUHAいい天気")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "Kyouhaいい天気")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "kyouhaいい天気")

        // 第 1 文節の文字数変化（"今日は"(3) → "kyouha"(6)）後、第 2 文節へ移動すると anchorUTF16Offset が 6 になる
        let moveRight = sm.handle(KeyEvent(key: .rightArrow))
        if case .handled(let effects) = moveRight,
           let markedEffect = effects.first(where: {
               if case .updateMarkedClauses = $0 { return true }
               return false
           }),
           case .updateMarkedClauses(let presentation) = markedEffect {
            #expect(presentation.anchorUTF16Offset == "kyouha".utf16.count)
            #expect(presentation.anchorUTF16Offset == 6)
        } else {
            Issue.record("updateMarkedClauses が返るべき")
        }

        // 第 3 文節（「てんき」）へ移動し F9 連続押下
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.handle(KeyEvent(key: .functionKey(9)))
        #expect(sm.state.displayText == "kyouhaいいｔｅｎｋｉ")
        _ = sm.handle(KeyEvent(key: .functionKey(9)))
        #expect(sm.state.displayText == "kyouhaいいＴＥＮＫＩ")
        _ = sm.handle(KeyEvent(key: .functionKey(9)))
        #expect(sm.state.displayText == "kyouhaいいＴｅｎｋｉ")
        _ = sm.handle(KeyEvent(key: .functionKey(9)))
        #expect(sm.state.displayText == "kyouhaいいｔｅｎｋｉ")

        // 別文節へ移動してから第 3 文節へ戻って F9 を押すと続き（ＴＥＮＫＩ）へ進む
        _ = sm.handle(KeyEvent(key: .leftArrow))
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.handle(KeyEvent(key: .functionKey(9)))
        #expect(sm.state.displayText == "kyouhaいいＴＥＮＫＩ")
    }

    @Test("文節種別変換後に Space / ↓ で通常候補へ復帰する際、選択インデックスが次候補へ飛ばず他文節の種別変換も維持される")
    func clauseTransformReturnToCandidatesPreservesSelectedIndexAndOtherTransforms() {
        var (sm, revision) = makeThreeClauseSessionMachine()

        // 第 1 文節に F7 を適用しておく（「キョウハいい天気」）
        _ = sm.handle(KeyEvent(key: .functionKey(7)))
        #expect(sm.state.displayText == "キョウハいい天気")

        // 第 3 文節（「天気」）へ移動して候補をロード済みにしておく
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.applyClauseCandidates(
            [
                ConversionCandidate(text: "天気", reading: "てんき"),
                ConversionCandidate(text: "転機", reading: "てんき"),
                ConversionCandidate(text: "てんき", reading: "てんき"),
            ],
            forClauseIndex: 2,
            reading: "てんき",
            revision: revision
        )

        // ケース A: selectedIndex == 0 の状態で F7（「テンキ」）→ Space で通常候補復帰
        _ = sm.handle(KeyEvent(key: .functionKey(7)))
        #expect(sm.state.displayText == "キョウハいいテンキ")

        let returnViaSpace = sm.handle(KeyEvent(key: .space))
        #expect(
            returnViaSpace == .handled([
                .updateMarkedClauses(
                    MarkedTextPresentation(
                        spans: [
                            MarkedTextSpan(text: "キョウハ", isFocused: false, clauseIndex: 0),
                            MarkedTextSpan(text: "いい", isFocused: false, clauseIndex: 1),
                            MarkedTextSpan(text: "天気", isFocused: true, clauseIndex: 2),
                        ],
                        selectionUTF16Offset: "キョウハいい天気".utf16.count,
                        anchorUTF16Offset: "キョウハいい".utf16.count
                    )
                ),
                .updateClauseCandidates(
                    [
                        ConversionCandidate(text: "天気", reading: "てんき"),
                        ConversionCandidate(text: "転機", reading: "てんき"),
                        ConversionCandidate(text: "てんき", reading: "てんき"),
                    ],
                    selectedIndex: 0,
                    anchorUTF16Offset: "キョウハいい".utf16.count
                ),
            ])
        )
        // 第 1 文節の「キョウハ」は維持され、第 3 文節は index 0（「天気」）のままで次候補へ飛ばないこと
        #expect(sm.state.displayText == "キョウハいい天気")

        // 次の Space で初めて index 1（「転機」）へ進む
        _ = sm.handle(KeyEvent(key: .space))
        #expect(sm.state.displayText == "キョウハいい転機")

        // ケース B: selectedIndex == 1（「転機」）の状態で F10（「tenki」）→ ↓ で復帰しても index 1 のまま
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "キョウハいいtenki")

        let returnViaDown = sm.handle(KeyEvent(key: .downArrow))
        if case .handled(let effects) = returnViaDown {
            #expect(effects.contains {
                if case .updateMarkedClauses(let p) = $0 {
                    return p.fullText == "キョウハいい転機"
                }
                return false
            })
            #expect(effects.contains {
                if case .updateClauseCandidates(_, let idx, _) = $0 {
                    return idx == 1
                }
                return false
            })
        } else {
            Issue.record("↓ による復帰は handled であるべき")
        }
        #expect(sm.state.displayText == "キョウハいい転機")

        // ケース C: 未取得（.initialOnly）文節で種別変換 → Space 復帰時に reconvertFocusedClause が発行される
        var (smUnloaded, _) = makeThreeClauseSessionMachine()
        _ = smUnloaded.handle(KeyEvent(key: .functionKey(7))) // 第 1 文節（.initialOnly）→ キョウハ
        let spaceFromUnloaded = smUnloaded.handle(KeyEvent(key: .space))
        guard case .handled(let unloadedEffects) = spaceFromUnloaded else {
            Issue.record("Space は handled であるべき")
            return
        }
        #expect(unloadedEffects.contains {
            if case .requestClauseConversion(.reconvertFocusedClause(let idx, let reading, _, _)) = $0 {
                return idx == 0 && reading == "きょうは"
            }
            return false
        })
        #expect(unloadedEffects.contains {
            if case .updateMarkedClauses(let p) = $0 {
                return p.fullText == "今日はいい天気"
            }
            return false
        })
        #expect(unloadedEffects.contains {
            if case .updateClauseCandidates(_, let idx, _) = $0 {
                return idx == 0
            }
            return false
        })
    }

    @Test("文節伸縮で拗音（sha → しゃ）の途中で分断されても安全に標準ローマ字へフォールバックし、非同期伸縮反映でも種別変換を維持する")
    func clauseTransformAfterResizeAcrossYoonBoundaryAndInFlightResize() {
        var sm = InputStateMachine()
        for ch in "shakai" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        let initial = InitialConversionResult(
            clauses: [
                ConversionClause(
                    reading: "しゃかい",
                    originalSurface: "社会",
                    candidates: [ConversionCandidate(text: "社会", reading: "しゃかい")],
                    candidatesState: .loaded
                ),
            ],
            fullCandidates: [ConversionCandidate(text: "社会", reading: "しゃかい")]
        )
        _ = sm.applyInitialConversion(initial)

        // Shift+← を 3 回押して "しゃかい" → "し" | "ゃかい"（拗音「しゃ」の途中で分割）
        _ = sm.handle(KeyEvent(key: .leftArrow, modifiers: .shift)) // しゃか | い
        _ = sm.handle(KeyEvent(key: .leftArrow, modifiers: .shift)) // しゃ | かい
        let thirdShrink = sm.handle(KeyEvent(key: .leftArrow, modifiers: .shift)) // し | ゃかい
        guard case .handled(let shrinkEffects) = thirdShrink,
              case .requestClauseConversion(.resizeClause(_, _, _, _, let revision)) = shrinkEffects.first else {
            Issue.record("3 回目の Shift+← で resizeClause が発行されるべき")
            return
        }

        // 伸縮結果の到着前に第 1 文節（「し」）へ F10 → "shi"（標準ローマ字フォールバック）
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "shiゃかい")

        // 遅れて到着した applyResizedClauses は第 1 文節の F10（"shi"）を保持したまま後続文節を反映する
        _ = sm.applyResizedClauses(
            focusedCandidates: [ConversionCandidate(text: "市", reading: "し")],
            trailingClauses: [ConversionClause(reading: "ゃかい", originalSurface: "ゃかい")],
            forClauseIndex: 0,
            focusedReading: "し",
            trailingKanaReading: "ゃかい",
            revision: revision
        )
        #expect(sm.state.displayText == "shiゃかい")

        // 第 2 文節（「ゃかい」）へ移動して F10 → 「ゃ」が "xya" へフォールバックし "xyakai" になる
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "shixyakai")

        // F7 でも「ャカイ」へ正常変換される
        _ = sm.handle(KeyEvent(key: .functionKey(7)))
        #expect(sm.state.displayText == "shiャカイ")
    }

    @Test("かな＋Shift 一時英数混在の複数文節変換で各文節が独立して F6〜F10 および大小文字ローテーションできる")
    func clauseTransformOnMixedKanaAndAlphanumericClauses() {
        var sm = InputStateMachine()
        for ch in "kyouha" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        for ch in "it" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .character("H"), modifiers: .shift))
        for ch in "ub" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        let initial = InitialConversionResult(
            clauses: [
                ConversionClause(reading: "きょうは", originalSurface: "今日は", kind: .kana),
                ConversionClause.fixedAlphanumeric("GitHub"),
            ],
            fullCandidates: [ConversionCandidate(text: "今日はGitHub", reading: "きょうはGitHub")]
        )
        _ = sm.applyInitialConversion(initial)

        // 第 1 文節（「今日は」）へ F10 → 「kyouhaGitHub」→「KYOUHAGitHub」（第 2 文節は不変）
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "kyouhaGitHub")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "KYOUHAGitHub")

        // 第 2 文節（固定英字「GitHub」）へ移動し F10 連続押下（4 状態循環）
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "KYOUHAGitHub")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "KYOUHAgithub")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "KYOUHAGITHUB")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "KYOUHAGithub")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "KYOUHAGitHub")

        // 第 2 文節で F9（全角英数）→ 元の大小文字の全角から循環
        _ = sm.handle(KeyEvent(key: .functionKey(9)))
        #expect(sm.state.displayText == "KYOUHAＧｉｔＨｕｂ")
        _ = sm.handle(KeyEvent(key: .functionKey(9)))
        #expect(sm.state.displayText == "KYOUHAｇｉｔｈｕｂ")

        // 第 2 文節で F7（カタカナ）は英字のまま維持
        _ = sm.handle(KeyEvent(key: .functionKey(7)))
        #expect(sm.state.displayText == "KYOUHAGitHub")
    }

    @Test("JIS かな入力モードの複数文節変換でも注目文節の生打鍵（濁点合成含む）が正確に種別変換される")
    func clauseTransformInJISKanaMode() {
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .kana))
        // a(ち) + t(か) + @(゛) → 「ちが」、f(は) + [(゜) → 「ぱ」
        _ = sm.handle(KeyEvent(key: .character("a"), physicalKeyCode: JISKanaKeyCode.ansiA))
        _ = sm.handle(KeyEvent(key: .character("t"), physicalKeyCode: JISKanaKeyCode.ansiT))
        _ = sm.handle(KeyEvent(key: .character("@"), physicalKeyCode: JISKanaKeyCode.ansiLeftBracket))
        _ = sm.handle(KeyEvent(key: .character("f"), physicalKeyCode: JISKanaKeyCode.ansiF))
        _ = sm.handle(KeyEvent(key: .character("["), physicalKeyCode: JISKanaKeyCode.ansiRightBracket))
        #expect(sm.state.displayText == "ちがぱ")

        _ = sm.handle(KeyEvent(key: .space))
        let initial = InitialConversionResult(
            clauses: [
                ConversionClause(reading: "ちが", originalSurface: "血が"),
                ConversionClause(reading: "ぱ", originalSurface: "パ"),
            ],
            fullCandidates: [ConversionCandidate(text: "血がパ", reading: "ちがぱ")]
        )
        _ = sm.applyInitialConversion(initial)

        // 第 1 文節（「ちが」生打鍵 "at@"）のみ F10 / F9
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "at@パ")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "AT@パ")

        // 第 2 文節（「ぱ」生打鍵 "f["）のみ F8 / F10
        _ = sm.handle(KeyEvent(key: .rightArrow))
        _ = sm.handle(KeyEvent(key: .functionKey(8)))
        #expect(sm.state.displayText == "AT@ﾊﾟ")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "AT@f[")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "AT@F[")
    }

    @Test("単一文節（.clause モード）の種別変換から Space 復帰しても選択インデックスが飛ばず Enter 確定できる")
    func singleClauseModeTransformAndReturnWithoutSkippingIndex() {
        var sm = InputStateMachine()
        for ch in "nihon" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))

        let candidates = [
            ConversionCandidate(text: "日本", reading: "にほん"),
            ConversionCandidate(text: "二本", reading: "にほん"),
        ]
        _ = sm.applyInitialConversion(
            InitialConversionResult(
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
        )

        // F7 → ニホン、候補ウィンドウ非表示
        _ = sm.handle(KeyEvent(key: .functionKey(7)))
        #expect(sm.state.displayText == "ニホン")

        // F10 連続押下
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "nihon")
        _ = sm.handle(KeyEvent(key: .functionKey(10)))
        #expect(sm.state.displayText == "NIHON")

        // Space で通常候補へ復帰（index 0「日本」のまま・index 1「二本」へ飛ばない）
        let backToKanji = sm.handle(KeyEvent(key: .space))
        #expect(
            backToKanji == .handled([
                .updateMarkedClauses(
                    MarkedTextPresentation(
                        spans: [MarkedTextSpan(text: "日本", isFocused: true, clauseIndex: 0)],
                        selectionUTF16Offset: 2,
                        anchorUTF16Offset: 0
                    )
                ),
                .updateClauseCandidates(candidates, selectedIndex: 0, anchorUTF16Offset: 0),
            ])
        )
        #expect(sm.state.displayText == "日本")

        // もう 1 回 Space で「二本」へ進み Enter 確定
        _ = sm.handle(KeyEvent(key: .space))
        #expect(sm.state.displayText == "二本")
        #expect(sm.handle(KeyEvent(key: .enter)) == .handled([.commitText("二本")]))
    }
}
