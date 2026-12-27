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

    @Test("本番既定パラメータ（2,000 文字 / 減衰下限 0.50 / 2 文字部分一致 2.2）と makeDefaultHybrid 既定 ON・secure バイパスを検証する")
    func verifiesProductionDefaultHybridAutoRerankingAndSecureBypass() {
        // 1. AutoRerankingClausePostProcessorConfiguration.default が Phase 4B 確定パラメータと一致すること
        let autoDefault = AutoRerankingClausePostProcessorConfiguration.default
        #expect(autoDefault.rerankingConfiguration.maxPrecedingScanLength == 2_000)
        #expect(autoDefault.rerankingConfiguration.proximityFloorRatio == 0.50)
        #expect(autoDefault.minimumTwoCharPartialPromotionBoost == 2.2)
        #expect(autoDefault.rejectMixedScriptDegradation == true)
        #expect(autoDefault.rejectUnnaturalSahenCombination == true)

        // 2. ContextRerankingConverter 本体の既定設定（300 文字 / 0.90）は責務分離のため不変であること
        let rerankDefault = ContextRerankingConfiguration.default
        #expect(rerankDefault.maxPrecedingScanLength == 300)
        #expect(rerankDefault.proximityFloorRatio == 0.90)

        // 3. 500 文字前（300 文字超・2,000 文字以内）に出現した同音語が本番既定で昇格すること
        //    （単発 2 文字漢字の遠方低ブースト抑止を満たす高ブースト領域: 1,000 文字前文＋対象語＋500 文字後文）
        let longPreceding = String(repeating: "あ", count: 1_000)
            + "明日は汐見駅の時計台を見に行く。"
            + String(repeating: "あ", count: 500)
        let processor = AutoRerankingClausePostProcessor()
        let longScanResult = processor.process(
            clauses: [ConversionClause(reading: "しおみ", originalSurface: "潮見")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: longPreceding),
                fullReading: "しおみ",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "しおみ": ["潮見", "汐見"],
                ])
            )
        )
        #expect(longScanResult[0].surface == "汐見")
        #expect(longScanResult[0].originalSurface == "潮見")
        #expect(longScanResult[0].wasAutoReranked == true)

        // 4. WarmupPromotingConverter.makeDefaultHybrid の既定で自動文節リランカーが ON であり、
        //    InputContext.secure 時は完全にバイパスされること
        let coordinator = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: true,
            modelURLResolver: { nil }
        )
        let reading = "あしたまたしおみえきからあるいてきます。"
        let contextual = coordinator.convertWithClauses(
            segments: [.kana(reading)],
            context: InputContext(precedingText: longPreceding)
        )
        #expect(contextual.clauses.map(\.reading).joined() == reading)
        #expect(contextual.clauses.map(\.surface).joined().contains("汐見"))

        let plainBase = AzooKeyConverter(preloadDictionary: true).convertWithClauses(
            segments: [.kana(reading)],
            context: .empty
        )
        let secureResult = coordinator.convertWithClauses(
            segments: [.kana(reading)],
            context: .secure
        )
        #expect(secureResult.clauses.map(\.surface) == plainBase.clauses.map(\.surface))
        #expect(secureResult.clauses.allSatisfy { !$0.wasAutoReranked })
    }

    // MARK: - 5. Step 4B 安全ガード強化（ガード ①・②）および 3 層高速化の単体テスト

    @Test("ガード ①-a/b: 混ぜ書き・ひらがな崩れと分断サブトークンすり抜けを却下し、正当な漢字/カタカナ復元は維持する")
    func blocksMixedScriptDegradationWhileAllowingValidRestorations() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. wt033 相当: 国立大学の → こくりつ大学の（漢字 4→2・ひらがな 1→5、分断トークン「大学」）
        let kokuritsuResult = processor.process(
            clauses: [ConversionClause(reading: "こくりつだいがくの", originalSurface: "国立大学の")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    windowTitle: "帝国大学",
                    precedingText: "京都帝国大学設置に至るまで称された東京大学の旧称。"
                ),
                fullReading: "こくりつだいがくの",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こくりつだいがくの": ["国立大学の", "こくりつ大学の"],
                ])
            )
        )
        #expect(kokuritsuResult[0].surface == "国立大学の")
        #expect(kokuritsuResult[0].wasAutoReranked == false)

        // 2. wp011 相当: 政治史、 → 政治し、（漢字 3→2・ひらがな 0→1、分断トークン「政治」）
        let seijishiResult = processor.process(
            clauses: [ConversionClause(reading: "せいじし、", originalSurface: "政治史、")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    windowTitle: "政治学",
                    precedingText: "政治学は、政治に関する諸学問である。"
                ),
                fullReading: "せいじし、",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "せいじし": ["政治史", "政治し"],
                ])
            )
        )
        #expect(seijishiResult[0].surface == "政治史、")
        #expect(seijishiResult[0].wasAutoReranked == false)

        // 3. 3 文字熟語の先頭 1 字がひらがなに落ちるケース（漢字 3→2・ひらがな +1）
        let headDropResult = processor.process(
            clauses: [ConversionClause(reading: "だいとしかの", originalSurface: "大都市化の")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "急速な都市化が進展している。"),
                fullReading: "だいとしかの",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "だいとしかの": ["大都市化の", "だい都市化の"],
                ])
            )
        )
        #expect(headDropResult[0].surface == "大都市化の")
        #expect(headDropResult[0].wasAutoReranked == false)

        // 4. 分断サブトークンのみでの昇格禁止（仮に文字種増減が無くても元トークン包含サブトークンは加点しない）
        let splitSubtokenResult = processor.process(
            clauses: [ConversionClause(reading: "こくりつだいがく", originalSurface: "国立大学")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "帝国大学と大学制度の歴史。"),
                fullReading: "こくりつだいがく",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こくりつだいがく": ["国立大学", "国立・大学"],
                ])
            )
        )
        #expect(splitSubtokenResult[0].surface == "国立大学")
        #expect(splitSubtokenResult[0].wasAutoReranked == false)

        // 5. 正当境界ケース（誤遮断しないこと）:
        // 5a. カタカナ→漢字（センタイ類 → 蘚苔類: 内容文字 5→3 だがひらがな増なし）
        let kataToKanji = processor.process(
            clauses: [ConversionClause(reading: "せんたいるい", originalSurface: "センタイ類")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(windowTitle: "蘚苔類", precedingText: "蘚苔類の分類を説明する。"),
                fullReading: "せんたいるい",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "せんたいるい": ["センタイ類", "蘚苔類"],
                ])
            )
        )
        #expect(kataToKanji[0].surface == "蘚苔類")
        #expect(kataToKanji[0].wasAutoReranked == true)

        // 5b. 全ひらがな→漢字（かすみの → 霞野）
        let hiraToKanji = processor.process(
            clauses: [ConversionClause(reading: "かすみの", originalSurface: "かすみの")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "霞野市の防災計画を策定した。"),
                fullReading: "かすみの",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "かすみの": ["かすみの", "霞野"],
                ])
            )
        )
        #expect(hiraToKanji[0].surface == "霞野")
        #expect(hiraToKanji[0].wasAutoReranked == true)
    }

    @Test("ガード ②-a/c: 語尾途中切り全文一致・末尾ひらがな列破壊・1 文字漢字単独昇格を却下する")
    func blocksTruncatedVerbStemTrailingHiraganaBreakAndSingleKanji() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. wt002 相当: 繰り返し → 繰り返（文脈「繰り返される」への語尾途中切り全文一致＋送り仮名「し」消失）
        let wt002Result = processor.process(
            clauses: [ConversionClause(reading: "くりかえし", originalSurface: "繰り返し")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    windowTitle: "日常生活",
                    precedingText: "日常生活は、毎日繰り返される普段の生活のこと。"
                ),
                fullReading: "くりかえし",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "くりかえし": ["繰り返し", "繰り返"],
                ])
            )
        )
        #expect(wt002Result[0].surface == "繰り返し")
        #expect(wt002Result[0].wasAutoReranked == false)

        // 2. 複数文字の末尾ひらがな列で最後の 1 文字だけ偶然一致する破壊候補を却下
        let multiTailBreakResult = processor.process(
            clauses: [ConversionClause(reading: "こうせいしている", originalSurface: "構成している")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "原稿の校正と居る場所を確認する。"),
                fullReading: "こうせいしている",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせいしている": ["構成している", "校正して居る"],
                ])
            )
        )
        #expect(multiTailBreakResult[0].surface == "構成している")
        #expect(multiTailBreakResult[0].wasAutoReranked == false)

        // 3. 全ひらがな 3 文字 → 1 文字漢字＋ひらがな 1 文字への誤昇格を抑止
        let singleKanjiResult = processor.process(
            clauses: [ConversionClause(reading: "みてい", originalSurface: "みてい")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "画面を見て確認する。"),
                fullReading: "みてい",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "みてい": ["みてい", "見い"],
                ])
            )
        )
        #expect(singleKanjiResult[0].surface == "みてい")
        #expect(singleKanjiResult[0].wasAutoReranked == false)

        // 4. ContextLexicalScorer 単体でも「繰り返」が「繰り返される」に途中切り全文一致しないこと
        let scorer = ContextLexicalScorer(configuration: .default)
        let prepared = scorer.prepareContextSources(
            from: InputContext(precedingText: "毎日繰り返される生活。")
        )
        let truncatedEval = scorer.evaluateBoost(
            for: "繰り返",
            preparedSources: prepared,
            fixedAlphanumericTerms: [],
            partialTokens: [],
            allowPartialMatch: false,
            checkTruncatedKanjiHiraganaBoundary: true
        )
        #expect(truncatedEval.matchedFullText == false)
        #expect(truncatedEval.boost == 0)
    }

    @Test("ガード ②-b: 実辞書 CID および表層フォールバックで「使用して → 仕様して」を却下し、正当なサ変名詞「校正して」は許可する")
    func blocksUnnaturalSahenCombinationAndAllowsValidSahenNounWithRealDictionary() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. 実辞書 AzooKeyConverter の形態素 CID 検証
        let realConverter = AzooKeyConverter(preloadDictionary: true)
        let shiyouCandidates = realConverter.lookupDictionaryCandidatesWithMorphemes(
            reading: "しようして",
            maxCount: 8
        )
        let shiyouSpecCandidate = shiyouCandidates.first { $0.text == "仕様して" }
        let shiyouUseCandidate = shiyouCandidates.first { $0.text == "使用して" }
        if let spec = shiyouSpecCandidate {
            #expect(
                AutoRerankingClausePostProcessor.hasUnnaturalSahenCombination(morphemes: spec.morphemes),
                "実辞書の「仕様して」は非サ変名詞＋サ変語尾として検知されるべき（morphemes=\(spec.morphemes)）"
            )
        }
        if let use = shiyouUseCandidate {
            #expect(
                !AutoRerankingClausePostProcessor.hasUnnaturalSahenCombination(morphemes: use.morphemes),
                "実辞書の「使用して」はサ変接続名詞のため不自然結合とみなしてはいけない（morphemes=\(use.morphemes)）"
            )
        }

        // tech_03 相当: 実辞書経由で「使用して」→「仕様して」へ誤昇格しないこと
        let tech03RealResult = processor.process(
            clauses: [ConversionClause(reading: "しようして", originalSurface: "使用して")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(
                    windowTitle: "分散データベースの構成変更とスキーマ移行の仕様設計",
                    precedingText: "大規模な分散データベースのスキーマ移行では、既存の仕様との互換性を保つ設計が欠かせない。"
                ),
                fullReading: "しようして",
                dictionaryLookup: realConverter
            )
        )
        #expect(tech03RealResult[0].surface == "使用して")
        #expect(tech03RealResult[0].wasAutoReranked == false)

        // 正当なサ変名詞（校正: CID 1283）＋「して」は実辞書経由でも昇格を許可する
        let kouseiCandidates = realConverter.lookupDictionaryCandidatesWithMorphemes(
            reading: "こうせいして",
            maxCount: 10
        )
        if let kouseiProofread = kouseiCandidates.first(where: { $0.text == "校正して" }) {
            #expect(
                !AutoRerankingClausePostProcessor.hasUnnaturalSahenCombination(morphemes: kouseiProofread.morphemes),
                "実辞書の「校正して」は正当なサ変結合として許可されるべき（morphemes=\(kouseiProofread.morphemes)）"
            )
        }

        // 形態素情報付きモックでの明示検証（一般名詞 1285 は却下・サ変名詞 1283 は許可）
        final class MorphStubLookup: ClauseDictionaryLookup, @unchecked Sendable {
            let candidates: [ClauseDictionaryCandidate]
            init(candidates: [ClauseDictionaryCandidate]) { self.candidates = candidates }
            func lookupDictionaryCandidates(reading: String, maxCount: Int) -> [ConversionCandidate] {
                Array(candidates.prefix(maxCount)).map(\.candidate)
            }
            func lookupDictionaryCandidatesWithMorphemes(reading: String, maxCount: Int) -> [ClauseDictionaryCandidate] {
                Array(candidates.prefix(maxCount))
            }
        }

        let validSahenLookup = MorphStubLookup(candidates: [
            ClauseDictionaryCandidate(
                candidate: ConversionCandidate(text: "構成して", reading: "こうせいして"),
                morphemes: [
                    ClauseMorphemeInfo(word: "構成", ruby: "コウセイ", lcid: 1283, rcid: 1283, mid: 1),
                    ClauseMorphemeInfo(word: "して", ruby: "シテ", lcid: 778, rcid: 307, mid: 1),
                ]
            ),
            ClauseDictionaryCandidate(
                candidate: ConversionCandidate(text: "校正して", reading: "こうせいして"),
                morphemes: [
                    ClauseMorphemeInfo(word: "校正", ruby: "コウセイ", lcid: 1283, rcid: 1283, mid: 1),
                    ClauseMorphemeInfo(word: "して", ruby: "シテ", lcid: 778, rcid: 307, mid: 1),
                ]
            ),
        ])
        // サ変 CID ガード単体の挙動を純粋に確認するため 2 文字部分一致下限を解除して検証
        let sahenGuardOnlyProcessor = AutoRerankingClausePostProcessor(
            configuration: AutoRerankingClausePostProcessorConfiguration(
                minimumTwoCharPartialPromotionBoost: nil
            )
        )
        let validSahenResult = sahenGuardOnlyProcessor.process(
            clauses: [ConversionClause(reading: "こうせいして", originalSurface: "構成して")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "出版前に原稿の校正を丁寧に行った。"),
                fullReading: "こうせいして",
                dictionaryLookup: validSahenLookup
            )
        )
        #expect(validSahenResult[0].surface == "校正して")
        #expect(validSahenResult[0].wasAutoReranked == true)

        // 2. 形態素情報なしスタブ（表層フォールバック）でも「使用して → 仕様して」を却下すること
        let stubSahenResult = processor.process(
            clauses: [ConversionClause(reading: "しようして", originalSurface: "使用して")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "既存の仕様との互換性を保つ設計が欠かせない。"),
                fullReading: "しようして",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "しようして": ["使用して", "仕様して"],
                ])
            )
        )
        #expect(stubSahenResult[0].surface == "使用して")
        #expect(stubSahenResult[0].wasAutoReranked == false)
    }

    @Test("任意オプション minimumTwoCharPartialPromotionBoost が 2 文字部分一致のみを制御し全文一致・3 文字以上語を阻害しない")
    func enforcesOptionalTwoCharPartialPromotionBoost() {
        let strictTwoChar = AutoRerankingClausePostProcessor(
            configuration: AutoRerankingClausePostProcessorConfiguration(
                minimumTwoCharPartialPromotionBoost: 2.5
            )
        )

        // 2 文字一般漢語の部分一致（ブースト約 1.28 < 2.5）は抑止される（tech_04 相当: 文脈は「移行では」で「移行を」は未出現）
        let twoCharPartial = strictTwoChar.process(
            clauses: [ConversionClause(reading: "いこうを", originalSurface: "意向を")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "分散データベースのスキーマ移行では既存互換性を保つ。"),
                fullReading: "いこうを",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "いこうを": ["意向を", "移行を"],
                ])
            )
        )
        #expect(twoCharPartial[0].surface == "意向を")
        #expect(twoCharPartial[0].wasAutoReranked == false)

        // 2 文字でも全文一致（汐見: matchedFullText == true）は阻害されず昇格する
        let twoCharFull = strictTwoChar.process(
            clauses: [ConversionClause(reading: "しおみ", originalSurface: "潮見")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "明日は汐見駅の時計台を見に行く。"),
                fullReading: "しおみ",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "しおみ": ["潮見", "汐見"],
                ])
            )
        )
        #expect(twoCharFull[0].surface == "汐見")
        #expect(twoCharFull[0].wasAutoReranked == true)

        // 3 文字以上の内容語部分一致（階差機関: 4 文字）は阻害されず昇格する
        let multiCharPartial = strictTwoChar.process(
            clauses: [ConversionClause(reading: "かいさきかんの", originalSurface: "開先館の")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "バベッジの階差機関を説明する。"),
                fullReading: "かいさきかんの",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "かいさきかんの": ["開先館の", "階差機関の"],
                ])
            )
        )
        #expect(multiCharPartial[0].surface == "階差機関の")
        #expect(multiCharPartial[0].wasAutoReranked == true)
    }

    @Test("高速化: 無内容文脈・純機能語ひらがな文節スキップ・同一文内読みキャッシュ・優先度キャップ・2-gram 等価性を検証する")
    func validatesSpeedOptimizationsAndBigramEquivalence() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. ひらがな・記号のみの文脈では辞書引き 0 回で即返却
        let hiraganaContextLookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let noContentResult = processor.process(
            clauses: [ConversionClause(reading: "こうせいを", originalSurface: "構成を")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "これはひらがなだけのぶんしょうです。！？"),
                fullReading: "こうせいを",
                dictionaryLookup: hiraganaContextLookup
            )
        )
        #expect(noContentResult[0].surface == "構成を")
        #expect(hiraganaContextLookup.recordedReadings.isEmpty)

        // 2. 純機能語ひらがな文節は辞書引き前にスキップされ、同一読みの重複文節はキャッシュ再利用される
        let cacheLookup = RecordingDictionaryLookup(responses: [
            "こうせいを": ["構成を", "校正を"],
        ])
        let clausesWithFuncAndDup = [
            ConversionClause(reading: "について", originalSurface: "について"),
            ConversionClause(reading: "している", originalSurface: "している"),
            ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
            ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
        ]
        let cachedResult = processor.process(
            clauses: clausesWithFuncAndDup,
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "原稿の校正を進める。"),
                fullReading: clausesWithFuncAndDup.map(\.reading).joined(),
                dictionaryLookup: cacheLookup
            )
        )
        #expect(cacheLookup.recordedReadings == ["こうせいを"])
        #expect(cachedResult[2].surface == "校正を")
        #expect(cachedResult[3].surface == "校正を")

        // 3. 上限キャップ到達時は内容語を含む文節が全ひらがな文節より優先される
        let priorityProcessor = AutoRerankingClausePostProcessor(
            configuration: AutoRerankingClausePostProcessorConfiguration(
                maxDictionaryLookupsPerSentence: 1
            )
        )
        let priorityLookup = RecordingDictionaryLookup(responses: [
            "あざみを": ["あざみを", "薊を"],
            "こうせいを": ["構成を", "校正を"],
        ])
        let priorityResult = priorityProcessor.process(
            clauses: [
                ConversionClause(reading: "あざみを", originalSurface: "あざみを"),
                ConversionClause(reading: "こうせいを", originalSurface: "構成を"),
            ],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "原稿の校正を進め、薊を観察する。"),
                fullReading: "あざみをこうせいを",
                dictionaryLookup: priorityLookup
            )
        )
        #expect(priorityLookup.recordedReadings == ["こうせいを"])
        #expect(priorityResult[1].surface == "校正を")

        // 4. PreparedContextSource（2-gram 事前棄却）が全エッジケースで従来検索と一致する
        let scorer = ContextLexicalScorer(configuration: .default)
        let ctx = InputContext(
            windowTitle: "Go言語とメルコスール・蘚苔類 𠮟る",
            precedingText: "Googleの検索で構文解析器と汐見駅を調べた。" + String(repeating: "あ", count: 200)
        )
        let sources = scorer.buildContextSources(from: ctx)
        let prepared = scorer.prepareContextSources(from: ctx)
        for term in ["汐見", "構文解析器", "Go", "メル", "蘚苔類", "𠮟る", "未出現語", "Google"] {
            let tokens = scorer.extractContentTokens(from: term, excluding: [])
            let direct = scorer.evaluateBoost(
                for: term,
                sources: sources,
                fixedAlphanumericTerms: [],
                partialTokens: tokens,
                allowPartialMatch: true
            )
            let indexed = scorer.evaluateBoost(
                for: term,
                preparedSources: prepared,
                fixedAlphanumericTerms: [],
                partialTokens: tokens,
                allowPartialMatch: true
            )
            #expect(indexed == direct, "2-gram インデックス評価が従来評価と一致すべき（term=\(term)）")
        }
    }

    @Test("AzooKeyConverter の軽量辞書専用セッション実行が通常変換・動的辞書・secure バイパスへ干渉しない")
    func verifiesIsolatedLightweightLookupSessionDoesNotInterfere() {
        let converter = AzooKeyConverter(
            preloadDictionary: true,
            dynamicKatakanaConfiguration: .enabledDefault
        )
        let dynamicContext = InputContext(precedingText: "未知のカタカナ語クロノヴァリアントを説明する。")

        // 0. 動的辞書未使用時のベースライン軽量辞書結果を取得
        let baselineDict = converter.lookupDictionaryCandidates(reading: "くろのゔぁりあんと", maxCount: 6)

        // 1. 動的カタカナ注入ありの通常変換を実行
        let beforeLookup = converter.convert(reading: "くろのゔぁりあんと", context: dynamicContext)
        #expect(beforeLookup.first?.text == "クロノヴァリアント")

        // 2. 軽量辞書ルックアップ（動的辞書は空・専用セッション）を実行
        let dictCands = converter.lookupDictionaryCandidatesWithMorphemes(reading: "こうせいを", maxCount: 6)
        #expect(!dictCands.isEmpty)
        #expect(dictCands.contains { !$0.morphemes.isEmpty })
        // 軽量辞書引きへ直前の動的カタカナ辞書状態が漏れていないこと（ベースラインと完全一致）
        let isolatedCheck = converter.lookupDictionaryCandidates(reading: "くろのゔぁりあんと", maxCount: 6)
        #expect(isolatedCheck == baselineDict)

        // 3. 軽量辞書ルックアップ後も通常変換・secure 変換が完全に同一挙動であること
        let afterLookup = converter.convert(reading: "くろのゔぁりあんと", context: dynamicContext)
        #expect(afterLookup == beforeLookup)

        let plainBase = converter.convert(reading: "こうせいを", context: .empty)
        let secureResult = converter.convert(reading: "こうせいを", context: .secure)
        #expect(secureResult == plainBase)
    }

    @Test("Step 4B 評価用環境変数フック（SCAN_MAX / PROXIMITY_FLOOR / TWO_CHAR_PARTIAL_MIN_BOOST）の解決と異常値検証")
    func validatesPhase4BAutoRerankEnvironmentHooks() throws {
        let defaultConfig = try EvalDatasetExporter.resolveAutoRerankingConfiguration(environment: [:])
        #expect(defaultConfig.rerankingConfiguration.maxPrecedingScanLength == 2_000)
        #expect(defaultConfig.rerankingConfiguration.proximityFloorRatio == 0.50)
        #expect(defaultConfig.minimumTwoCharPartialPromotionBoost == 2.2)

        let customConfig = try EvalDatasetExporter.resolveAutoRerankingConfiguration(environment: [
            EvalDatasetExporter.clauseRerankScanMaxEnvKey: "300",
            EvalDatasetExporter.clauseRerankProximityFloorEnvKey: "0.90",
            EvalDatasetExporter.clauseRerankTwoCharPartialMinBoostEnvKey: "1.5",
        ])
        #expect(customConfig.rerankingConfiguration.maxPrecedingScanLength == 300)
        #expect(customConfig.rerankingConfiguration.proximityFloorRatio == 0.90)
        #expect(customConfig.minimumTwoCharPartialPromotionBoost == 1.5)

        #expect(throws: EvalDatasetExportError.self) {
            _ = try EvalDatasetExporter.resolveAutoRerankingConfiguration(environment: [
                EvalDatasetExporter.clauseRerankScanMaxEnvKey: "0",
            ])
        }
        #expect(throws: EvalDatasetExportError.self) {
            _ = try EvalDatasetExporter.resolveAutoRerankingConfiguration(environment: [
                EvalDatasetExporter.clauseRerankProximityFloorEnvKey: "1.5",
            ])
        }
        #expect(throws: EvalDatasetExportError.self) {
            _ = try EvalDatasetExporter.resolveAutoRerankingConfiguration(environment: [
                EvalDatasetExporter.clauseRerankTwoCharPartialMinBoostEnvKey: "-0.1",
            ])
        }
    }

    // MARK: - 6. Phase 4B.1 ピンポイント安全ガード補強の単体テスト

    @Test("Phase 4B.1 補強①: 全ひらがな→2文字漢字の遠方単発語尾ドロップを却下し、近傍・複数回・3文字以上・カタカナは許可する")
    func enforcesStrictFullHiraganaToContentFullMatchGuard() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. 遠方（300 文字超）かつ単発出現の 2 文字漢字（高ブースト領域であっても）への語尾ドロップは却下
        let distantHighBoostSingle = String(repeating: "あ", count: 1_200)
            + "昨日の会議で詳細を確認した。"
            + String(repeating: "あ", count: 700)
        let blockedHighBoost = processor.process(
            clauses: [ConversionClause(reading: "かいぎ", originalSurface: "かいぎ")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: distantHighBoostSingle),
                fullReading: "かいぎ",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "かいぎ": ["かいぎ", "会議"],
                ])
            )
        )
        #expect(blockedHighBoost[0].surface == "かいぎ")
        #expect(blockedHighBoost[0].wasAutoReranked == false)

        // 2. 遠方単発かつ低ブーストの 4 文字全ひらがな→2 文字漢字（kaden_012 相当）も却下
        let distantLowBoostSingle = "画面に表示された設定を確認する。" + String(repeating: "あ", count: 590)
        let blockedLowBoost = processor.process(
            clauses: [ConversionClause(reading: "せってい", originalSurface: "せってい")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: distantLowBoostSingle),
                fullReading: "せってい",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "せってい": ["せってい", "設定"],
                ])
            )
        )
        #expect(blockedLowBoost[0].surface == "せってい")
        #expect(blockedLowBoost[0].wasAutoReranked == false)

        // 3. 正当境界: 近傍（300 文字以内）の 2 文字漢字（かすみの → 霞野）は許可
        let nearValid = processor.process(
            clauses: [ConversionClause(reading: "かすみの", originalSurface: "かすみの")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "霞野市の防災計画を策定した。"),
                fullReading: "かすみの",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "かすみの": ["かすみの", "霞野"],
                ])
            )
        )
        #expect(nearValid[0].surface == "霞野")
        #expect(nearValid[0].wasAutoReranked == true)

        // 4. 正当境界: 遠方（300 文字超）でも 2 回以上出現する 2 文字漢字は許可
        let distantMultiple = "霞野で打ち合わせを行い、再び霞野を訪れた。" + String(repeating: "あ", count: 1_500)
        let allowedMultiple = processor.process(
            clauses: [ConversionClause(reading: "かすみの", originalSurface: "かすみの")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: distantMultiple),
                fullReading: "かすみの",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "かすみの": ["かすみの", "霞野"],
                ])
            )
        )
        #expect(allowedMultiple[0].surface == "霞野")
        #expect(allowedMultiple[0].wasAutoReranked == true)

        // 5. 正当境界: 遠方単発でも 3 文字以上の内容語（白樺坂）および 3 文字以上全カタカナ（ケール）は許可
        let distantThreeChar = "夕暮れの白樺坂を歩き、ケールを買った。" + String(repeating: "あ", count: 1_200)
        let allowedThreeChar = processor.process(
            clauses: [
                ConversionClause(reading: "しらかばざか", originalSurface: "しらかばざか"),
                ConversionClause(reading: "けーる", originalSurface: "けーる"),
            ],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: distantThreeChar),
                fullReading: "しらかばざかけーる",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "しらかばざか": ["しらかばざか", "白樺坂"],
                    "けーる": ["けーる", "ケール"],
                ])
            )
        )
        #expect(allowedThreeChar[0].surface == "白樺坂")
        #expect(allowedThreeChar[0].wasAutoReranked == true)
        #expect(allowedThreeChar[1].surface == "ケール")
        #expect(allowedThreeChar[1].wasAutoReranked == true)
    }

    @Test("Phase 4B.1 補強②: 2文字漢字の漢字複合語内 substring 誤一致除外と遠方単発 matchedFullText 閾値整合を検証する")
    func blocksTwoCharKanjiCompoundSubstringAndEnforcesDistantSingleFullMatchThreshold() {
        let scorer = ContextLexicalScorer(configuration: AutoRerankingClausePostProcessorConfiguration.defaultRerankingConfiguration)

        // 1. ContextLexicalScorer 単体: 3 文字以上漢字複合語の途中・末尾・4 文字複合語先頭を除外
        let compoundSources = scorer.prepareContextSources(
            from: InputContext(precedingText: "国立大学と帝国大学の仕様設計を確認する。")
        )
        for blockedTerm in ["立大", "大学", "国立", "仕様", "設計"] {
            let eval = scorer.evaluateBoost(
                for: blockedTerm,
                preparedSources: compoundSources,
                fixedAlphanumericTerms: [],
                partialTokens: [blockedTerm],
                allowPartialMatch: true,
                checkTruncatedKanjiHiraganaBoundary: true,
                checkTwoCharKanjiCompoundBoundary: true
            )
            #expect(eval.boost == 0, "複合語内 2 文字漢字サブストリング「\(blockedTerm)」は除外されるべき")
        }

        // 2. ContextLexicalScorer 単体: 単独 2 文字漢字および固有名詞＋1 文字接尾漢字（霞野市・汐見駅）は許可
        let validSources = scorer.prepareContextSources(
            from: InputContext(precedingText: "霞野市の汐見駅で原稿の校正を行った。")
        )
        for allowedTerm in ["霞野", "汐見", "校正"] {
            let eval = scorer.evaluateBoost(
                for: allowedTerm,
                preparedSources: validSources,
                fixedAlphanumericTerms: [],
                partialTokens: [allowedTerm],
                allowPartialMatch: true,
                checkTruncatedKanjiHiraganaBoundary: true,
                checkTwoCharKanjiCompoundBoundary: true
            )
            #expect(eval.boost > 0, "正当な 2 文字漢字「\(allowedTerm)」は一致すべき")
            #expect(eval.matchedFullText == true)
        }

        // 3. AutoRerankingClausePostProcessor 経由: 複合語末尾（帝国大学→大学）の誤昇格を抑止
        let processor = AutoRerankingClausePostProcessor()
        let compoundSuffixBlocked = processor.process(
            clauses: [ConversionClause(reading: "だいがく", originalSurface: "大額")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "歴史ある帝国大学の資料を読む。"),
                fullReading: "だいがく",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "だいがく": ["大額", "大学"],
                ])
            )
        )
        #expect(compoundSuffixBlocked[0].surface == "大額")
        #expect(compoundSuffixBlocked[0].wasAutoReranked == false)

        // 4. 遠方（300 文字超）の単発 2 文字漢字全文一致（boost < 2.2）は KK / KKH とも抑止
        let distantLowBoost = "原稿の校正を依頼した。" + String(repeating: "あ", count: 550)
        let blockedDistantKK = processor.process(
            clauses: [ConversionClause(reading: "こうせい", originalSurface: "構成")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: distantLowBoost),
                fullReading: "こうせい",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせい": ["構成", "校正"],
                ])
            )
        )
        #expect(blockedDistantKK[0].surface == "構成")
        #expect(blockedDistantKK[0].wasAutoReranked == false)

        let blockedDistantKKH = processor.process(
            clauses: [ConversionClause(reading: "こうせいを", originalSurface: "構成を")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: distantLowBoost),
                fullReading: "こうせいを",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせいを": ["構成を", "校正を"],
                ])
            )
        )
        #expect(blockedDistantKKH[0].surface == "構成を")
        #expect(blockedDistantKKH[0].wasAutoReranked == false)

        // 5. 正当境界: 近傍（300 文字以内）または遠方複数回出現の 2 文字漢字全文一致は許可
        let nearSingle = "原稿の校正を依頼した。" + String(repeating: "あ", count: 150)
        let allowedNear = processor.process(
            clauses: [ConversionClause(reading: "こうせい", originalSurface: "構成")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: nearSingle),
                fullReading: "こうせい",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせい": ["構成", "校正"],
                ])
            )
        )
        #expect(allowedNear[0].surface == "校正")
        #expect(allowedNear[0].wasAutoReranked == true)

        let distantMulti = "原稿の校正を進め、その後に校正を終えた。" + String(repeating: "あ", count: 1_200)
        let allowedDistantMulti = processor.process(
            clauses: [ConversionClause(reading: "こうせい", originalSurface: "構成")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: distantMulti),
                fullReading: "こうせい",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "こうせい": ["構成", "校正"],
                ])
            )
        )
        #expect(allowedDistantMulti[0].surface == "校正")
        #expect(allowedDistantMulti[0].wasAutoReranked == true)
    }

    @Test("Phase 4B.1 補強③: ASCII 英数字含有読みのスキップと ASCII 大小文字差のみ候補の昇格禁止を検証する")
    func blocksAsciiAlphanumericReadingsAndCaseOnlySwaps() {
        let processor = AutoRerankingClausePostProcessor()

        // 1. coreReading に ASCII 英数字を含む文節は辞書引き 0 回でスキップ（smax_048 相当）
        let asciiReadingLookup = RecordingDictionaryLookup(responses: [
            "ios": ["ios", "IOS", "iOS"],
            "apiを": ["apiを", "APIを"],
            "ver2": ["ver2", "VER2"],
        ])
        let asciiReadingClauses = [
            ConversionClause(reading: "ios", originalSurface: "ios"),
            ConversionClause(reading: "apiを", originalSurface: "apiを"),
            ConversionClause(reading: "ver2", originalSurface: "ver2"),
        ]
        let asciiReadingResult = processor.process(
            clauses: asciiReadingClauses,
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "IOS と APIを VER2 で検証する。"),
                fullReading: "iosapiをver2",
                dictionaryLookup: asciiReadingLookup
            )
        )
        #expect(asciiReadingResult == asciiReadingClauses)
        #expect(asciiReadingLookup.recordedReadings.isEmpty)

        // 2. かな読みであっても、元 1 位と候補が ASCII 大小文字の差のみの場合は昇格禁止
        let caseSwapResult = processor.process(
            clauses: [ConversionClause(reading: "あいおーえす", originalSurface: "iOS")],
            context: ClausePostProcessingContext(
                inputContext: InputContext(precedingText: "最新の IOS 端末をテストする。"),
                fullReading: "あいおーえす",
                dictionaryLookup: RecordingDictionaryLookup(responses: [
                    "あいおーえす": ["iOS", "IOS"],
                ])
            )
        )
        #expect(caseSwapResult[0].surface == "iOS")
        #expect(caseSwapResult[0].wasAutoReranked == false)

        // 3. ヘルパー関数の直接境界検証
        #expect(AutoRerankingClausePostProcessor.isAsciiCaseOnlyDifference("ios", "IOS") == true)
        #expect(AutoRerankingClausePostProcessor.isAsciiCaseOnlyDifference("iOS端末", "IOS端末") == true)
        #expect(AutoRerankingClausePostProcessor.isAsciiCaseOnlyDifference("iOS", "iOS") == false)
        #expect(AutoRerankingClausePostProcessor.isAsciiCaseOnlyDifference("構成", "校正") == false)
        #expect(AutoRerankingClausePostProcessor.isAsciiCaseOnlyDifference("Go", "Golang") == false)
    }
}
