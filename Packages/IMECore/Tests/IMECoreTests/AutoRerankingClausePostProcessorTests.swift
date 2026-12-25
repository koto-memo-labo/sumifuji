import Foundation
import Testing
@testable import IMECore

/// 軽量辞書ルックアップ呼び出し履歴を記録するテスト用スタブ。
private final class RecordingDictionaryLookup: ClauseDictionaryLookup, @unchecked Sendable {
    private let lock = NSLock()
    private let responses: [String: [String]]
    private var recordedReadingsStorage: [String] = []

    init(responses: [String: [String]]) {
        self.responses = responses
    }

    var recordedReadings: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedReadingsStorage
    }

    func lookupDictionaryCandidates(reading: String, maxCount: Int) -> [ConversionCandidate] {
        lock.lock()
        recordedReadingsStorage.append(reading)
        lock.unlock()
        let texts = responses[reading] ?? []
        return Array(texts.prefix(max(1, maxCount))).map {
            ConversionCandidate(text: $0, reading: reading)
        }
    }
}

/// 任意の文節列と辞書ルックアップを返すテスト用ベース変換器。
private final class StubClauseConverter: ClauseAwareConverter, ClauseDictionaryLookup, @unchecked Sendable {
    private let clauses: [ConversionClause]
    private let dictionary: RecordingDictionaryLookup

    init(clauses: [ConversionClause], dictionaryResponses: [String: [String]]) {
        self.clauses = clauses
        self.dictionary = RecordingDictionaryLookup(responses: dictionaryResponses)
    }

    var recordedDictionaryReadings: [String] {
        dictionary.recordedReadings
    }

    func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
        _ = context
        let reading = segments.joinedText
        let surface = clauses.map(\.surface).joined()
        return [ConversionCandidate(text: surface.isEmpty ? reading : surface, reading: reading)]
    }

    func convertWithClauses(
        segments: [CompositionSegment],
        context: InputContext
    ) -> InitialConversionResult {
        _ = segments
        _ = context
        let fullReading = clauses.map(\.reading).joined()
        let fullSurface = clauses.map(\.surface).joined()
        return InitialConversionResult(
            clauses: clauses,
            fullCandidates: [ConversionCandidate(text: fullSurface, reading: fullReading)]
        )
    }

    func lookupDictionaryCandidates(reading: String, maxCount: Int) -> [ConversionCandidate] {
        dictionary.lookupDictionaryCandidates(reading: reading, maxCount: maxCount)
    }
}

@Suite("AutoRerankingClausePostProcessor の単体テスト（Step 3-3）")
struct AutoRerankingClausePostProcessorTests {
    // MARK: - 1. 事前スキップと安全弁

    @Test("InputContext.secure 時は辞書引きを 1 回も呼ばず無変更返却する（直接呼び出し・変換器経由）")
    func completelyBypassesSecureContext() {
        let clauses = [
            ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
        ]
        let lookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let processor = AutoRerankingClausePostProcessor()

        // 直接呼び出しでも二重防御でバイパスされる
        let direct = processor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: .secure,
                fullReading: "こうせいを",
                dictionaryLookup: lookup
            )
        )
        #expect(direct == clauses)
        #expect(lookup.recordedReadings.isEmpty)

        // ContextRerankingConverter.convertWithClauses 経由でもバイパスされる
        let base = StubClauseConverter(
            clauses: clauses,
            dictionaryResponses: ["こうせいを": ["構成を", "校正を"]]
        )
        let reranker = ContextRerankingConverter(
            base: base,
            clausePostProcessor: processor
        )
        let converted = reranker.convertWithClauses(
            segments: [.kana("こうせいを")],
            context: .secure
        )
        #expect(converted.clauses.map(\.surface) == ["構成を"])
        #expect(converted.clauses.allSatisfy { !$0.wasAutoReranked })
        #expect(base.recordedDictionaryReadings.isEmpty)
    }

    @Test("文脈が空または空白のみのときは辞書引き 0 回で即座に無変更返却する")
    func skipsImmediatelyWhenContextSourcesAreEmpty() {
        let clauses = [
            ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
            ConversionClause(reading: "すすめる。", originalSurface: "進める。"),
        ]
        let lookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let processor = AutoRerankingClausePostProcessor()

        for context in [
            InputContext.empty,
            InputContext(windowTitle: "   \n\t ", precedingText: "", followingText: ""),
        ] {
            let result = processor.process(
                clauses: clauses,
                context: ClausePostProcessingContext(
                    inputContext: context,
                    fullReading: "こうせいをすすめる。",
                    dictionaryLookup: lookup
                )
            )
            #expect(result == clauses)
        }
        #expect(lookup.recordedReadings.isEmpty)
    }

    @Test("固定英字・極短文節・極長文節・文中句読点含有文節・ルックアップ上限超過を安全にスキップする")
    func filtersUnsupportedClauseKindsLengthsInternalPunctuationAndCap() {
        let clauses: [ConversionClause] = [
            .fixedAlphanumeric("GitHub"),
            ConversionClause(reading: "を", originalSurface: "を"),
            ConversionClause(reading: "きを", originalSurface: "気を"),
            ConversionClause(reading: "ばあい、をもつ。", originalSurface: "場合、を持つ。"),
            ConversionClause(reading: "にがんれふかめらのだいぶーむがおきた。", originalSurface: "二眼レフカメラの大ブームが起きた。"),
            ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
        ]
        let lookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let processor = AutoRerankingClausePostProcessor()
        let context = InputContext(precedingText: "記事の誤字脱字の校正を進める。")

        let result = processor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: context,
                fullReading: clauses.map(\.reading).joined(),
                dictionaryLookup: lookup
            )
        )

        // 対象条件（.kana、コア長 3..12、文中句読点なし）を満たす「こうせいを」のみ辞書引きされる
        #expect(lookup.recordedReadings == ["こうせいを"])
        #expect(result[5].surface == "校正を")
        #expect(result[5].wasAutoReranked == true)
        #expect(result.map(\.reading).joined() == clauses.map(\.reading).joined())

        // ルックアップ上限キャップ（maxDictionaryLookupsPerSentence = 1）の確認
        let cappedProcessor = AutoRerankingClausePostProcessor(
            configuration: AutoRerankingClausePostProcessorConfiguration(
                maxDictionaryLookupsPerSentence: 1
            )
        )
        let twoClauses = [
            ConversionClause(reading: "かいさきかんの", originalSurface: "開先館の"),
            ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
        ]
        let cappedLookup = RecordingDictionaryLookup(responses: [
            "かいさきかんの": ["開先館の", "階差機関の"],
            "こうせいを": ["構成を", "校正を"],
        ])
        let cappedResult = cappedProcessor.process(
            clauses: twoClauses,
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "階差機関の原稿校正を行う。"),
                fullReading: "かいさきかんのこうせいを",
                dictionaryLookup: cappedLookup
            )
        )
        #expect(cappedLookup.recordedReadings == ["かいさきかんの"])
        #expect(cappedResult[0].surface == "階差機関の")
        #expect(cappedResult[1].surface == "構成を")
        #expect(cappedResult[1].wasAutoReranked == false)
    }

    @Test("dictionaryLookup が nil または同音候補が増えない場合は無変更返却する")
    func skipsWhenLookupMissingOrNoDistinctCandidates() {
        let clauses = [ConversionClause(reading: "こうせいを", originalSurface: "構成を")]
        let processor = AutoRerankingClausePostProcessor()
        let context = InputContext(precedingText: "原稿の校正を依頼した。")

        let withoutLookup = processor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: context,
                fullReading: "こうせいを",
                dictionaryLookup: nil
            )
        )
        #expect(withoutLookup == clauses)

        let sameOnlyLookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を"],
        ])
        let withSameOnly = processor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: context,
                fullReading: "こうせいを",
                dictionaryLookup: sameOnlyLookup
            )
        )
        #expect(withSameOnly == clauses)
        #expect(sameOnlyLookup.recordedReadings == ["こうせいを"])
    }

    // MARK: - 2. 末尾句読点の分離・復元と第 2 候補保持

    @Test("末尾句読点を一時分離して同音補完し、復元後も第 2 候補に元の Zenzai 1 位を保持する")
    func separatesAndRestoresTrailingPunctuationAndPreservesOriginalAsSecondCandidate() {
        let clauses = [
            ConversionClause(reading: "せんたいるい、", originalSurface: "センタイ類、"),
            ConversionClause(reading: "こうぶんかいせききとよぶ。", originalSurface: "構文解析機と呼ぶ。"),
        ]
        let lookup = RecordingDictionaryLookup(responses: [
            "せんたいるい": ["センタイ類", "蘚苔類", "戦隊類"],
            "こうぶんかいせききとよぶ": ["構文解析機と呼ぶ", "構文解析器と呼ぶ", "構文解析記と呼ぶ"],
        ])
        let processor = AutoRerankingClausePostProcessor()
        let context = InputContext(
            windowTitle: "蘚苔類",
            precedingText: "構文解析器を用いてソースコードを処理する。"
        )

        let result = processor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: context,
                fullReading: "せんたいるい、こうぶんかいせききとよぶ。",
                dictionaryLookup: lookup
            )
        )

        // 句読点を剥がしたコア読みで辞書引きされる
        #expect(lookup.recordedReadings == ["せんたいるい", "こうぶんかいせききとよぶ"])
        // 全読み連結不変条件の維持
        #expect(result.map(\.reading) == ["せんたいるい、", "こうぶんかいせききとよぶ。"])
        // 1 文節目の復元と第 2 候補保持
        #expect(result[0].surface == "蘚苔類、")
        #expect(result[0].originalSurface == "センタイ類、")
        #expect(result[0].wasAutoReranked == true)
        #expect(result[0].candidatesState == .loaded)
        #expect(result[0].candidates.map(\.text) == ["蘚苔類、", "センタイ類、", "戦隊類、"])
        // 2 文節目の復元と第 2 候補保持
        #expect(result[1].surface == "構文解析器と呼ぶ。")
        #expect(result[1].originalSurface == "構文解析機と呼ぶ。")
        #expect(result[1].wasAutoReranked == true)
        #expect(result[1].candidatesState == .loaded)
        #expect(result[1].candidates.map(\.text) == ["構文解析器と呼ぶ。", "構文解析機と呼ぶ。", "構文解析記と呼ぶ。"])

        // InputStateMachine 上で Space 操作により元の Zenzai 1 位（第 2 候補）へ戻せること
        var sm = InputStateMachine()
        for ch in "kouseiwo" {
            _ = sm.handle(KeyEvent(key: .character(String(ch))))
        }
        _ = sm.handle(KeyEvent(key: .space))
        let singleReranked = processor.process(
            clauses: [ConversionClause(reading: "こうせいを", originalSurface: "構成を")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "記事の校正を依頼した。"),
                fullReading: "こうせいを",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせいを": ["構成を", "校正を", "厚生を"],
                ])
            )
        )
        _ = sm.applyInitialConversion(
            InitialConversionResult(
                clauses: singleReranked,
                fullCandidates: singleReranked[0].candidates
            )
        )
        #expect(sm.state.displayText == "校正を")
        // 単一文節時は Space 1 回で元の Zenzai 1 位「構成を」へ戻る
        _ = sm.handle(KeyEvent(key: .space))
        #expect(sm.state.displayText == "構成を")
    }

    @Test("reading 末尾の句読点が originalSurface 末尾と一致しない異常ケースは安全にスキップする")
    func skipsWhenTrailingPunctuationDoesNotMatchOriginalSurface() {
        let clauses = [
            ConversionClause(reading: "こうせいを。", originalSurface: "構成を"),
        ]
        let lookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let processor = AutoRerankingClausePostProcessor()
        let result = processor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "原稿の校正を進める。"),
                fullReading: "こうせいを。",
                dictionaryLookup: lookup
            )
        )
        #expect(result == clauses)
        #expect(lookup.recordedReadings.isEmpty)
    }

    // MARK: - 3. 7 重の過補正防止ガード

    @Test("ガード 1: 元の Zenzai 1 位自体が既に文脈一致している場合は辞書引き・差し替えを行わない")
    func skipsWhenOriginalSurfaceAlreadyMatchesContext() {
        let clauses = [
            ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
        ]
        let lookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let processor = AutoRerankingClausePostProcessor()
        // 「構成」と「校正」の両方が文脈に出現し、元 1 位「構成を」も一致している
        let context = InputContext(
            precedingText: "全体の構成を確認した後、丁寧に校正を行う。"
        )
        let result = processor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: context,
                fullReading: "こうせいを",
                dictionaryLookup: lookup
            )
        )
        #expect(result == clauses)
        #expect(lookup.recordedReadings.isEmpty)
    }

    @Test("ガード 2: ひらがな・未変換読み・助詞付き全文カタカナは誤昇格せず、3文字以上カタカナ固有名詞の全文一致のみ許可する")
    func protectsAgainstHiraganaAndFullKatakanaOvercorrection() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. ひらがな候補（「ゆるい」「いう」）は文脈一致しても昇格しない
        let hiraganaClauses = [ConversionClause(reading: "ゆるい", originalSurface: "緩い")]
        let hiraganaResult = processor.process(
            clauses: hiraganaClauses,
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "長期的なゆるい繁殖期を持つ。"),
                fullReading: "ゆるい",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "ゆるい": ["緩い", "ゆるい"],
                ])
            )
        )
        #expect(hiraganaResult[0].surface == "緩い")
        #expect(hiraganaResult[0].wasAutoReranked == false)

        // 2. 助詞付き全文カタカナ候補（「ケールハ」）は部分一致で昇格しない
        let fullKataWithParticle = [ConversionClause(reading: "けーるは", originalSurface: "毛得るは")]
        let fullKataParticleResult = processor.process(
            clauses: fullKataWithParticle,
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "新鮮なケールを使った料理。"),
                fullReading: "けーるは",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "けーるは": ["毛得るは", "ケールハ"],
                ])
            )
        )
        #expect(fullKataParticleResult[0].surface == "毛得るは")
        #expect(fullKataParticleResult[0].wasAutoReranked == false)

        // 3. 3 文字以上のカタカナ固有名詞そのものの全文完全一致は昇格する
        let properKata = [ConversionClause(reading: "けーる", originalSurface: "毛得る")]
        let properKataResult = processor.process(
            clauses: properKata,
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "新鮮なケールを使った料理。"),
                fullReading: "けーる",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "けーる": ["毛得る", "ケール"],
                ])
            )
        )
        #expect(properKataResult[0].surface == "ケール")
        #expect(properKataResult[0].originalSurface == "毛得る")
        #expect(properKataResult[0].wasAutoReranked == true)
    }

    @Test("ガード 3: 2文字以下カタカナ断片・ASCII部分一致・英語ストップワードでは誤昇格しない")
    func inheritsShortKatakanaAndAsciiBoundaryGuards() {
        let processor = AutoRerankingClausePostProcessor()

        // 短カタカナ「メル」は文脈中の「メルコスール」に誤一致しない
        let shortKataClauses = [ConversionClause(reading: "めるする", originalSurface: "減るする")]
        let shortKataResult = processor.process(
            clauses: shortKataClauses,
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    windowTitle: "メルコスール",
                    precedingText: "メルコスールは南米の関税同盟である。"
                ),
                fullReading: "めるする",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "めるする": ["減るする", "メル擦る"],
                ])
            )
        )
        #expect(shortKataResult[0].surface == "減るする")
        #expect(shortKataResult[0].wasAutoReranked == false)

        // ASCII 部分一致（「Go」∈「Google」）や英語ストップワード（「the」）では誤昇格しない
        let asciiClauses = [ConversionClause(reading: "ごげんご", originalSurface: "五言語")]
        let asciiResult = processor.process(
            clauses: asciiClauses,
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    windowTitle: "Google Chrome",
                    precedingText: "Googleの検索画面を開く。"
                ),
                fullReading: "ごげんご",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "ごげんご": ["五言語", "Go言語"],
                ])
            )
        )
        #expect(asciiResult[0].surface == "五言語")
        #expect(asciiResult[0].wasAutoReranked == false)
    }

    @Test("ガード 4: 末尾ひらがな（付属語）を破壊する当て字候補は却下し、語尾維持候補のみ昇格する")
    func rejectsCandidatesThatDestroyTrailingHiraganaParticle() {
        let processor = AutoRerankingClausePostProcessor()

        // 「開先館の」に対して助詞「の」を「野」に壊した当て字候補「階差機関野」は却下
        let brokenParticleResult = processor.process(
            clauses: [ConversionClause(reading: "かいさきかんの", originalSurface: "開先館の")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "バベッジの階差機関を説明する。"),
                fullReading: "かいさきかんの",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "かいさきかんの": ["開先館の", "階差機関野"],
                ])
            )
        )
        #expect(brokenParticleResult[0].surface == "開先館の")
        #expect(brokenParticleResult[0].wasAutoReranked == false)

        // 末尾ひらがな「は」を維持しつつ語幹を修正する「一節切は」は正しく昇格する
        let preservedParticleResult = processor.process(
            clauses: [ConversionClause(reading: "ひとよぎりは", originalSurface: "人よぎりは")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    windowTitle: "一節切",
                    precedingText: "日本の尺八の一種である一節切について解説する。"
                ),
                fullReading: "ひとよぎりは",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "ひとよぎりは": ["人よぎりは", "一節切は"],
                ])
            )
        )
        #expect(preservedParticleResult[0].surface == "一節切は")
        #expect(preservedParticleResult[0].originalSurface == "人よぎりは")
        #expect(preservedParticleResult[0].wasAutoReranked == true)
    }

    @Test("ガード 5: 内容語カバー率が閾値未満の偶発部分一致は却下し、自立語一致候補を通す")
    func enforcesMinimumContentTokenCoverage() {
        let processor = AutoRerankingClausePostProcessor()

        // 差分内容語が「会議」(2文字) と「怪異表現」(4文字) の計 6 文字中、一致が 2 文字（33% < 50%）なら却下
        let lowCoverageResult = processor.process(
            clauses: [ConversionClause(reading: "かいぎかいいひょうげん", originalSurface: "開議解意表現")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "午後の会議の予定を確認した。"),
                fullReading: "かいぎかいいひょうげん",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "かいぎかいいひょうげん": ["開議解意表現", "会議と怪異表現"],
                ])
            )
        )
        #expect(lowCoverageResult[0].surface == "開議解意表現")
        #expect(lowCoverageResult[0].wasAutoReranked == false)
    }

    @Test("ガード 6: 閾値未満・辞書順位超過・外部履歴フォールバック単独では差し替えない")
    func enforcesBoostThresholdDictionaryRankLimitAndHistoryFallbackGuard() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. ウィンドウタイトル単発の 2 文字語部分一致（ブースト約 0.83 < 1.0）は見送り
        let lowBoostResult = processor.process(
            clauses: [ConversionClause(reading: "こうせいを", originalSurface: "構成を")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(windowTitle: "原稿校正ガイド"),
                fullReading: "こうせいを",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせいを": ["構成を", "校正を"],
                ])
            )
        )
        #expect(lowBoostResult[0].surface == "構成を")
        #expect(lowBoostResult[0].wasAutoReranked == false)

        // 2. 軽量辞書 6 位以降（maxDictionaryRank = 5 超過）のレア候補は対象外
        let deepRankResult = processor.process(
            clauses: [ConversionClause(reading: "こうせいを", originalSurface: "構成を")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "記事の校正を進める。"),
                fullReading: "こうせいを",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせいを": ["構成を", "厚生を", "公正を", "更生を", "攻勢を", "校正を"],
                ])
            )
        )
        #expect(deepRankResult[0].surface == "構成を")
        #expect(deepRankResult[0].wasAutoReranked == false)

        // 3. 外部確定履歴フォールバック単独（isHistoryFallback == true）は既定で無効（辞書引き 0 回）
        let historyLookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let historyResult = processor.process(
            clauses: [ConversionClause(reading: "こうせいを", originalSurface: "構成を")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    precedingText: "記事の校正を依頼した。",
                    isHistoryFallback: true
                ),
                fullReading: "こうせいを",
                dictionaryLookup: historyLookup
            )
        )
        #expect(historyResult[0].surface == "構成を")
        #expect(historyLookup.recordedReadings.isEmpty)
    }

    @Test("ガード 7: 複数候補が同一最大ブーストで並んだ場合は差し替えを見送る")
    func skipsPromotionWhenTopCandidatesTie() {
        let clauses = [ConversionClause(reading: "こうせいを", originalSurface: "構成を")]
        // 「校正」と「厚生」が同一タイトル上で完全同スコア（uniform = 1.0、ともに 2 文字部分一致）
        // 直前文脈でも閾値 1.0 を超えるよう windowTitle + precedingText ではなく、2 候補同スコアの条件を作る
        let tieProcessor = AutoRerankingClausePostProcessor(
            configuration: AutoRerankingClausePostProcessorConfiguration(
                minimumPromotionBoost: 0.5
            )
        )
        let result = tieProcessor.process(
            clauses: clauses,
            context: ClausePostProcessingContext(
                inputContext: InputContext(windowTitle: "校正と厚生"),
                fullReading: "こうせいを",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせいを": ["構成を", "校正を", "厚生を"],
                ])
            )
        )
        #expect(result[0].surface == "構成を")
        #expect(result[0].wasAutoReranked == false)
    }

    // MARK: - 4. 実辞書・評価基盤・既定 OFF 維持の統合確認

    @Test("実辞書 AzooKeyConverter + ContextRerankingConverter で不変条件と secure バイパスが維持される")
    func integratesWithRealAzooKeyConverterSafely() {
        let base = AzooKeyConverter(preloadDictionary: true)
        let reranker = ContextRerankingConverter(
            base: base,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        let reading = "きじのごじだつじのこうせいをすすめる。"
        let context = InputContext(
            precedingText: "出版前の原稿校正を丁寧に行う。"
        )
        let result = reranker.convertWithClauses(segments: [.kana(reading)], context: context)
        #expect(!result.clauses.isEmpty)
        #expect(result.clauses.map(\.reading).joined() == reading)
        for clause in result.clauses where clause.wasAutoReranked {
            #expect(clause.candidates.count >= 2)
            #expect(clause.candidates[1].text == clause.originalSurface)
        }

        // 機密入力欄では Plain と完全に同一
        let plainResult = base.convertWithClauses(segments: [.kana(reading)], context: .empty)
        let secureResult = reranker.convertWithClauses(segments: [.kana(reading)], context: .secure)
        #expect(secureResult.clauses.map(\.surface) == plainResult.clauses.map(\.surface))
        #expect(secureResult.clauses.allSatisfy { !$0.wasAutoReranked })
    }

    @Test("KOTOTYPE_EVAL_CLAUSE_RERANK の解決と自動リランク集計メトリクス（非本文）が正確に動作する")
    func validatesEvalClauseRerankParsingAndMetricsAggregation() throws {
        #expect(try EvalDatasetExporter.resolveClauseRerankMode(environment: [:]) == .legacy)
        #expect(try EvalDatasetExporter.resolveClauseRerankMode(environment: [
            EvalDatasetExporter.clauseRerankEnvKey: "0",
        ]) == .clausesOff)
        #expect(try EvalDatasetExporter.resolveClauseRerankMode(environment: [
            EvalDatasetExporter.clauseRerankEnvKey: " FALSE ",
        ]) == .clausesOff)
        #expect(try EvalDatasetExporter.resolveClauseRerankMode(environment: [
            EvalDatasetExporter.clauseRerankEnvKey: "1",
        ]) == .clausesOn)
        #expect(try EvalDatasetExporter.resolveClauseRerankMode(environment: [
            EvalDatasetExporter.clauseRerankEnvKey: "true",
        ]) == .clausesOn)
        #expect(throws: EvalDatasetExportError.invalidClauseRerankSpecification("yes")) {
            _ = try EvalDatasetExporter.resolveClauseRerankMode(environment: [
                EvalDatasetExporter.clauseRerankEnvKey: "yes",
            ])
        }

        // 発火文の 改善 / 悪化 / 引き分け / 第 2 候補保持の集計検証
        let entries = [
            // 1. 改善（構成を → 校正を）
            EvalDatasetEntry(
                id: "c1",
                category: "preceding_context",
                preceding: "記事の校正を依頼した。",
                following: "",
                title: "",
                reading: "こうせいを",
                expected: "校正を",
                note: ""
            ),
            // 2. 悪化（構成を → 校正を、だが正解は構成を）
            EvalDatasetEntry(
                id: "c2",
                category: "preceding_context",
                preceding: "記事の校正を依頼した。",
                following: "",
                title: "",
                reading: "こうせいを",
                expected: "構成を",
                note: ""
            ),
            // 3. 引き分け（両方不正解: 構成を → 校正を、正解は公正を）
            EvalDatasetEntry(
                id: "c3",
                category: "preceding_context",
                preceding: "記事の校正を依頼した。",
                following: "",
                title: "",
                reading: "こうせいを",
                expected: "公正を",
                note: ""
            ),
            // 4. 未発火（文脈なし）
            EvalDatasetEntry(
                id: "c4",
                category: "no_context",
                preceding: "",
                following: "",
                title: "",
                reading: "こうせいを",
                expected: "構成を",
                note: ""
            ),
        ]

        let stub = StubClauseConverter(
            clauses: [ConversionClause(reading: "こうせいを", originalSurface: "構成を")],
            dictionaryResponses: ["こうせいを": ["構成を", "校正を"]]
        )
        let reranker = ContextRerankingConverter(
            base: stub,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )
        let runResult = EvalDatasetExporter.evaluateMode(
            mode: .hybrid,
            entries: entries,
            converter: reranker,
            useClauses: true
        )

        #expect(runResult.lines == ["校正を", "校正を", "校正を", "構成を"])
        let stats = try #require(runResult.metrics.autoRerankStats)
        #expect(stats.totalClausesEvaluated == 4)
        #expect(stats.triggeredCaseCount == 3)
        #expect(stats.triggeredClauseCount == 3)
        #expect(stats.improvedExactCount == 1)
        #expect(stats.degradedExactCount == 1)
        #expect(stats.tieBothCorrectCount == 0)
        #expect(stats.tieBothWrongCount == 1)
        #expect(stats.readingInvariantPassCount == 4)
        #expect(stats.secondCandidateOriginalPassCount == 3)
    }

    @Test("WarmupPromotingConverter.makeDefaultHybrid の既定は依然として NoOpClausePostProcessor のまま")
    func keepsDefaultHybridClausePostProcessorOff() {
        let coordinator = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: false,
            modelURLResolver: { nil }
        )
        let result = coordinator.convertWithClauses(
            segments: [.kana("きょうはいいてんき")],
            context: InputContext(precedingText: "今日はいい天気だった。")
        )
        #expect(result.clauses.allSatisfy { !$0.wasAutoReranked })
    }
}
