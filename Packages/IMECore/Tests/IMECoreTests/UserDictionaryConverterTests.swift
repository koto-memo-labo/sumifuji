import Foundation
import KotoTypeStorage
import Testing
@testable import IMECore

@Suite("ユーザー辞書変換統合・機密入力欄遮断・日常語非干渉テスト")
struct UserDictionaryConverterTests {
    private func makeEntry(
        reading: String,
        word: String,
        partOfSpeech: UserDictionaryPartOfSpeech = .properNoun,
        comment: String = ""
    ) throws -> UserDictionaryEntry {
        try UserDictionaryEntry.validated(
            reading: reading,
            word: word,
            partOfSpeech: partOfSpeech,
            comment: comment
        ).get()
    }

    // MARK: - コスト計算・補完ロジック

    @Test("ユーザー辞書コスト計算が読み長・同一読み件数・下限 -14.5 の仕様どおりである")
    func computesUserDictionaryCostAccurately() {
        #expect(AzooKeyConverter.userDictionaryCost(readingLength: 3, sameReadingIndex: 0) == -10.0)
        #expect(AzooKeyConverter.userDictionaryCost(readingLength: 6, sameReadingIndex: 0) == -10.0)
        #expect(abs(AzooKeyConverter.userDictionaryCost(readingLength: 4, sameReadingIndex: 1) - (-10.05)) < 0.0001)
        #expect(abs(AzooKeyConverter.userDictionaryCost(readingLength: 4, sameReadingIndex: 2) - (-10.10)) < 0.0001)

        #expect(AzooKeyConverter.userDictionaryCost(readingLength: 1, sameReadingIndex: 0) == -11.5)
        #expect(AzooKeyConverter.userDictionaryCost(readingLength: 2, sameReadingIndex: 0) == -11.5)
        #expect(abs(AzooKeyConverter.userDictionaryCost(readingLength: 2, sameReadingIndex: 1) - (-11.55)) < 0.0001)

        // 多数重複時でも下限 -14.5 を下回らない。
        #expect(AzooKeyConverter.userDictionaryCost(readingLength: 2, sameReadingIndex: 200) == -14.5)
        #expect(AzooKeyConverter.userDictionaryCost(readingLength: 5, sameReadingIndex: 500) == -14.5)
    }

    @Test("単体完全一致優先配置が登録語を 1 位へ重複排除配置し元の 1 位を直後へ保持する")
    func prioritizesExactMatchesAtTopWhileKeepingOriginalPrimaryRightAfter() throws {
        let u1 = try makeEntry(reading: "みるはると", word: "海晴斗", partOfSpeech: .givenName)
        let u2 = try makeEntry(reading: "みるはると", word: "見春人", partOfSpeech: .givenName)

        // 元の 1 位がカタカナ・2 位に既に登録語が含まれているケースでも重複させず先頭へ昇格する。
        let base = [
            ConversionCandidate(text: "ミルハルト", reading: "みるはると"),
            ConversionCandidate(text: "海晴斗", reading: "みるはると"),
            ConversionCandidate(text: "見る春と", reading: "みるはると"),
        ]

        let prioritized = AzooKeyConverter.prioritizeExactUserDictionaryCandidates(
            in: base,
            exactMatches: [u1, u2],
            reading: "みるはると",
            maxCount: 5
        )
        let texts = prioritized.map(\.text)

        #expect(texts == ["海晴斗", "見春人", "ミルハルト", "見る春と", "みるはると"])
        #expect(Set(texts).count == texts.count)

        // maxCount == 1 でも先頭 1 件＋元の未変換読みフォールバックを維持する。
        let limited = AzooKeyConverter.prioritizeExactUserDictionaryCandidates(
            in: base,
            exactMatches: [u1, u2],
            reading: "みるはると",
            maxCount: 1
        )
        #expect(limited.map(\.text) == ["海晴斗", "みるはると"])
    }

    @Test("単体完全一致の文節優先配置が複数文節誤分割を単一文節の第 1 候補へ救済する")
    func prioritizesExactMatchesAsSingleClauseOverMisSegmentedCandidates() throws {
        let entry = try makeEntry(reading: "そらみつき", word: "空光希", partOfSpeech: .givenName)
        let misSegmented = SegmentedCandidate(
            candidate: ConversionCandidate(text: "空三日月", reading: "そらみつき"),
            clauses: [
                ConversionClause(reading: "そら", originalSurface: "空", kind: .kana),
                ConversionClause(reading: "みつき", originalSurface: "三日月", kind: .kana),
            ]
        )
        let katakana = SegmentedCandidate(
            candidate: ConversionCandidate(text: "ソラミツキ", reading: "そらみつき"),
            clauses: [
                ConversionClause(reading: "そらみつき", originalSurface: "ソラミツキ", kind: .kana),
            ]
        )

        let prioritized = AzooKeyConverter.prioritizeExactUserDictionarySegmentedCandidates(
            in: [misSegmented, katakana],
            exactMatches: [entry],
            reading: "そらみつき",
            maxCount: 5
        )

        #expect(prioritized.first?.candidate.text == "空光希")
        #expect(prioritized.first?.clauses.count == 1)
        #expect(prioritized.first?.clauses.first?.reading == "そらみつき")
        #expect(prioritized.first?.clauses.first?.originalSurface == "空光希")
        #expect(prioritized.map(\.candidate.text) == ["空光希", "空三日月", "ソラミツキ", "そらみつき"])
        #expect(prioritized[1].clauses.count == 2)
    }

    @Test("軽量辞書ルックアップ向け形態素補完は既存 1 位を変えず 2 位以降へ品詞 CID/MID 付きで補完する")
    func completesMissingExactMorphemeMatchesAfterFirstCandidateOnly() throws {
        let u1 = try makeEntry(reading: "きょう", word: "京東テスト", partOfSpeech: .properNoun)
        let u2 = try makeEntry(reading: "きょう", word: "今日", partOfSpeech: .noun)
        let u3 = try makeEntry(reading: "きょう", word: "協働テスト", partOfSpeech: .sahenNoun)

        let base = [
            ClauseDictionaryCandidate(candidate: ConversionCandidate(text: "今日", reading: "きょう"), morphemes: []),
            ClauseDictionaryCandidate(candidate: ConversionCandidate(text: "京", reading: "きょう"), morphemes: []),
            ClauseDictionaryCandidate(candidate: ConversionCandidate(text: "強", reading: "きょう"), morphemes: []),
        ]

        let completed = AzooKeyConverter.insertMissingExactUserDictionaryMorphemeCandidates(
            into: base,
            exactMatches: [u1, u2, u3],
            reading: "きょう",
            maxCount: 5
        )
        let texts = completed.map(\.text)

        #expect(texts == ["今日", "京東テスト", "協働テスト", "京", "強"])
        #expect(completed[1].morphemes.first?.lcid == UserDictionaryPartOfSpeech.properNoun.cid)
        #expect(completed[2].morphemes.first?.lcid == UserDictionaryPartOfSpeech.sahenNoun.cid)
        #expect(completed[2].morphemes.first?.mid == UserDictionaryPartOfSpeech.sahenNoun.mid)
    }

    // MARK: - 変換エンジン統合（通常・単文節・再変換・軽量辞書ルックアップ）

    @Test("ユーザー辞書語が通常変換・単文節初回変換・reconvertClause・軽量辞書ルックアップの全経路へ反映される")
    func injectsUserDictionaryAcrossAllConversionPaths() throws {
        let entries = [
            try makeEntry(reading: "ことたいぷ", word: "KotoType", partOfSpeech: .properNoun),
            try makeEntry(reading: "ことたいぷ", word: "琴タイプ", partOfSpeech: .noun),
            try makeEntry(reading: "みどりやま", word: "緑山製作所", partOfSpeech: .organization),
            try makeEntry(reading: "てすとさへん", word: "検証配備", partOfSpeech: .sahenNoun),
        ]
        let provider = StaticUserDictionaryProvider(entries: entries)
        let converter = AzooKeyConverter(userDictionaryProvider: provider)

        // 1. 通常変換（同一読み・複数単語は登録順で先頭に並ぶ）
        let fullCandidates = converter.convert(reading: "ことたいぷ", context: .empty).map(\.text)
        #expect(fullCandidates.first == "KotoType")
        #expect(fullCandidates.count >= 2 && fullCandidates[1] == "琴タイプ")

        // 2. 単文節初回変換（convertWithClauses：fullCandidates と clauses[0] の 1 位が一致）
        let initialSingle = converter.convertWithClauses(segments: [.kana("ことたいぷ")], context: .empty)
        #expect(initialSingle.clauses.count == 1)
        #expect(initialSingle.clauses[0].surface == "KotoType")
        #expect(initialSingle.fullCandidates.first?.text == "KotoType")
        let singleClauseTexts = initialSingle.clauses[0].candidates.map(\.text)
        #expect(singleClauseTexts.first == "KotoType")
        #expect(singleClauseTexts.contains("琴タイプ"))

        // 3. 複文節変換内での部分一致注入
        let multiSentence = converter.convertWithClauses(
            segments: [.kana("ことたいぷをつかう")],
            context: .empty
        )
        let joinedPrimary = multiSentence.clauses.map(\.surface).joined()
        let fullJoinedCandidates = multiSentence.fullCandidates.map(\.text)
        #expect(
            joinedPrimary.contains("KotoType") || fullJoinedCandidates.contains { $0.contains("KotoType") }
        )

        // 4. reconvertClause
        let reconverted = converter.reconvertClause(reading: "みどりやま", context: .empty).map(\.text)
        #expect(reconverted.first == "緑山製作所")

        // 5. 軽量辞書ルックアップ（形態素 CID/MID 付き）
        let dictCandidates = converter.lookupDictionaryCandidatesWithMorphemes(
            reading: "てすとさへん",
            maxCount: 6
        )
        let matchedSahen = dictCandidates.first { $0.text == "検証配備" }
        #expect(matchedSahen != nil)
        #expect(matchedSahen?.morphemes.first?.lcid == UserDictionaryPartOfSpeech.sahenNoun.cid)
        #expect(matchedSahen?.morphemes.first?.mid == UserDictionaryPartOfSpeech.sahenNoun.mid)
    }

    @Test("動的カタカナ辞書と同一 (word, katakanaReading) が重複した場合はユーザー辞書側が優先される")
    func prefersUserDictionaryOverDynamicKatakanaOnOverlap() throws {
        let entry = try makeEntry(
            reading: "ぱふぇすたっく",
            word: "パフェスタック",
            partOfSpeech: .organization
        )
        let provider = StaticUserDictionaryProvider(entries: [entry])
        let converter = AzooKeyConverter(
            dynamicKatakanaConfiguration: .enabledDefault,
            userDictionaryProvider: provider
        )

        let context = InputContext(precedingText: "新しいパフェスタックを導入する。")
        let combined = converter.buildCombinedDynamicElements(for: "ぱふぇすたっく", context: context)
        let matching = combined.filter { $0.word == "パフェスタック" && $0.ruby == "パフェスタック" }

        #expect(matching.count == 1)
        #expect(matching.first?.lcid == UserDictionaryPartOfSpeech.organization.cid)
        #expect(matching.first?.mid == UserDictionaryPartOfSpeech.organization.mid)
    }

    // MARK: - 機密入力欄（InputContext.secure）完全バイパス

    @Test("InputContext.secure 時はユーザー辞書のラティス注入・完全一致補完・軽量ルックアップすべてを完全バイパスする")
    func bypassesUserDictionaryCompletelyInSecureField() throws {
        let entries = [
            try makeEntry(reading: "ことたいぷ", word: "KotoType", partOfSpeech: .properNoun),
            try makeEntry(reading: "きょう", word: "京東独自語", partOfSpeech: .properNoun),
            try makeEntry(reading: "みるはると", word: "海晴斗", partOfSpeech: .givenName),
        ]
        let provider = StaticUserDictionaryProvider(entries: entries)
        let plainConverter = AzooKeyConverter()
        let userDictConverter = AzooKeyConverter(userDictionaryProvider: provider)
        let hybridWithUserDict = ContextRerankingConverter(
            base: userDictConverter,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        // 念のため通常欄では確実に登録語が 1 位に出る前提を確認。
        #expect(userDictConverter.convert(reading: "ことたいぷ", context: .empty).first?.text == "KotoType")
        #expect(userDictConverter.convert(reading: "みるはると", context: .empty).first?.text == "海晴斗")

        for reading in ["ことたいぷ", "きょう", "みるはると"] {
            let plainFull = plainConverter.convert(reading: reading, context: .empty)
            let secureFull = userDictConverter.convert(reading: reading, context: .secure)
            let secureHybrid = hybridWithUserDict.convert(reading: reading, context: .secure)
            #expect(secureFull == plainFull)
            #expect(secureHybrid == plainFull)
            #expect(!secureFull.map(\.text).contains("KotoType"))
            #expect(!secureFull.map(\.text).contains("京東独自語"))
            #expect(!secureFull.map(\.text).contains("海晴斗"))

            let plainClauses = plainConverter.convertWithClauses(segments: [.kana(reading)], context: .empty)
            let secureClauses = userDictConverter.convertWithClauses(segments: [.kana(reading)], context: .secure)
            let secureHybridClauses = hybridWithUserDict.convertWithClauses(segments: [.kana(reading)], context: .secure)
            #expect(secureClauses == plainClauses)
            #expect(secureHybridClauses == plainClauses)

            let plainReconvert = plainConverter.reconvertClause(reading: reading, context: .empty)
            let secureReconvert = userDictConverter.reconvertClause(reading: reading, context: .secure)
            let secureHybridReconvert = hybridWithUserDict.reconvertClause(reading: reading, context: .secure)
            #expect(secureReconvert == plainReconvert)
            #expect(secureHybridReconvert == plainReconvert)
        }

        // buildCombinedDynamicElements 自体も secure 時は空。
        #expect(userDictConverter.buildCombinedDynamicElements(for: "ことたいぷ", context: .secure).isEmpty)

        // 内部軽量辞書ルックアップの allowUserDictionary: false でもユーザー辞書語は一切混入しない。
        let secureLookup = userDictConverter.lookupDictionaryCandidatesWithMorphemesInternal(
            reading: "ことたいぷ",
            maxCount: 10,
            allowUserDictionary: false
        )
        #expect(!secureLookup.map(\.text).contains("KotoType"))
    }

    // MARK: - 単体完全一致 1 位優先・同一読み文脈協調・複文節／混在の日常語非干渉（Plain）

    @Test("4 文字人名読み（品詞＝名）の単体変換でユーザー辞書語が第 1 候補になり元の候補が 2 位以降に保持される（Plain / Hybrid）")
    func promotesFourCharGivenNameToFirstCandidateInPlainAndHybrid() throws {
        let entries = [
            try makeEntry(reading: "みるはると", word: "海晴斗", partOfSpeech: .givenName),
            try makeEntry(reading: "そらみつき", word: "空光希", partOfSpeech: .givenName),
        ]
        let provider = StaticUserDictionaryProvider(entries: entries)
        let converter = AzooKeyConverter(userDictionaryProvider: provider)
        let hybrid = ContextRerankingConverter(
            base: converter,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        for (reading, expectedWord) in [("みるはると", "海晴斗"), ("そらみつき", "空光希")] {
            let converted = hybrid.convert(reading: reading, context: .empty)
            #expect(converted.first?.text == expectedWord)
            #expect(converted.count >= 2)
            #expect(Set(converted.map(\.text)).count == converted.count)

            let initial = hybrid.convertWithClauses(segments: [.kana(reading)], context: .empty)
            #expect(initial.clauses.count == 1)
            #expect(initial.clauses[0].surface == expectedWord)
            #expect(initial.clauses[0].candidates.first?.text == expectedWord)
            #expect(initial.fullCandidates.first?.text == expectedWord)

            let reconverted = hybrid.reconvertClause(reading: reading, context: .empty)
            #expect(reconverted.first?.text == expectedWord)
            #expect(reconverted.map(\.text).contains(reading))
        }
    }

    @Test("同一読み複数登録時は文脈なしで登録順 1 位、前文脈に 2 語目が出現するとリランカーで 2 語目が 1 位になる")
    func cooperatesBetweenExactPriorityAndContextRerankerForMultipleEntries() throws {
        let entries = [
            try makeEntry(reading: "ことたいぷ", word: "KotoType", partOfSpeech: .properNoun),
            try makeEntry(reading: "ことたいぷ", word: "琴タイプ", partOfSpeech: .noun),
        ]
        let provider = StaticUserDictionaryProvider(entries: entries)
        let base = AzooKeyConverter(userDictionaryProvider: provider)
        let hybrid = ContextRerankingConverter(
            base: base,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        // 文脈なし時は登録順 1 位の KotoType が先頭、2 位に琴タイプ。
        let noContext = hybrid.convertWithClauses(segments: [.kana("ことたいぷ")], context: .empty)
        #expect(noContext.clauses.count == 1)
        #expect(noContext.clauses[0].surface == "KotoType")
        #expect(noContext.fullCandidates.first?.text == "KotoType")
        #expect(noContext.clauses[0].candidates.count >= 2 && noContext.clauses[0].candidates[1].text == "琴タイプ")

        // 前文脈に 2 語目の「琴タイプ」が出現する場合は文脈リランカーが 2 語目を 1 位へ昇格する。
        let secondContext = InputContext(precedingText: "和楽器の琴タイプについて調査している。")
        let contextual = hybrid.convertWithClauses(segments: [.kana("ことたいぷ")], context: secondContext)
        #expect(contextual.clauses.count == 1)
        #expect(contextual.clauses[0].surface == "琴タイプ")
        #expect(contextual.fullCandidates.first?.text == "琴タイプ")
        #expect(contextual.clauses[0].candidates.contains { $0.text == "KotoType" })

        let reconvertedContextual = hybrid.reconvertClause(reading: "ことたいぷ", context: secondContext)
        #expect(reconvertedContextual.first?.text == "琴タイプ")
        #expect(reconvertedContextual.contains { $0.text == "KotoType" })
    }

    @Test("単体完全一致ではユーザー辞書語を 1 位にしつつ、元の日常語を 2 位以降に保ち、複文節・混在入力では日常語 1 位を壊さない（Plain）")
    func prioritizesExactMatchOnSingleReadingAndPreservesDailyWordsInSentencesInPlainMode() throws {
        let dailyCases: [(reading: String, expectedDailyTop: String, userWord: String)] = [
            ("きょう", "今日", "京東テスト"),
            ("にほん", "日本", "二本テスト"),
            ("かいしゃ", "会社", "快社テスト"),
            ("でんわ", "電話", "伝話テスト"),
            ("あした", "明日", "芦田テスト"),
            ("ひと", "人", "非戸テスト"),
            ("みず", "水", "見図テスト"),
        ]

        let entries = try dailyCases.map {
            try makeEntry(reading: $0.reading, word: $0.userWord, partOfSpeech: .properNoun)
        }
        let provider = StaticUserDictionaryProvider(entries: entries)
        let converter = AzooKeyConverter(userDictionaryProvider: provider)

        // 1. 単体完全一致ではユーザー辞書語が 1 位になり、元の日常語が 2 位以降に保持される。
        for testCase in dailyCases {
            let candidates = converter.convert(reading: testCase.reading, context: .empty)
            let texts = candidates.map(\.text)
            #expect(
                texts.first == testCase.userWord,
                "単体完全一致「\(testCase.reading)」の 1 位はユーザー辞書語「\(testCase.userWord)」であるべき（実際: \(texts.first ?? "nil")）"
            )
            #expect(
                texts.dropFirst().contains(testCase.expectedDailyTop),
                "元の日常語「\(testCase.expectedDailyTop)」は 2 位以降で選択可能に保持されるべき（候補: \(texts)）"
            )
        }

        // 2. 複文節（日常文）では完全一致にならないため日常語 1 位を壊さない。
        let dailySentences: [(reading: String, expectedDailyWord: String, forbiddenUserWord: String)] = [
            ("きょうはいいてんき", "今日", "京東テスト"),
            ("かいしゃへいく", "会社", "快社テスト"),
            ("あしたでんわする", "電話", "伝話テスト"),
        ]
        for sentence in dailySentences {
            let converted = converter.convertWithClauses(segments: [.kana(sentence.reading)], context: .empty)
            let joinedSurface = converted.clauses.map(\.surface).joined()
            #expect(
                joinedSurface.contains(sentence.expectedDailyWord),
                "Plain 複文節「\(sentence.reading)」は日常語「\(sentence.expectedDailyWord)」を保つべき（実際: \(joinedSurface)）"
            )
            #expect(
                !joinedSurface.contains(sentence.forbiddenUserWord),
                "Plain 複文節「\(sentence.reading)」にユーザー辞書語「\(sentence.forbiddenUserWord)」が 1 位混入してはいけない（実際: \(joinedSurface)）"
            )
        }

        // 3. かな・英字混在入力では単体完全一致優先を発火させず日常語 1 位を保つ。
        let mixedSegments: [CompositionSegment] = [
            .kana("きょう"),
            .alphanumeric("GitHub"),
        ]
        let mixedConverted = converter.convertWithClauses(segments: mixedSegments, context: .empty)
        let mixedSurface = mixedConverted.clauses.map(\.surface).joined()
        #expect(mixedSurface == "今日GitHub")
        #expect(!mixedSurface.contains("京東テスト"))
    }

    // MARK: - WarmupPromotingConverter 共有プロバイダ

    @Test("WarmupPromotingConverter.makeDefaultHybrid が共有 UserDictionaryProviding の動的更新を反映する")
    func sharesUserDictionaryProviderInWarmupPromotingConverter() throws {
        let provider = StaticUserDictionaryProvider(entries: [])
        let coordinator = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: false,
            userDictionaryProvider: provider,
            modelURLResolver: { nil }
        )

        let before = coordinator.convert(reading: "ことたいぷ", context: .empty).map(\.text)
        #expect(!before.contains("KotoType"))

        // プロバイダを更新すると再構築なしで即時反映される。
        provider.replace(entries: [try makeEntry(reading: "ことたいぷ", word: "KotoType")])
        let after = coordinator.convert(reading: "ことたいぷ", context: .empty).map(\.text)
        #expect(after.contains("KotoType"))

        // 機密入力欄では依然としてバイパスされる。
        let secureAfter = coordinator.convert(reading: "ことたいぷ", context: .secure).map(\.text)
        #expect(!secureAfter.contains("KotoType"))
    }

    // MARK: - Zenzai 有効時の実テスト（単体完全一致 1 位優先・複文節日常語非干渉・文脈併用・機密遮断）

    @Test(
        "Zenzai 有効時に単体完全一致語は第 1 候補になり、複文節日常文では日常語 1 位を壊さず、機密欄では完全バイパスされる",
        .enabled(if: ZenzaiBenchmarkTests.canRunRealZenzaiBenchmark)
    )
    func verifiesExactPriorityDailySentenceNonInterferenceAndSecureBypassWithRealZenzai() throws {
        let modelURL = try #require(ZenzaiModelLocator.resolveModelURL())
        let dailyCases: [(reading: String, expectedDailyTop: String, userWord: String)] = [
            ("きょう", "今日", "京東テスト"),
            ("にほん", "日本", "二本テスト"),
            ("かいしゃ", "会社", "快社テスト"),
            ("でんわ", "電話", "伝話テスト"),
            ("あした", "明日", "芦田テスト"),
            ("じかん", "時間", "次官テスト"),
            ("しごと", "仕事", "私語徒テスト"),
            ("ひと", "人", "非戸テスト"),
            ("みず", "水", "見図テスト"),
        ]
        var entries = try dailyCases.map {
            try makeEntry(reading: $0.reading, word: $0.userWord, partOfSpeech: .properNoun)
        }
        entries.append(try makeEntry(reading: "ことたいぷ", word: "KotoType", partOfSpeech: .properNoun))
        entries.append(try makeEntry(reading: "ことたいぷ", word: "琴タイプ", partOfSpeech: .noun))
        entries.append(try makeEntry(reading: "みるはると", word: "海晴斗", partOfSpeech: .givenName))
        entries.append(try makeEntry(reading: "そらみつき", word: "空光希", partOfSpeech: .givenName))

        let provider = StaticUserDictionaryProvider(entries: entries)
        let plainConverter = AzooKeyConverter(preloadDictionary: true)
        let zenzaiConverter = AzooKeyConverter(
            preloadDictionary: true,
            zenzaiConfiguration: ZenzaiConfiguration(modelURL: modelURL),
            userDictionaryProvider: provider
        )
        let hybridConverter = ContextRerankingConverter(
            base: zenzaiConverter,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        #expect(zenzaiConverter.warmUpZenzai() == true)
        #expect(!zenzaiConverter.isZenzaiDisabledForFallback)

        // 0. 実機再現ケース：4 文字人名読み（品詞＝名）の単体完全一致でカタカナ等に負けず第 1 候補になること。
        for (reading, expectedWord, expectedKatakana) in [
            ("みるはると", "海晴斗", "ミルハルト"),
            ("そらみつき", "空光希", "ソラミツキ"),
        ] {
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let initial = hybridConverter.convertWithClauses(segments: [.kana(reading)], context: .empty)
            #expect(initial.clauses.count == 1)
            #expect(initial.clauses[0].surface == expectedWord)
            #expect(initial.fullCandidates.first?.text == expectedWord)
            let clauseTexts = initial.clauses[0].candidates.map(\.text)
            #expect(clauseTexts.first == expectedWord)
            #expect(clauseTexts.dropFirst().contains(expectedKatakana))

            zenzaiConverter.purgeZenzaiMemoizationCache()
            let reconverted = hybridConverter.reconvertClause(reading: reading, context: .empty).map(\.text)
            #expect(reconverted.first == expectedWord)
            #expect(reconverted.dropFirst().contains(expectedKatakana))
        }

        // 1. 単体完全一致ではユーザー辞書語が第 1 候補になり、元の日常語が 2 位以降で選択可能に保持されること。
        for testCase in dailyCases {
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let initial = hybridConverter.convertWithClauses(
                segments: [.kana(testCase.reading)],
                context: .empty
            )
            let initialTop = initial.clauses.map(\.surface).joined()
            let initialCandidates = initial.clauses.first?.candidates.map(\.text) ?? []

            #expect(
                initialTop == testCase.userWord,
                "Zenzai Hybrid 単体完全一致初回変換: 読み「\(testCase.reading)」の 1 位がユーザー辞書語「\(testCase.userWord)」であるべき（実際: \(initialTop)）"
            )
            #expect(
                initial.fullCandidates.first?.text == testCase.userWord,
                "Zenzai Hybrid 単体完全一致初回変換: fullCandidates 先頭も「\(testCase.userWord)」であるべき"
            )
            #expect(
                initialCandidates.dropFirst().contains(testCase.expectedDailyTop),
                "Zenzai Hybrid 単体完全一致初回変換: 元の日常語「\(testCase.expectedDailyTop)」が 2 位以降に保持されるべき（候補: \(initialCandidates)）"
            )

            zenzaiConverter.purgeZenzaiMemoizationCache()
            let reconverted = hybridConverter.reconvertClause(reading: testCase.reading, context: .empty)
            let reconvertedTexts = reconverted.map(\.text)
            #expect(
                reconvertedTexts.first == testCase.userWord,
                "Zenzai Hybrid 再変換: 読み「\(testCase.reading)」の 1 位がユーザー辞書語「\(testCase.userWord)」であるべき（実際: \(reconvertedTexts.first ?? "nil")）"
            )
            #expect(
                reconvertedTexts.dropFirst().contains(testCase.expectedDailyTop),
                "Zenzai Hybrid 再変換: 元の日常語「\(testCase.expectedDailyTop)」が 2 位以降に保持されるべき"
            )
        }

        // 1b. 複文節（日常文）内では高頻度日常語と同音のユーザー辞書語が 1 位を乗っ取らないこと。
        let dailySentences: [(reading: String, expectedDailyWord: String, forbiddenUserWord: String)] = [
            ("きょうはいいてんき", "今日", "京東テスト"),
            ("かいしゃへいく", "会社", "快社テスト"),
            ("あしたでんわする", "電話", "伝話テスト"),
            ("しごとがおわった", "仕事", "私語徒テスト"),
        ]
        for sentence in dailySentences {
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let converted = hybridConverter.convertWithClauses(
                segments: [.kana(sentence.reading)],
                context: .empty
            )
            let joinedSurface = converted.clauses.map(\.surface).joined()
            #expect(
                joinedSurface.contains(sentence.expectedDailyWord),
                "Zenzai Hybrid 複文節「\(sentence.reading)」は日常語「\(sentence.expectedDailyWord)」を保つべき（実際: \(joinedSurface)）"
            )
            #expect(
                !joinedSurface.contains(sentence.forbiddenUserWord),
                "Zenzai Hybrid 複文節「\(sentence.reading)」に文脈なしユーザー辞書語「\(sentence.forbiddenUserWord)」が 1 位混入してはいけない（実際: \(joinedSurface)）"
            )
        }

        // 2. 同一読み複数登録＋文脈あり時は Hybrid リランカーで文脈一致した登録語へ自然に切り替わること。
        zenzaiConverter.purgeZenzaiMemoizationCache()
        let contextualFirst = hybridConverter.convertWithClauses(
            segments: [.kana("ことたいぷ")],
            context: InputContext(precedingText: "これからKotoTypeの設定を確認します。")
        )
        #expect(contextualFirst.clauses.first?.surface == "KotoType")

        zenzaiConverter.purgeZenzaiMemoizationCache()
        let contextualSecond = hybridConverter.convertWithClauses(
            segments: [.kana("ことたいぷ")],
            context: InputContext(precedingText: "和楽器の琴タイプについて確認します。")
        )
        #expect(contextualSecond.clauses.first?.surface == "琴タイプ")

        // 3. 機密入力欄では実 Zenzai + ユーザー辞書でも Plain と完全一致すること。
        for reading in ["ことたいぷ", "きょう", "みるはると"] {
            let plain = plainConverter.convertWithClauses(segments: [.kana(reading)], context: .empty)
            let secureHybrid = hybridConverter.convertWithClauses(segments: [.kana(reading)], context: .secure)
            #expect(secureHybrid == plain)
        }
    }
}
