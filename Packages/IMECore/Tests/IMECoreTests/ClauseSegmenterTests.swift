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
}
