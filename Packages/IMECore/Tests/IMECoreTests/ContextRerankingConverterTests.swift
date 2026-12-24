import Foundation
import Testing
@testable import IMECore

/// テスト用の決定的なモック変換器。
/// 最後に受け取ったセグメントと `InputContext` を記録しつつ、固定の候補リストを返す。
private final class MockConverter: ContextAwareConverter, @unchecked Sendable {
    private let candidates: [ConversionCandidate]
    private let lock = NSLock()
    private var _lastReceivedContext: InputContext?

    init(texts: [String], reading: String = "てすと") {
        self.candidates = texts.map { ConversionCandidate(text: $0, reading: reading) }
    }

    init(candidates: [ConversionCandidate]) {
        self.candidates = candidates
    }

    var lastReceivedContext: InputContext? {
        lock.lock()
        defer { lock.unlock() }
        return _lastReceivedContext
    }

    func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
        _ = segments
        lock.lock()
        _lastReceivedContext = context
        lock.unlock()
        return candidates
    }
}

@Suite("ContextRerankingConverter の単体テスト（モック変換器）")
struct ContextRerankingConverterTests {
    // MARK: - 1. カーソル前後テキストによる昇格

    @Test("カーソル直前テキストに既出の同音異義語・固有名詞が1位へ昇格する")
    func promotesCandidateAppearingInPrecedingText() {
        let base = MockConverter(texts: ["構成", "厚生", "校正", "更生"], reading: "こうせい")
        let reranker = ContextRerankingConverter(base: base)

        let context = InputContext(
            precedingText: "記事の誤字脱字の校正を依頼した。次の"
        )
        let result = reranker.convert(reading: "こうせい", context: context)

        #expect(result.map(\.text) == ["校正", "構成", "厚生", "更生"])
    }

    @Test("カーソル直後テキストに既出の語が1位へ昇格する")
    func promotesCandidateAppearingInFollowingText() {
        let base = MockConverter(texts: ["機会", "機械", "器械"], reading: "きかい")
        let reranker = ContextRerankingConverter(base: base)

        let context = InputContext(
            followingText: "の操作手順をまとめた機械マニュアルを確認する"
        )
        let result = reranker.convert(reading: "きかい", context: context)

        #expect(result.map(\.text) == ["機械", "機会", "器械"])
    }

    @Test("同一文脈内ではカーソルに近い位置で出現した語が遠い語より優先される")
    func prefersCandidateCloserToCursor() {
        let base = MockConverter(texts: ["構成", "厚生", "校正"], reading: "こうせい")
        // 順位差を 0 にして近接係数のみの効果を純粋に検証する。
        let reranker = ContextRerankingConverter(
            base: base,
            configuration: ContextRerankingConfiguration(rankPenaltyStep: 0.0)
        )

        // 直前テキストでは末尾側（カーソルに近い側）にある「校正」が先頭側の「厚生」より高評価になる。
        let preceding = "厚生労働省の統計を確認した。" + String(repeating: "あ", count: 200) + "記事の校正を進める"
        let precedingResult = reranker.convert(
            reading: "こうせい",
            context: InputContext(precedingText: preceding)
        )
        #expect(precedingResult.first?.text == "校正")

        // 直後テキストでは先頭側（カーソルに近い側）にある「校正」が末尾側の「厚生」より高評価になる。
        let following = "校正を行う。" + String(repeating: "あ", count: 150) + "厚生年金について"
        let followingResult = reranker.convert(
            reading: "こうせい",
            context: InputContext(followingText: following)
        )
        #expect(followingResult.first?.text == "校正")
    }

    // MARK: - 2. ウィンドウタイトルによる昇格と ASCII 単語境界

    @Test("ウィンドウタイトルに既出の技術用語・プロジェクト名が1位へ昇格する")
    func promotesCandidateAppearingInWindowTitle() {
        let base = MockConverter(texts: ["ことたいぷ", "KotoType", "琴タイプ"], reading: "ことたいぷ")
        let reranker = ContextRerankingConverter(base: base)

        let context = InputContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "KotoType - GitHub Issues"
        )
        let result = reranker.convert(reading: "ことたいぷ", context: context)

        #expect(result.first?.text == "KotoType")
    }

    @Test("ASCII 語の照合では単語境界を尊重し他語の部分一致で誤昇格しない")
    func respectsAsciiWordBoundaries() {
        let base = MockConverter(texts: ["語", "Go", "後"], reading: "ご")
        let reranker = ContextRerankingConverter(base: base)

        // "Google" の先頭 2 文字 "Go" には誤一致しない。
        let googleContext = InputContext(windowTitle: "Google Chrome")
        let googleResult = reranker.convert(reading: "ご", context: googleContext)
        #expect(googleResult.map(\.text) == ["語", "Go", "後"])

        // 独立語や日本語隣接の "Go" には正しく一致して昇格する。
        let goContext = InputContext(windowTitle: "Go言語の仕様書")
        let goResult = reranker.convert(reading: "ご", context: goContext)
        #expect(goResult.first?.text == "Go")
    }

    // MARK: - 3. 確定履歴バッファ（フォールバック文脈）とソース優先順位

    @Test("確定履歴バッファ（フォールバック文脈）に既出の語が1位へ昇格する")
    func promotesCandidateAppearingInHistoryFallback() {
        let base = MockConverter(texts: ["対象", "対称", "対照"], reading: "たいしょう")
        let reranker = ContextRerankingConverter(base: base)

        let context = InputContext(
            precedingText: "左右対称のレイアウトを作成する",
            isHistoryFallback: true
        )
        let result = reranker.convert(reading: "たいしょう", context: context)

        #expect(result.first?.text == "対称")
    }

    @Test("文脈ソースの優先順位（カーソル前後 > ウィンドウタイトル > 確定履歴バッファ）が反映される")
    func enforcesContextSourceWeightPriority() {
        // ケース1: 同順位帯（2位 vs 3位）でカーソル直前がウィンドウタイトルより強い。
        let base1 = MockConverter(texts: ["基準", "厚生", "校正"], reading: "こうせい")
        let reranker1 = ContextRerankingConverter(base: base1)
        let context1 = InputContext(
            windowTitle: "厚生プロジェクト",
            precedingText: "記事の校正を進める"
        )
        // 厚生（タイトル）: -1.0 + 2.2 = +1.2 / 校正（直前）: -2.0 + 3.4*(>=0.95) > +1.2
        let result1 = reranker1.convert(reading: "こうせい", context: context1)
        #expect(result1.first?.text == "校正")

        // ケース2: ウィンドウタイトルが確定履歴フォールバックより強い。
        let context2 = InputContext(
            windowTitle: "校正ガイドライン",
            precedingText: "厚生に関する履歴",
            isHistoryFallback: true
        )
        let base2 = MockConverter(texts: ["基準", "校正", "厚生"], reading: "こうせい")
        let reranker2 = ContextRerankingConverter(base: base2)
        let result2 = reranker2.convert(reading: "こうせい", context: context2)
        // 校正（タイトル）: -1.0 + 2.2 = +1.2 / 厚生（履歴フォールバック）: -2.0 + <=1.6 < 0
        #expect(result2.first?.text == "校正")

        // 履歴フォールバック単体では 3 位（-2.0）は 1 位（0.0）を逆転せず 2 位までに留まる（控えめな補正）。
        let historyOnlyResult = reranker1.convert(
            reading: "こうせい",
            context: InputContext(precedingText: "校正", isHistoryFallback: true)
        )
        #expect(historyOnlyResult.map(\.text) == ["基準", "校正", "厚生"])
    }

    // MARK: - 4. 機密コンテキスト（secure）の完全バイパス

    @Test("機密コンテキスト（InputContext.secure）時は文脈解析を完全にバイパスし順序を変えない")
    func completelyBypassesRerankingInSecureContext() {
        let base = MockConverter(texts: ["構成", "校正", "厚生"], reading: "こうせい")
        let reranker = ContextRerankingConverter(base: base)

        let secureWithFields = InputContext(
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowTitle: "校正ログイン",
            precedingText: "校正のパスワード",
            followingText: "校正入力欄",
            isSecureField: true
        )

        let result1 = reranker.convert(reading: "こうせい", context: .secure)
        let result2 = reranker.convert(reading: "こうせい", context: secureWithFields)

        #expect(result1.map(\.text) == ["構成", "校正", "厚生"])
        #expect(result2.map(\.text) == ["構成", "校正", "厚生"])
        #expect(base.lastReceivedContext?.isSecureField == true)
    }

    // MARK: - 5. 空文脈・0件・1件・長文の境界値安全性

    @Test("文脈が空・候補0件・候補1件のときに元の順序を安全に維持する")
    func preservesOrderForEmptyContextAndZeroOrSingleCandidate() {
        let normalBase = MockConverter(texts: ["構成", "校正", "厚生"], reading: "こうせい")
        let normalReranker = ContextRerankingConverter(base: normalBase)
        #expect(normalReranker.convert(reading: "こうせい", context: .empty).map(\.text) == ["構成", "校正", "厚生"])

        let emptyBase = MockConverter(candidates: [])
        let emptyReranker = ContextRerankingConverter(base: emptyBase)
        #expect(emptyReranker.convert(reading: "こうせい", context: InputContext(precedingText: "校正")).isEmpty)

        let singleBase = MockConverter(texts: ["校正"], reading: "こうせい")
        let singleReranker = ContextRerankingConverter(base: singleBase)
        #expect(singleReranker.convert(reading: "こうせい", context: InputContext(precedingText: "校正")).map(\.text) == ["校正"])
    }

    @Test("極端に長い文脈テキストでも防御的トリミングにより安全に動作する")
    func handlesVeryLongContextTextsSafely() {
        let base = MockConverter(texts: ["構成", "校正"], reading: "こうせい")
        let reranker = ContextRerankingConverter(base: base)

        // 先頭側にしか出ない語は maxPrecedingScanLength(300) の外へ押し出されるため反応しない。
        let distantContext = InputContext(
            precedingText: "校正" + String(repeating: "あ", count: 500)
        )
        #expect(reranker.convert(reading: "こうせい", context: distantContext).map(\.text) == ["構成", "校正"])

        // 末尾側（直近 300 文字以内）にある語は正しく昇格する。
        let nearContext = InputContext(
            precedingText: String(repeating: "あ", count: 500) + "校正"
        )
        #expect(reranker.convert(reading: "こうせい", context: nearContext).map(\.text) == ["校正", "構成"])
    }

    // MARK: - 6. ノイズフィルタリング・安定ソート・混在セグメント保護

    @Test("短いひらがな・機能語・記号・1文字漢字・英語短機能語によって誤昇格しない")
    func filtersOutShortHiraganaParticlesSymbolsAndNoiseTerms() {
        // 1文字ひらがな・助詞・機能語
        let hiraganaBase = MockConverter(texts: ["事", "こと", "の", "する", "、"], reading: "こと")
        let hiraganaReranker = ContextRerankingConverter(base: hiraganaBase)
        let hiraganaContext = InputContext(
            windowTitle: "こと の する 、",
            precedingText: "の こと を する 、"
        )
        #expect(hiraganaReranker.convert(reading: "こと", context: hiraganaContext).map(\.text) == ["事", "こと", "の", "する", "、"])

        // 1文字漢字（他語の部分一致による誤爆防止）
        let singleKanjiBase = MockConverter(texts: ["気", "機", "木"], reading: "き")
        let singleKanjiReranker = ContextRerankingConverter(base: singleKanjiBase)
        let singleKanjiContext = InputContext(precedingText: "新機能を確認する")
        #expect(singleKanjiReranker.convert(reading: "き", context: singleKanjiContext).map(\.text) == ["気", "機", "木"])

        // 英語の短機能語（the / in / for など）
        let englishNoiseBase = MockConverter(texts: ["座", "the", "in"], reading: "ざ")
        let englishNoiseReranker = ContextRerankingConverter(base: englishNoiseBase)
        let englishNoiseContext = InputContext(windowTitle: "the guide in Swift")
        #expect(englishNoiseReranker.convert(reading: "ざ", context: englishNoiseContext).map(\.text) == ["座", "the", "in"])
    }

    @Test("かな・英字混在入力では固定英字区間の一致でひらがな候補が漢字候補を逆転しない")
    func doesNotLetFixedAlphanumericSegmentPromoteHiraganaFallback() {
        let segments: [CompositionSegment] = [
            .kana("きょうは"),
            .alphanumeric("GitHub"),
            .kana("をひらく"),
        ]
        let base = MockConverter(
            texts: ["今日はGitHubを開く", "きょうはGitHubを開く", "きょうはGitHubをひらく"],
            reading: "きょうはGitHubをひらく"
        )
        let reranker = ContextRerankingConverter(base: base)
        let context = InputContext(
            windowTitle: "GitHub - Pull Requests",
            precedingText: "昨日はGitHubを確認した。"
        )

        let result = reranker.convert(segments: segments, context: context)
        #expect(result.map(\.text) == ["今日はGitHubを開く", "きょうはGitHubを開く", "きょうはGitHubをひらく"])
    }

    @Test("同スコア時はベース変換器の元の順序を維持する（安定ソート）")
    func maintainsBaseOrderOnScoreTies() {
        let base = MockConverter(texts: ["候補A", "候補B", "候補C", "候補D"], reading: "こうほ")
        let reranker = ContextRerankingConverter(base: base)

        // いずれの候補も文脈に一致しないため、完全に元の順序を維持する。
        let noMatch = reranker.convert(
            reading: "こうほ",
            context: InputContext(precedingText: "まったく無関係な文脈")
        )
        #expect(noMatch.map(\.text) == ["候補A", "候補B", "候補C", "候補D"])

        // 明示的に同スコアになる構成（rankPenaltyStep = 0、同一タイトル重みで両候補一致）でも元順序を維持する。
        let zeroPenaltyConfig = ContextRerankingConfiguration(rankPenaltyStep: 0.0)
        let tieReranker = ContextRerankingConverter(base: base, configuration: zeroPenaltyConfig)
        let tieContext = InputContext(windowTitle: "候補B と 候補C")
        let tieResult = tieReranker.convert(reading: "こうほ", context: tieContext)
        // 候補B・候補C が同スコアで先頭へ並び、元の相対順（B → C）と非一致の相対順（A → D）を厳密維持。
        #expect(tieResult.map(\.text) == ["候補B", "候補C", "候補A", "候補D"])
    }

    // MARK: - 7. ブースト上限キャップ

    @Test("元の順位差が大きい候補は全ソース一致してもブースト上限キャップにより1位を逆転しない")
    func capsTotalBoostSoLowRankedCandidateCannotOverturnTopCandidate() {
        // インデックス 4（5位）は baseScore = -4.0。
        // 全ソース一致でも maxBoost = 3.6 でキャップされるため -4.0 + 3.6 = -0.4 < 0.0 となり 1 位を逆転できない。
        let base = MockConverter(
            texts: ["一位候補", "二位候補", "三位候補", "四位候補", "五位候補"],
            reading: "ごい"
        )
        let reranker = ContextRerankingConverter(base: base)

        let fullMatchContext = InputContext(
            windowTitle: "五位候補の資料",
            precedingText: "五位候補について説明する",
            followingText: "五位候補の続き"
        )
        let result = reranker.convert(reading: "ごい", context: fullMatchContext)

        #expect(result.first?.text == "一位候補")
        #expect(result[1].text == "五位候補")
    }

    // MARK: - 8. 文節（助詞付き）および送り仮名付き語の照合

    @Test("助詞付きの文節候補や送り仮名付きの語も文脈一致で昇格する")
    func promotesClauseWithParticleAndKanjiWithOkurigana() {
        let clauseBase = MockConverter(texts: ["構成を", "校正を", "厚生を"], reading: "こうせいを")
        let clauseReranker = ContextRerankingConverter(base: clauseBase)
        let clauseResult = clauseReranker.convert(
            reading: "こうせいを",
            context: InputContext(precedingText: "原稿の校正が完了した。")
        )
        #expect(clauseResult.first?.text == "校正を")

        let okuriganaBase = MockConverter(texts: ["聞く", "効く", "聴く"], reading: "きく")
        let okuriganaReranker = ContextRerankingConverter(base: okuriganaBase)
        let okuriganaResult = okuriganaReranker.convert(
            reading: "きく",
            context: InputContext(precedingText: "この薬はよく効くので助かる。")
        )
        #expect(okuriganaResult.first?.text == "効く")
    }

    // MARK: - 9. 実 AzooKeyConverter 連携での部分候補ブースト防止

    @Test("実変換器＋リランカー構成で文脈に先頭語が出現しても部分候補が第1候補にならない")
    func doesNotPromotePartialCandidateWithRealAzooKeyConverter() {
        let realBase = AzooKeyConverter()
        let reranker = ContextRerankingConverter(base: realBase)
        let reading = "あたらしいりふぁくたりんぐ"

        let contexts: [InputContext] = [
            InputContext(precedingText: "新しい機能の設計と実装を進める。"),
            InputContext(followingText: "について新しい方針を確認する。"),
            InputContext(windowTitle: "新しいメモ - テキストエディット"),
            InputContext(precedingText: "新しい", isHistoryFallback: true),
            InputContext(precedingText: "新しい設計でリファクタリングを行う。"),
        ]

        for context in contexts {
            let result = reranker.convert(reading: reading, context: context)
            let texts = result.map(\.text)

            #expect(texts.first == "新しいリファクタリング", "文脈ありでも全読み候補が1位を維持すべき（実測: \(texts)）")
            #expect(!texts.contains("新しい"), "部分候補「新しい」が混入してはいけない（実測: \(texts)）")
            #expect(!texts.contains("新しいり"), "部分候補「新しいり」が混入してはいけない（実測: \(texts)）")
        }
    }
}
