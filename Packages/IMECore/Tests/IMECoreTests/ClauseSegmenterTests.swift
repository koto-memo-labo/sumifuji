import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary
import Testing
@testable import IMECore

@Suite("ClauseSegmenter と文節後処理フックのテスト")
struct ClauseSegmenterTests {
    private static let converter = AzooKeyConverter()

    private final class SpyPostProcessor: ClausePostProcessor, @unchecked Sendable {
        private let lock = NSLock()
        private var callCountStorage = 0
        private var lookupCountsStorage: [String: Int] = [:]
        private let promoteTargetReading: String?
        private let promotedSurface: String?

        init(promoteTargetReading: String? = nil, promotedSurface: String? = nil) {
            self.promoteTargetReading = promoteTargetReading
            self.promotedSurface = promotedSurface
        }

        var callCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return callCountStorage
        }

        func lookupCount(for reading: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return lookupCountsStorage[reading] ?? 0
        }

        func process(
            clauses: [ConversionClause],
            context: ClausePostProcessingContext
        ) -> [ConversionClause] {
            lock.lock()
            callCountStorage += 1
            lock.unlock()

            return clauses.map { clause in
                guard clause.kind == .kana,
                      let targetReading = promoteTargetReading,
                      let promotedSurface,
                      clause.reading == targetReading else {
                    return clause
                }
                let dictCandidates = context.dictionaryLookup?.lookupDictionaryCandidates(
                    reading: clause.reading,
                    maxCount: 5
                ) ?? []
                lock.lock()
                lookupCountsStorage[clause.reading] = dictCandidates.count
                lock.unlock()

                return clause.replacingPrimarySurfaceWithAutoRerank(
                    promotedSurface,
                    additionalCandidates: dictCandidates
                )
            }
        }
    }

    @Test("標準の複文節かな文が 2 文節以上に分割され全読み連結が元入力と完全一致する")
    func segmentsMultiClauseKanaSentence() {
        let reading = "きょうはいいてんき"
        let result = Self.converter.convertWithClauses(segments: [.kana(reading)], context: .empty)

        #expect(result.clauses.count >= 2)
        #expect(result.clauses.map(\.reading).joined() == reading)
        #expect(result.clauses.allSatisfy { $0.kind == .kana })
        #expect(result.clauses.allSatisfy { $0.surface == $0.originalSurface })
        #expect(result.clauses.allSatisfy { $0.candidatesState == .initialOnly })
        #expect(!result.fullCandidates.isEmpty)
    }

    @Test("単一文節は 1 文節として分割され初回から候補がロード済みになる")
    func segmentsSingleClauseWithLoadedCandidates() {
        let reading = "にほん"
        let result = Self.converter.convertWithClauses(segments: [.kana(reading)], context: .empty)

        #expect(result.clauses.count == 1)
        #expect(result.clauses[0].reading == reading)
        #expect(result.clauses[0].surface == result.clauses[0].originalSurface)
        #expect(result.clauses[0].candidatesState == .loaded)
        #expect(result.clauses[0].candidates.count >= 2)
    }

    @Test("かな・英字混在セグメントで固定英字区間が .alphanumeric 文節として維持される")
    func segmentsMixedKanaAndAlphanumericPreservingFixedClause() {
        let segments: [CompositionSegment] = [
            .kana("きょうは"),
            .alphanumeric("GitHub"),
            .kana("をひらく"),
        ]
        let result = Self.converter.convertWithClauses(segments: segments, context: .empty)

        #expect(result.clauses.map(\.reading).joined() == "きょうはGitHubをひらく")

        let alphaClauses = result.clauses.filter { $0.kind == .alphanumeric }
        #expect(alphaClauses.count == 1)
        #expect(alphaClauses.first?.reading == "GitHub")
        #expect(alphaClauses.first?.surface == "GitHub")
        #expect(alphaClauses.first?.candidatesState == .loaded)

        let kanaClauses = result.clauses.filter { $0.kind == .kana }
        #expect(kanaClauses.count >= 2)
    }

    @Test("異常系（空 data・範囲外 CID・読み長不一致・テンプレート展開ズレ）で安全に単一文節へフォールバックする")
    func fallsBackSafelyOnMalformedCandidateData() {
        let fullCandidates = [
            ConversionCandidate(text: "今日は", reading: "きょうは"),
            ConversionCandidate(text: "きょうは", reading: "きょうは"),
        ]

        // 1. 空 data
        let emptyResult = ClauseSegmenter.segment(
            data: [],
            candidateText: "今日は",
            inputReading: "きょうは",
            fullCandidates: fullCandidates
        )
        #expect(emptyResult.count == 1)
        #expect(emptyResult[0].reading == "きょうは")
        #expect(emptyResult[0].surface == "今日は")
        #expect(emptyResult[0].candidatesState == .loaded)

        // 2. 範囲外 CID（DicdataStore.wordTypes の添字範囲外）
        let outOfRangeCID = [
            DicdataElement(word: "今日", ruby: "キョウ", lcid: -1, rcid: 99999, mid: 0, value: -1),
            DicdataElement(word: "は", ruby: "ハ", lcid: 261, rcid: 261, mid: 0, value: -1),
        ]
        let cidResult = ClauseSegmenter.segment(
            data: outOfRangeCID,
            candidateText: "今日は",
            inputReading: "きょうは",
            fullCandidates: fullCandidates
        )
        #expect(cidResult.count == 1)
        #expect(cidResult[0].reading == "きょうは")

        // 3. 読み長不一致（ruby 合計 != inputReading.count）
        let mismatchedLength = [
            DicdataElement(word: "今日", ruby: "キョウ", cid: CIDData.一般名詞.cid, mid: 0, value: -1),
        ]
        let lengthResult = ClauseSegmenter.segment(
            data: mismatchedLength,
            candidateText: "今日",
            inputReading: "きょうは",
            fullCandidates: fullCandidates
        )
        #expect(lengthResult.count == 1)
        #expect(lengthResult[0].reading == "きょうは")

        // 4. テンプレート展開ズレ（candidateText != data.map(\.word).joined()）
        let templateMismatch = [
            DicdataElement(word: "<date>", ruby: "キョウ", cid: CIDData.一般名詞.cid, mid: 0, value: -1),
        ]
        let templateResult = ClauseSegmenter.segment(
            data: templateMismatch,
            candidateText: "2026年12月25日",
            inputReading: "きょう",
            fullCandidates: [ConversionCandidate(text: "2026年12月25日", reading: "きょう")]
        )
        #expect(templateResult.count == 1)
        #expect(templateResult[0].surface == "2026年12月25日")
        #expect(templateResult[0].reading == "きょう")

        // 5. 読み内容不一致（同じ文字数でも別読み）
        let differentReading = [
            DicdataElement(word: "今日", ruby: "アシタ", cid: CIDData.一般名詞.cid, mid: 0, value: -1),
        ]
        let differentResult = ClauseSegmenter.segment(
            data: differentReading,
            candidateText: "今日",
            inputReading: "きょう"
        )
        #expect(differentResult.count == 1)
        #expect(differentResult[0].reading == "きょう")
    }

    @Test("ClausePostProcessor を注入すると軽量辞書補完と 1 位差し替え・元 1 位の第 2 候補保持ができる")
    func invokesClausePostProcessorAndPreservesOriginalSurfaceAsSecondCandidate() {
        let baseResult = Self.converter.convertWithClauses(segments: [.kana("きょうはいいてんき")], context: .empty)
        guard let firstClause = baseResult.clauses.first else {
            Issue.record("文節が生成されるべき")
            return
        }

        let promotedText = "【差し替え表記】"
        let spy = SpyPostProcessor(
            promoteTargetReading: firstClause.reading,
            promotedSurface: promotedText
        )
        let rerankingConverter = ContextRerankingConverter(
            base: Self.converter,
            clausePostProcessor: spy
        )

        let result = rerankingConverter.convertWithClauses(
            segments: [.kana("きょうはいいてんき")],
            context: InputContext(precedingText: "テスト文脈")
        )

        #expect(spy.callCount == 1)
        #expect(spy.lookupCount(for: firstClause.reading) >= 1)
        #expect(result.clauses[0].surface == promotedText)
        #expect(result.clauses[0].originalSurface == firstClause.originalSurface)
        #expect(result.clauses[0].wasAutoReranked == true)
        #expect(result.clauses[0].candidates.count >= 2)
        #expect(result.clauses[0].candidates[0].text == promotedText)
        #expect(result.clauses[0].candidates[1].text == firstClause.originalSurface)
    }

    @Test("機密入力欄（InputContext.secure）では ClausePostProcessor が一切呼ばれない")
    func bypassesClausePostProcessorCompletelyInSecureContext() {
        let spyDirect = SpyPostProcessor(promoteTargetReading: "きょうは", promotedSurface: "秘密表記")
        let directConverter = AzooKeyConverter(clausePostProcessor: spyDirect)
        _ = directConverter.convertWithClauses(segments: [.kana("きょうはいいてんき")], context: .secure)
        #expect(spyDirect.callCount == 0)

        let spyRerank = SpyPostProcessor(promoteTargetReading: "きょうは", promotedSurface: "秘密表記")
        let rerankingConverter = ContextRerankingConverter(
            base: Self.converter,
            clausePostProcessor: spyRerank
        )
        _ = rerankingConverter.convertWithClauses(segments: [.kana("きょうはいいてんき")], context: .secure)
        #expect(spyRerank.callCount == 0)

        let spyWarmup = SpyPostProcessor(promoteTargetReading: "きょうは", promotedSurface: "秘密表記")
        let warmupConverter = WarmupPromotingConverter(
            fallbackConverter: ContextRerankingConverter(
                base: Self.converter,
                clausePostProcessor: spyWarmup
            )
        ) { nil }
        _ = warmupConverter.convertWithClauses(segments: [.kana("きょうはいいてんき")], context: .secure)
        #expect(spyWarmup.callCount == 0)
    }

    @Test("ContextRerankingConverter はリランクで 1 位になった候補の文節構造を引き継ぐ")
    func rerankingPreservesClauseStructureOfPromotedTopCandidate() {
        let reranker = ContextRerankingConverter(base: Self.converter)
        let context = InputContext(precedingText: "顧客情報の照会エンドポイントを実装した。次に")
        let result = reranker.convertWithClauses(segments: [.kana("しょうかい")], context: context)

        #expect(result.clauses.count == 1)
        #expect(result.fullCandidates.first?.text == "照会")
        #expect(result.clauses[0].surface == "照会")
        #expect(result.clauses[0].candidatesState == .loaded)
    }

    // MARK: - Phase 3.5 / Step 3.5-1：日本語文法に則った文節区切りテスト

    private func assertSegment(
        data: [DicdataElement],
        inputReading: String,
        expectedSurfaces: [String],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let candidateText = data.map(\.word).joined()
        let clauses = ClauseSegmenter.segment(
            data: data,
            candidateText: candidateText,
            inputReading: inputReading
        )
        #expect(clauses.map(\.reading).joined() == inputReading, sourceLocation: sourceLocation)
        #expect(clauses.map(\.surface).joined() == candidateText, sourceLocation: sourceLocation)
        #expect(clauses.map(\.surface) == expectedSurfaces, sourceLocation: sourceLocation)
    }

    @Test("補助動詞・補助形容詞（S1/S4/B3）の文節分割と 2 文字・縮約形の非分割")
    func segmentsAuxiliaryVerbsAndAdjectives() {
        // S1（lcid=307 て＋許可補助動詞 >= 3 文字）
        assertSegment(
            data: [
                DicdataElement(word: "わかっ", ruby: "ワカッ", lcid: 786, rcid: 786, mid: 1, value: -5),
                DicdataElement(word: "てしまいました", ruby: "テシマイマシタ", lcid: 307, rcid: 435, mid: 17, value: -8),
            ],
            inputReading: "わかってしまいました",
            expectedSurfaces: ["わかって", "しまいました"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "食べ", ruby: "タベ", lcid: 625, rcid: 625, mid: 1, value: -5),
                DicdataElement(word: "てしまいました", ruby: "テシマイマシタ", lcid: 307, rcid: 435, mid: 17, value: -8),
            ],
            inputReading: "たべてしまいました",
            expectedSurfaces: ["食べて", "しまいました"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "やっ", ruby: "ヤッ", lcid: 786, rcid: 786, mid: 1, value: -5),
                DicdataElement(word: "てみました", ruby: "テミマシタ", lcid: 307, rcid: 435, mid: 17, value: -8),
            ],
            inputReading: "やってみました",
            expectedSurfaces: ["やって", "みました"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "見", ruby: "ミ", lcid: 625, rcid: 625, mid: 1, value: -5),
                DicdataElement(word: "ておきます", ruby: "テオキマス", lcid: 307, rcid: 491, mid: 17, value: -9),
            ],
            inputReading: "みておきます",
            expectedSurfaces: ["見て", "おきます"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "置い", ruby: "オイ", lcid: 687, rcid: 687, mid: 1, value: -5),
                DicdataElement(word: "ていきます", ruby: "テイキマス", lcid: 307, rcid: 491, mid: 17, value: -8),
            ],
            inputReading: "おいていきます",
            expectedSurfaces: ["置いて", "いきます"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "読ん", ruby: "ヨン", lcid: 787, rcid: 787, mid: 1, value: -5),
                DicdataElement(word: "でほしい", ruby: "デホシイ", lcid: 308, rcid: 61, mid: 17, value: -9),
            ],
            inputReading: "よんでほしい",
            expectedSurfaces: ["読んで", "ほしい"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "行っ", ruby: "イッ", lcid: 786, rcid: 786, mid: 1, value: -5),
                DicdataElement(word: "てきます", ruby: "テキマス", lcid: 307, rcid: 491, mid: 17, value: -8),
            ],
            inputReading: "いってきます",
            expectedSurfaces: ["行って", "きます"]
        )

        // S4（1 要素融合の 動詞＋て/で＋許可補助動詞）
        assertSegment(
            data: [
                DicdataElement(word: "忘れてしまった", ruby: "ワスレテシマッタ", lcid: 625, rcid: 435, mid: 17, value: -11),
            ],
            inputReading: "わすれてしまった",
            expectedSurfaces: ["忘れて", "しまった"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "書いてあります", ruby: "カイテアリマス", lcid: 687, rcid: 491, mid: 17, value: -10),
            ],
            inputReading: "かいてあります",
            expectedSurfaces: ["書いて", "あります"]
        )

        // S1 → S4 の 1 段連鎖（となってしまいました → と | なって | しまいました）
        assertSegment(
            data: [
                DicdataElement(word: "主流", ruby: "シュリュウ", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "となってしまいました", ruby: "トナッテシマイマシタ", lcid: 150, rcid: 435, mid: 17, value: -11),
            ],
            inputReading: "しゅりゅうとなってしまいました",
            expectedSurfaces: ["主流と", "なって", "しまいました"]
        )

        // B3（要素間 て+います は分割、て+いる / て+いた / 縮約形は非分割）
        assertSegment(
            data: [
                DicdataElement(word: "食べ", ruby: "タベ", lcid: 625, rcid: 625, mid: 1, value: -5),
                DicdataElement(word: "て", ruby: "テ", cid: 307, mid: 1, value: -2),
                DicdataElement(word: "い", ruby: "イ", cid: 930, mid: 1, value: -3),
                DicdataElement(word: "ます", ruby: "マス", cid: 491, mid: 1, value: -2),
            ],
            inputReading: "たべています",
            expectedSurfaces: ["食べて", "います"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "食べ", ruby: "タベ", lcid: 625, rcid: 625, mid: 1, value: -5),
                DicdataElement(word: "て", ruby: "テ", cid: 307, mid: 1, value: -2),
                DicdataElement(word: "いる", ruby: "イル", cid: 919, mid: 1, value: -3),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "たべている。",
            expectedSurfaces: ["食べている。"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "食べ", ruby: "タベ", lcid: 625, rcid: 625, mid: 1, value: -5),
                DicdataElement(word: "てます", ruby: "テマス", lcid: 307, rcid: 491, mid: 17, value: -6),
            ],
            inputReading: "たべてます",
            expectedSurfaces: ["食べてます"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "食べ", ruby: "タベ", lcid: 625, rcid: 625, mid: 1, value: -5),
                DicdataElement(word: "てる", ruby: "テル", lcid: 307, rcid: 919, mid: 17, value: -6),
            ],
            inputReading: "たべてる",
            expectedSurfaces: ["食べてる"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "食べ", ruby: "タベ", lcid: 625, rcid: 625, mid: 1, value: -5),
                DicdataElement(word: "てない", ruby: "テナイ", lcid: 307, rcid: 473, mid: 17, value: -6),
            ],
            inputReading: "たべてない",
            expectedSurfaces: ["食べてない"]
        )
    }

    @Test("助詞始まり連語（前置接頭辞連鎖含む）およびスタック助詞を正しく文節分割する")
    func segmentsJoshiLeadingCollocationsAndStackedJoshi() {
        // マシンなどは非ノイマン型と呼ばれる。（は非 の rcid=560 が wordType=0 を保持して ノイマン型 と結合）
        assertSegment(
            data: [
                DicdataElement(word: "マシン", ruby: "マシン", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "など", ruby: "ナド", cid: 344, mid: 1, value: -3),
                DicdataElement(word: "は非", ruby: "ハヒ", lcid: 261, rcid: 560, mid: 17, value: -8),
                DicdataElement(word: "ノイマン型", ruby: "ノイマンガタ", cid: CIDData.一般名詞.cid, mid: 1, value: -6),
                DicdataElement(word: "と呼ばれる", ruby: "トヨバレル", lcid: 164, rcid: 870, mid: 17, value: -8),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "ましんなどはひのいまんがたとよばれる。",
            expectedSurfaces: ["マシンなどは", "非ノイマン型と", "呼ばれる。"]
        )

        // 二眼レフカメラの大ブームが起きた。（の大 の rcid=560 が ブーム と結合）
        assertSegment(
            data: [
                DicdataElement(word: "二眼レフカメラ", ruby: "ニガンレフカメラ", cid: CIDData.一般名詞.cid, mid: 1, value: -6),
                DicdataElement(word: "の大", ruby: "ノダイ", lcid: 368, rcid: 560, mid: 17, value: -8),
                DicdataElement(word: "ブーム", ruby: "ブーム", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "が起きた", ruby: "ガオキタ", lcid: 148, rcid: 435, mid: 17, value: -10),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "にがんれふかめらのだいぶーむがおきた。",
            expectedSurfaces: ["二眼レフカメラの", "大ブームが", "起きた。"]
        )

        // リーグ戦が主流となっている。
        assertSegment(
            data: [
                DicdataElement(word: "リーグ戦", ruby: "リーグセン", cid: CIDData.一般名詞.cid, mid: 1, value: -6),
                DicdataElement(word: "が主流", ruby: "ガシュリュウ", lcid: 148, rcid: 1287, mid: 17, value: -10),
                DicdataElement(word: "となって", ruby: "トナッテ", lcid: 150, rcid: 307, mid: 17, value: -8),
                DicdataElement(word: "いる", ruby: "イル", cid: 919, mid: 1, value: -3),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "りーぐせんがしゅりゅうとなっている。",
            expectedSurfaces: ["リーグ戦が", "主流と", "なっている。"]
        )

        // スタック助詞（とも呼ばれる / との違い / とは異なり / として活動）
        assertSegment(
            data: [
                DicdataElement(word: "別名", ruby: "ベツメイ", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "とも呼ばれる", ruby: "トモヨバレル", lcid: 164, rcid: 870, mid: 17, value: -10),
            ],
            inputReading: "べつめいともよばれる",
            expectedSurfaces: ["別名とも", "呼ばれる"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "従来", ruby: "ジュウライ", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "との違い", ruby: "トノチガイ", lcid: 150, rcid: 1284, mid: 17, value: -11),
            ],
            inputReading: "じゅうらいとのちがい",
            expectedSurfaces: ["従来との", "違い"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "従来", ruby: "ジュウライ", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "とは異なり", ruby: "トハコトナリ", lcid: 150, rcid: 788, mid: 17, value: -10),
            ],
            inputReading: "じゅうらいとはことなり",
            expectedSurfaces: ["従来とは", "異なり"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "総合格闘家", ruby: "ソウゴウカクトウカ", cid: CIDData.一般名詞.cid, mid: 1, value: -6),
                DicdataElement(word: "として活動", ruby: "トシテカツドウ", lcid: 179, rcid: 1283, mid: 17, value: -10),
            ],
            inputReading: "そうごうかくとうかとしてかつどう",
            expectedSurfaces: ["総合格闘家として", "活動"]
        )
    }

    @Test("連体助動詞「な」（S2）および形式名詞連語（S3）を文節分割する")
    func segmentsAdnominalNaAndFormalNounCollocations() {
        // S2：書かれないような人物は
        assertSegment(
            data: [
                DicdataElement(word: "書かれ", ruby: "カカレ", lcid: 625, rcid: 876, mid: 17, value: -7),
                DicdataElement(word: "ない", ruby: "ナイ", cid: 473, mid: 1, value: -3),
                DicdataElement(word: "よう", ruby: "ヨウ", cid: 1312, mid: 1, value: -3),
                DicdataElement(word: "な人物", ruby: "ナジンブツ", lcid: 454, rcid: 1285, mid: 17, value: -10),
                DicdataElement(word: "は", ruby: "ハ", cid: 261, mid: 1, value: -2),
            ],
            inputReading: "かかれないようなじんぶつは",
            expectedSurfaces: ["書かれないような", "人物は"]
        )

        // S3：産業史を含むことが多い。
        assertSegment(
            data: [
                DicdataElement(word: "産業史", ruby: "サンギョウシ", cid: CIDData.一般名詞.cid, mid: 1, value: -6),
                DicdataElement(word: "を含む", ruby: "ヲフクム", lcid: 156, rcid: 817, mid: 17, value: -9),
                DicdataElement(word: "ことが多い", ruby: "コトガオオイ", lcid: 1310, rcid: 19, mid: 17, value: -9),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "さんぎょうしをふくむことがおおい。",
            expectedSurfaces: ["産業史を", "含むことが", "多い。"]
        )

        // S3：できるようになった。
        assertSegment(
            data: [
                DicdataElement(word: "できる", ruby: "デキル", cid: 619, mid: 1, value: -4),
                DicdataElement(word: "ようになった", ruby: "ヨウニナッタ", lcid: 1312, rcid: 435, mid: 17, value: -8),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "できるようになった。",
            expectedSurfaces: ["できるように", "なった。"]
        )
    }

    @Test("読点境界（B2）と読点直後の S1 抑止・文頭単独読点保護が仕様どおり機能する")
    func segmentsCommaBoundariesCorrectly() {
        // あり、以下においてはご正門と（読点直後 B2 + はご 前置接頭辞結合）
        assertSegment(
            data: [
                DicdataElement(word: "あり", ruby: "アリ", cid: 788, mid: 1, value: -4),
                DicdataElement(word: "、", ruby: "、", cid: 10, mid: 1, value: -1),
                DicdataElement(word: "以下", ruby: "イカ", cid: 1313, mid: 1, value: -5),
                DicdataElement(word: "において", ruby: "ニオイテ", cid: 189, mid: 1, value: -4),
                DicdataElement(word: "はご", ruby: "ハゴ", lcid: 261, rcid: 560, mid: 17, value: -9),
                DicdataElement(word: "正門", ruby: "セイモン", cid: CIDData.一般名詞.cid, mid: 1, value: -6),
                DicdataElement(word: "と", ruby: "ト", cid: 164, mid: 1, value: -2),
            ],
            inputReading: "あり、いかにおいてはごせいもんと",
            expectedSurfaces: ["あり、", "以下においては", "ご正門と"]
        )

        // マッカートニーは、と述べている。（読点直後の助詞始まり連語は S1 を抑止して B2 を優先）
        assertSegment(
            data: [
                DicdataElement(word: "マッカートニー", ruby: "マッカートニー", cid: CIDData.固有名詞.cid, mid: 1, value: -6),
                DicdataElement(word: "は", ruby: "ハ", cid: 261, mid: 1, value: -2),
                DicdataElement(word: "、", ruby: "、", cid: 10, mid: 1, value: -1),
                DicdataElement(word: "と述べている", ruby: "トノベテイル", lcid: 164, rcid: 919, mid: 17, value: -10),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "まっかーとにーは、とのべている。",
            expectedSurfaces: ["マッカートニーは、", "と述べている。"]
        )

        // 文頭読点「、と筑波大学の」では 1 文字孤立文節「、」を作らない
        assertSegment(
            data: [
                DicdataElement(word: "、", ruby: "、", cid: 10, mid: 1, value: -1),
                DicdataElement(word: "と", ruby: "ト", cid: 164, mid: 1, value: -2),
                DicdataElement(word: "筑波大学", ruby: "ツクバダイガク", cid: CIDData.固有名詞組織.cid, mid: 1, value: -6),
                DicdataElement(word: "の", ruby: "ノ", cid: 368, mid: 1, value: -2),
            ],
            inputReading: "、とつくばだいがくの",
            expectedSurfaces: ["、と", "筑波大学の"]
        )
    }

    @Test("過細分化防止ガード（複合名詞・動詞活用・複合機能語・スタック助詞誤吸収防止）が機能する")
    func enforcesOverSegmentationGuards() {
        // 1. 複合名詞（mid != 17 は Stage 1 非適用）
        assertSegment(
            data: [
                DicdataElement(word: "二眼レフカメラ", ruby: "ニガンレフカメラ", cid: CIDData.一般名詞.cid, mid: 100, value: -6),
            ],
            inputReading: "にがんれふかめら",
            expectedSurfaces: ["二眼レフカメラ"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "国際標準化機構", ruby: "コクサイヒョウジュンカキコウ", cid: CIDData.固有名詞組織.cid, mid: 200, value: -6),
                DicdataElement(word: "により", ruby: "ニヨリ", cid: 211, mid: 17, value: -4),
            ],
            inputReading: "こくさいひょうじゅんかきこうにより",
            expectedSurfaces: ["国際標準化機構により"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "東京都中央区", ruby: "トウキョウトチュウオウク", cid: CIDData.地名一般.cid, mid: 200, value: -6),
            ],
            inputReading: "とうきょうとちゅうおうく",
            expectedSurfaces: ["東京都中央区"]
        )

        // 2. 動詞活用・助動詞
        assertSegment(
            data: [
                DicdataElement(word: "書かれ", ruby: "カカレ", lcid: 625, rcid: 876, mid: 17, value: -7),
                DicdataElement(word: "ない", ruby: "ナイ", cid: 473, mid: 1, value: -3),
            ],
            inputReading: "かかれない",
            expectedSurfaces: ["書かれない"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "構成される", ruby: "コウセイサレル", lcid: 1283, rcid: 870, mid: 17, value: -10),
            ],
            inputReading: "こうせいされる",
            expectedSurfaces: ["構成される"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "食べ", ruby: "タベ", cid: 625, mid: 1, value: -5),
                DicdataElement(word: "られ", ruby: "ラレ", cid: 876, mid: 1, value: -3),
                DicdataElement(word: "て", ruby: "テ", cid: 307, mid: 1, value: -2),
                DicdataElement(word: "い", ruby: "イ", cid: 930, mid: 1, value: -3),
                DicdataElement(word: "た", ruby: "タ", cid: 435, mid: 1, value: -2),
            ],
            inputReading: "たべられていた",
            expectedSurfaces: ["食べられていた"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "与えられ", ruby: "アタエラレ", lcid: 622, rcid: 876, mid: 17, value: -7),
                DicdataElement(word: "て", ruby: "テ", cid: 307, mid: 1, value: -2),
                DicdataElement(word: "いる", ruby: "イル", cid: 919, mid: 1, value: -3),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "あたえられている。",
            expectedSurfaces: ["与えられている。"]
        )

        // 3. 複合機能語・助詞＋機能語単体終端
        assertSegment(
            data: [
                DicdataElement(word: "定説", ruby: "テイセツ", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "ではない", ruby: "デハナイ", lcid: 149, rcid: 473, mid: 17, value: -5),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "ていせつではない。",
            expectedSurfaces: ["定説ではない。"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "中身", ruby: "ナカミ", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "ではなく", ruby: "デハナク", lcid: 149, rcid: 479, mid: 17, value: -5),
            ],
            inputReading: "なかみではなく",
            expectedSurfaces: ["中身ではなく"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "発表", ruby: "ハッピョウ", cid: 1283, mid: 1, value: -5),
                DicdataElement(word: "によると", ruby: "ニヨルト", lcid: 151, rcid: 309, mid: 17, value: -5),
            ],
            inputReading: "はっぴょうによると",
            expectedSurfaces: ["発表によると"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "ゲーム", ruby: "ゲーム", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "のこと", ruby: "ノコト", lcid: 368, rcid: 1310, mid: 17, value: -6),
                DicdataElement(word: "。", ruby: "。", cid: 8, mid: 1, value: -1),
            ],
            inputReading: "げーむのこと。",
            expectedSurfaces: ["ゲームのこと。"]
        )

        // 4. スタック助詞誤吸収防止（ではじまる / をもつ / をのべる）
        assertSegment(
            data: [
                DicdataElement(word: "挨拶", ruby: "アイサツ", cid: 1283, mid: 1, value: -5),
                DicdataElement(word: "ではじまる", ruby: "デハジマル", lcid: 149, rcid: 772, mid: 17, value: -9),
            ],
            inputReading: "あいさつではじまる",
            expectedSurfaces: ["挨拶で", "はじまる"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "責任", ruby: "セキニン", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "をもつ", ruby: "ヲモツ", lcid: 156, rcid: 772, mid: 17, value: -9),
            ],
            inputReading: "せきにんをもつ",
            expectedSurfaces: ["責任を", "もつ"]
        )
        assertSegment(
            data: [
                DicdataElement(word: "意見", ruby: "イケン", cid: CIDData.一般名詞.cid, mid: 1, value: -5),
                DicdataElement(word: "をのべる", ruby: "ヲノベル", lcid: 156, rcid: 619, mid: 17, value: -9),
            ],
            inputReading: "いけんをのべる",
            expectedSurfaces: ["意見を", "のべる"]
        )
    }

    @Test("実 AzooKeyConverter 変換で補助動詞・連語・過細分化防止と連結不変条件を満たす")
    func integratesWithAzooKeyConverterForRepresentativeCases() {
        let splitCases: [(reading: String, minClauses: Int)] = [
            ("わかってしまいました", 2),
            ("たべてしまいました", 2),
            ("やってみました", 2),
            ("みておきます", 2),
            ("おいていきます", 2),
            ("よんでほしい", 2),
            ("わすれてしまった", 2),
            ("かいてあります", 2),
            ("もってきます", 2),
            ("できるようになった。", 2),
            ("さんぎょうしをふくむことがおおい。", 3),
        ]

        // 代表例「わかってしまいました」が 2 文節（「わかって」|「しまいました」相当）に分割されることを明示検証
        let wakatteResult = Self.converter.convertWithClauses(segments: [.kana("わかってしまいました")], context: .empty)
        #expect(wakatteResult.clauses.map(\.reading) == ["わかって", "しまいました"])
        #expect(wakatteResult.clauses.map(\.reading).joined() == "わかってしまいました")

        for testCase in splitCases {
            let result = Self.converter.convertWithClauses(segments: [.kana(testCase.reading)], context: .empty)
            #expect(result.clauses.map(\.reading).joined() == testCase.reading)
            if let top1 = result.fullCandidates.first?.text {
                #expect(result.clauses.map(\.surface).joined() == top1)
            }
            #expect(
                result.clauses.count >= testCase.minClauses,
                "reading=\(testCase.reading) actual=\(result.clauses.map(\.surface))"
            )
        }

        let singleClauseCases: [String] = [
            "ていせつではない。",
            "なかみではなく",
            "げーむのこと。",
            "あたえられている。",
        ]

        for reading in singleClauseCases {
            let result = Self.converter.convertWithClauses(segments: [.kana(reading)], context: .empty)
            #expect(result.clauses.map(\.reading).joined() == reading)
            if let top1 = result.fullCandidates.first?.text {
                #expect(result.clauses.map(\.surface).joined() == top1)
            }
            #expect(
                result.clauses.count == 1,
                "reading=\(reading) actual=\(result.clauses.map(\.surface))"
            )
        }
    }

    // MARK: - 未登録カタカナ語・入力揺れ時の過細分化防止ガード（Stage 2）

    @Test("未登録カタカナ語・1文字タイプミス由来の純カタカナ短断片連続が 1 文節へ結合される")
    func mergesConsecutiveShortPureKatakanaFragmentsIntoSingleClause() {
        let nounCID = CIDData.一般名詞.cid

        // おーけすとれーたーには → オー | ケス | トレー | ター | に | は → 1 文節
        assertSegment(
            data: [
                DicdataElement(word: "オー", ruby: "オー", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "ケス", ruby: "ケス", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "トレー", ruby: "トレー", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "ター", ruby: "ター", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "に", ruby: "ニ", cid: 151, mid: 1, value: -2),
                DicdataElement(word: "は", ruby: "ハ", cid: 261, mid: 1, value: -2),
            ],
            inputReading: "おーけすとれーたーには",
            expectedSurfaces: ["オーケストレーターには"]
        )

        // とーくないざーには → トーク | ナイ | ザー | に | は → 1 文節
        assertSegment(
            data: [
                DicdataElement(word: "トーク", ruby: "トーク", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "ナイ", ruby: "ナイ", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "ザー", ruby: "ザー", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "に", ruby: "ニ", cid: 151, mid: 1, value: -2),
                DicdataElement(word: "は", ruby: "ハ", cid: 261, mid: 1, value: -2),
            ],
            inputReading: "とーくないざーには",
            expectedSurfaces: ["トークナイザーには"]
        )

        // でぃすぱっちゃーには → 短断片分割（ディス | パッ | チャー | に | は）→ 1 文節
        assertSegment(
            data: [
                DicdataElement(word: "ディス", ruby: "ディス", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "パッ", ruby: "パッ", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "チャー", ruby: "チャー", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "に", ruby: "ニ", cid: 151, mid: 1, value: -2),
                DicdataElement(word: "は", ruby: "ハ", cid: 261, mid: 1, value: -2),
            ],
            inputReading: "でぃすぱっちゃーには",
            expectedSurfaces: ["ディスパッチャーには"]
        )

        // でぃすぱっちゃーには → 条件 (a) 小書きカタカナ「ッ」先頭（4文字 + 4文字）でも 1 文節へ結合
        assertSegment(
            data: [
                DicdataElement(word: "ディスパ", ruby: "ディスパ", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "ッチャー", ruby: "ッチャー", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "に", ruby: "ニ", cid: 151, mid: 1, value: -2),
                DicdataElement(word: "は", ruby: "ハ", cid: 261, mid: 1, value: -2),
            ],
            inputReading: "でぃすぱっちゃーには",
            expectedSurfaces: ["ディスパッチャーには"]
        )

        // 条件 (a) 長音「ー」先頭（4文字 + 3文字）でも 1 文節へ結合
        assertSegment(
            data: [
                DicdataElement(word: "コンピュ", ruby: "コンピュ", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "ーター", ruby: "ーター", cid: nounCID, mid: 1, value: -6),
            ],
            inputReading: "こんぴゅーたー",
            expectedSurfaces: ["コンピューター"]
        )

        // こんばにおん（1文字タイプミス）→ コン | バニ | オン → 1 文節
        assertSegment(
            data: [
                DicdataElement(word: "コン", ruby: "コン", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "バニ", ruby: "バニ", cid: nounCID, mid: 1, value: -6),
                DicdataElement(word: "オン", ruby: "オン", cid: nounCID, mid: 1, value: -6),
            ],
            inputReading: "こんばにおん",
            expectedSurfaces: ["コンバニオン"]
        )
    }

    @Test("3文字以上同士の自然なカタカナ2語分割および非対象境界は従来どおり維持される")
    func preservesNaturalMultiWordKatakanaSplitAndGuardConditions() {
        let nounCID = CIDData.一般名詞.cid

        // ですくとっぷこんぱにおんには → デスクトップ | コンパニオンには（2文節を維持）
        let companionData = [
            DicdataElement(word: "デスクトップ", ruby: "デスクトップ", cid: nounCID, mid: 1, value: -5),
            DicdataElement(word: "コンパニオン", ruby: "コンパニオン", cid: nounCID, mid: 1, value: -5),
            DicdataElement(word: "に", ruby: "ニ", cid: 151, mid: 1, value: -2),
            DicdataElement(word: "は", ruby: "ハ", cid: 261, mid: 1, value: -2),
        ]
        let companionClauses = ClauseSegmenter.segment(
            data: companionData,
            candidateText: companionData.map(\.word).joined(),
            inputReading: "ですくとっぷこんぱにおんには"
        )
        #expect(companionClauses.map(\.surface) == ["デスクトップ", "コンパニオンには"])
        #expect(companionClauses.map(\.reading) == ["ですくとっぷ", "こんぱにおんには"])

        // デスクトップ | アプリ（6文字 + 3文字）→ 2文節を維持
        assertSegment(
            data: [
                DicdataElement(word: "デスクトップ", ruby: "デスクトップ", cid: nounCID, mid: 1, value: -5),
                DicdataElement(word: "アプリ", ruby: "アプリ", cid: nounCID, mid: 1, value: -5),
            ],
            inputReading: "ですくとっぷあぷり",
            expectedSurfaces: ["デスクトップ", "アプリ"]
        )

        // コンテキスト | ウィンドウ（6文字 + 5文字）→ 2文節を維持
        assertSegment(
            data: [
                DicdataElement(word: "コンテキスト", ruby: "コンテキスト", cid: nounCID, mid: 1, value: -5),
                DicdataElement(word: "ウィンドウ", ruby: "ウィンドウ", cid: nounCID, mid: 1, value: -5),
            ],
            inputReading: "こんてきすとうぃんどう",
            expectedSurfaces: ["コンテキスト", "ウィンドウ"]
        )

        // 非カタカナ（漢字）と 2 文字カタカナの境界は結合しない
        assertSegment(
            data: [
                DicdataElement(word: "設定", ruby: "セッテイ", cid: nounCID, mid: 1, value: -5),
                DicdataElement(word: "タブ", ruby: "タブ", cid: nounCID, mid: 1, value: -5),
            ],
            inputReading: "せっていたぶ",
            expectedSurfaces: ["設定", "タブ"]
        )

        // word != ruby のカタカナ境界は結合しない
        assertSegment(
            data: [
                DicdataElement(word: "オー", ruby: "オウ", cid: nounCID, mid: 1, value: -5),
                DicdataElement(word: "ケス", ruby: "ケス", cid: nounCID, mid: 1, value: -5),
            ],
            inputReading: "おうけす",
            expectedSurfaces: ["オー", "ケス"]
        )

        // Stage 1 展開由来の forceCutBefore を持つトークン境界は結合しない
        assertSegment(
            data: [
                DicdataElement(word: "テスト", ruby: "テスト", cid: nounCID, mid: 1, value: -5),
                DicdataElement(word: "のタブ", ruby: "ノタブ", lcid: 368, rcid: nounCID, mid: 17, value: -8),
                DicdataElement(word: "一覧", ruby: "イチラン", cid: nounCID, mid: 1, value: -5),
            ],
            inputReading: "てすとのたぶいちらん",
            expectedSurfaces: ["テストの", "タブ", "一覧"]
        )
    }
}
