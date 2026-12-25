import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary
import Testing
@testable import IMECore

@Suite("ClauseContextComposer と文節再変換文脈のテスト")
struct ClauseContextComposerTests {
    private struct StubBaseConverter: ContextAwareConverter {
        let candidates: [ConversionCandidate]

        func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
            candidates
        }
    }

    private func makeSampleClauses() -> [ConversionClause] {
        [
            ConversionClause(
                reading: "きしゃの",
                originalSurface: "貴社の",
                kind: .kana,
                candidates: [
                    ConversionCandidate(text: "貴社の", reading: "きしゃの"),
                    ConversionCandidate(text: "記者の", reading: "きしゃの"),
                ],
                selectedIndex: 0,
                candidatesState: .loaded
            ),
            ConversionClause(
                reading: "きしゃが",
                originalSurface: "記者が",
                kind: .kana,
                candidates: [
                    ConversionCandidate(text: "記者が", reading: "きしゃが"),
                    ConversionCandidate(text: "汽車が", reading: "きしゃが"),
                ],
                selectedIndex: 0,
                candidatesState: .initialOnly
            ),
            ConversionClause(
                reading: "きしゃした",
                originalSurface: "帰社した",
                kind: .kana,
                candidates: [
                    ConversionCandidate(text: "帰社した", reading: "きしゃした"),
                ],
                selectedIndex: 0,
                candidatesState: .initialOnly
            ),
        ]
    }

    @Test("先頭・中間・末尾の各文節で前後文節表記が precedingText / followingText へ合成される")
    func composesPrecedingAndFollowingClausesForEachPosition() {
        let clauses = makeSampleClauses()
        let base = InputContext(
            appName: "Notes",
            bundleIdentifier: "com.apple.Notes",
            windowTitle: "取材メモ",
            precedingText: "昨日、",
            followingText: "とのことです。",
            isSecureField: false,
            isHistoryFallback: false
        )

        // 先頭文節（index 0）: 前は外部のみ、後は後続2文節＋外部直後
        let first = ClauseContextComposer.compose(baseContext: base, clauses: clauses, focusedIndex: 0)
        #expect(first.precedingText == "昨日、")
        #expect(first.followingText == "記者が帰社したとのことです。")
        #expect(first.windowTitle == "取材メモ")
        #expect(first.hasSessionFollowingContext == true)
        #expect(first.isSecureField == false)

        // 中間文節（index 1）: 前は外部直前＋前文節、後は後続文節＋外部直後
        let middle = ClauseContextComposer.compose(baseContext: base, clauses: clauses, focusedIndex: 1)
        #expect(middle.precedingText == "昨日、貴社の")
        #expect(middle.followingText == "帰社したとのことです。")
        #expect(middle.hasSessionFollowingContext == true)

        // 末尾文節（index 2）: 前は外部直前＋前2文節、後は外部直後のみ
        let last = ClauseContextComposer.compose(baseContext: base, clauses: clauses, focusedIndex: 2)
        #expect(last.precedingText == "昨日、貴社の記者が")
        #expect(last.followingText == "とのことです。")
        #expect(last.hasSessionFollowingContext == false)
    }

    @Test("先行文節の選択変更後は originalSurface ではなく最新の surface が左文脈へ合成される")
    func usesUpdatedSurfaceOfPrecedingClauseInsteadOfOriginalSurface() {
        var clauses = makeSampleClauses()
        clauses[0].selectNext() // "貴社の" -> "記者の"
        #expect(clauses[0].originalSurface == "貴社の")
        #expect(clauses[0].surface == "記者の")

        let base = InputContext(precedingText: "現場で")
        let composed = ClauseContextComposer.compose(baseContext: base, clauses: clauses, focusedIndex: 1)

        #expect(composed.precedingText == "現場で記者の")
    }

    @Test("機密入力欄（InputContext.secure）では前後文節が存在しても一切合成せず .secure を返す")
    func neverComposesContextInSecureField() {
        let clauses = makeSampleClauses()
        let composed = ClauseContextComposer.compose(baseContext: .secure, clauses: clauses, focusedIndex: 1)

        #expect(composed == .secure)
        #expect(composed.isSecureField == true)
        #expect(composed.precedingText == nil)
        #expect(composed.followingText == nil)
        #expect(composed.windowTitle == nil)
        #expect(composed.hasSessionFollowingContext == false)

        let composedDirect = ClauseContextComposer.compose(
            baseContext: .secure,
            precedingSessionText: "秘密の前文節",
            followingSessionText: "秘密の後文節"
        )
        #expect(composedDirect == .secure)
    }

    @Test("isHistoryFallback 時は外部の followingText を完全無視しセッション内後続文節のみ反映する")
    func usesOnlySessionFollowingClausesWhenHistoryFallback() {
        let clauses = makeSampleClauses()
        let base = InputContext(
            windowTitle: "履歴ウィンドウ",
            precedingText: "直前履歴",
            followingText: "外部の無視されるべき右文脈",
            isSecureField: false,
            isHistoryFallback: true
        )

        // 中間文節: セッション内後続文節「帰社した」のみが followingText に入り、外部右文脈は混入しない
        let middle = ClauseContextComposer.compose(baseContext: base, clauses: clauses, focusedIndex: 1)
        #expect(middle.isHistoryFallback == true)
        #expect(middle.precedingText == "直前履歴貴社の")
        #expect(middle.followingText == "帰社した")
        #expect(middle.hasSessionFollowingContext == true)

        // 末尾文節: セッション内後続文節が空のため followingText は nil、hasSessionFollowingContext は false
        let last = ClauseContextComposer.compose(baseContext: base, clauses: clauses, focusedIndex: 2)
        #expect(last.isHistoryFallback == true)
        #expect(last.precedingText == "直前履歴貴社の記者が")
        #expect(last.followingText == nil)
        #expect(last.hasSessionFollowingContext == false)
    }

    @Test("resolveZenzaiMode は v3.2 でセッション内右文脈を通し v3.1 安全弁と既存設定を維持する")
    func resolveZenzaiModeRespectsSessionFollowingContextAndModelSafetyValve() {
        let v32URL = URL(fileURLWithPath: "/tmp/zenz-v3.2-small-Q5_K_M.gguf")
        let v31URL = URL(fileURLWithPath: "/tmp/zenz-v3.1-small.gguf")
        let v32Config = ZenzaiConfiguration(modelURL: v32URL)
        let v31Config = ZenzaiConfiguration(modelURL: v31URL)

        #expect(v32Config.enableRightSideContext == true)
        #expect(v31Config.enableRightSideContext == false)
        #expect(v32Config.requestRichCandidates == false)
        #expect(v32Config.inferenceLimit == 3)

        // 履歴フォールバックでもセッション内後続文節（hasSessionFollowingContext == true）なら v3.2 へ右文脈を渡す
        let sessionRightContext = InputContext(
            precedingText: "履歴と前文節",
            followingText: "後続文節",
            isSecureField: false,
            isHistoryFallback: true,
            hasSessionFollowingContext: true
        )
        let v32Mode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v32Config,
            context: sessionRightContext,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v32Mode == .on(
                weight: v32URL.standardizedFileURL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v3(
                    .init(
                        profile: nil,
                        topic: nil,
                        style: nil,
                        preference: nil,
                        leftSideContext: "履歴と前文節",
                        rightSideContext: "後続文節",
                        maxLeftSideContextLength: 40,
                        maxRightSideContextLength: 40,
                        enableAlignmentSeparator: false
                    )
                )
            )
        )

        // v3.1 非対応モデルでは安全弁によりセッション内後続文節であっても rightSideContext は nil
        let v31Mode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v31Config,
            context: sessionRightContext,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(
            v31Mode == .on(
                weight: v31URL.standardizedFileURL,
                inferenceLimit: 3,
                requestRichCandidates: false,
                personalizationMode: nil,
                versionDependentMode: .v3(
                    .init(
                        profile: nil,
                        topic: nil,
                        style: nil,
                        preference: nil,
                        leftSideContext: "履歴と前文節",
                        rightSideContext: nil,
                        maxLeftSideContextLength: 40,
                        maxRightSideContextLength: 40,
                        enableAlignmentSeparator: false
                    )
                )
            )
        )

        // 機密入力欄では常に .off
        let secureMode = AzooKeyConverter.resolveZenzaiMode(
            configuration: v32Config,
            context: .secure,
            isBackendCompiled: true,
            isDisabledByRuntimeFailure: false,
            fileExistsValidator: { _ in true }
        )
        #expect(secureMode == .off)
    }

    @Test("ContextRerankingConverter は履歴フォールバック時でも hasSessionFollowingContext なら右文脈リランクを有効化する")
    func rerankerUsesSessionFollowingContextUnderHistoryFallback() {
        let base = StubBaseConverter(candidates: [
            ConversionCandidate(text: "対象", reading: "たいしょう"),
            ConversionCandidate(text: "対称", reading: "たいしょう"),
        ])
        let reranker = ContextRerankingConverter(base: base)

        // 従来の履歴フォールバック（hasSessionFollowingContext == false）は外部右文脈を無視
        let ignoredRight = reranker.reconvertClause(
            reading: "たいしょう",
            context: InputContext(
                followingText: "左右対称",
                isHistoryFallback: true,
                hasSessionFollowingContext: false
            )
        )
        #expect(ignoredRight.first?.text == "対象")

        // セッション内後続文節（hasSessionFollowingContext == true）は右文脈として有効
        let usedSessionRight = reranker.reconvertClause(
            reading: "たいしょう",
            context: InputContext(
                followingText: "左右対称",
                isHistoryFallback: true,
                hasSessionFollowingContext: true
            )
        )
        #expect(usedSessionRight.first?.text == "対称")

        // 機密入力欄では完全バイパス
        let secureResult = reranker.reconvertClause(reading: "たいしょう", context: .secure)
        #expect(secureResult.first?.text == "対象")
    }
}
