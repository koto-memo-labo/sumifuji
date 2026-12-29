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

    @Test("完全一致補完が既存 1 位順位を変えず 2 位以降へ重複排除して補完する")
    func completesMissingExactMatchesAfterFirstCandidateOnly() throws {
        let u1 = try makeEntry(reading: "きょう", word: "京東テスト")
        let u2 = try makeEntry(reading: "きょう", word: "今日") // 既存 1 位と重複
        let u3 = try makeEntry(reading: "きょう", word: "協働テスト")

        let base = [
            ConversionCandidate(text: "今日", reading: "きょう"),
            ConversionCandidate(text: "京", reading: "きょう"),
            ConversionCandidate(text: "強", reading: "きょう"),
        ]

        let completed = AzooKeyConverter.insertMissingExactUserDictionaryCandidates(
            into: base,
            exactMatches: [u1, u2, u3],
            reading: "きょう",
            maxCount: 5
        )
        let texts = completed.map(\.text)

        #expect(texts.first == "今日")
        #expect(texts[1] == "京東テスト")
        #expect(texts[2] == "協働テスト")
        #expect(texts.filter { $0 == "今日" }.count == 1)
        #expect(texts.contains("きょう"))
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

        // 1. 通常変換（同一読み・複数単語）
        let fullCandidates = converter.convert(reading: "ことたいぷ", context: .empty).map(\.text)
        #expect(fullCandidates.contains("KotoType"))
        #expect(fullCandidates.contains("琴タイプ"))

        // 2. 単文節初回変換（convertWithClauses）
        let initialSingle = converter.convertWithClauses(segments: [.kana("ことたいぷ")], context: .empty)
        #expect(initialSingle.clauses.count == 1)
        let singleClauseTexts = initialSingle.clauses[0].candidates.map(\.text)
        #expect(singleClauseTexts.contains("KotoType"))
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
        #expect(reconverted.contains("緑山製作所"))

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
        ]
        let provider = StaticUserDictionaryProvider(entries: entries)
        let plainConverter = AzooKeyConverter()
        let userDictConverter = AzooKeyConverter(userDictionaryProvider: provider)
        let hybridWithUserDict = ContextRerankingConverter(
            base: userDictConverter,
            clausePostProcessor: AutoRerankingClausePostProcessor()
        )

        // 念のため通常欄では確実に登録語が出る前提を確認。
        #expect(userDictConverter.convert(reading: "ことたいぷ", context: .empty).map(\.text).contains("KotoType"))

        for reading in ["ことたいぷ", "きょう"] {
            let plainFull = plainConverter.convert(reading: reading, context: .empty)
            let secureFull = userDictConverter.convert(reading: reading, context: .secure)
            let secureHybrid = hybridWithUserDict.convert(reading: reading, context: .secure)
            #expect(secureFull == plainFull)
            #expect(secureHybrid == plainFull)
            #expect(!secureFull.map(\.text).contains("KotoType"))
            #expect(!secureFull.map(\.text).contains("京東独自語"))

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

    // MARK: - 日常語非干渉（Plain）

    @Test("高頻度日常語と同音のユーザー辞書語が文脈なしで日常語 1 位を壊さない（Plain）")
    func doesNotHijackDailyWordsWithoutContextInPlainMode() throws {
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

        for testCase in dailyCases {
            let candidates = converter.convert(reading: testCase.reading, context: .empty)
            let texts = candidates.map(\.text)
            #expect(
                texts.first == testCase.expectedDailyTop,
                "読み「\(testCase.reading)」の 1 位が日常語「\(testCase.expectedDailyTop)」のままであるべき（実際: \(texts.first ?? "nil")）"
            )
            #expect(
                texts.contains(testCase.userWord),
                "ユーザー辞書語「\(testCase.userWord)」は 2 位以降で選択可能であるべき"
            )
        }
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

    // MARK: - Zenzai 有効時の実テスト（高頻度日常語非干渉・文脈併用・機密遮断）

    @Test(
        "Zenzai 有効時でも高頻度日常語と同音のユーザー辞書語が文脈なしで日常語 1 位を乗っ取らず、機密欄では完全バイパスされる",
        .enabled(if: ZenzaiBenchmarkTests.canRunRealZenzaiBenchmark)
    )
    func verifiesDailyWordNonInterferenceAndSecureBypassWithRealZenzai() throws {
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

        // 1. 高頻度日常語と同音のユーザー辞書語が、文脈なしで日常語 1 位を壊さないこと（単文節 convertWithClauses / reconvertClause）。
        for testCase in dailyCases {
            zenzaiConverter.purgeZenzaiMemoizationCache()
            let initial = hybridConverter.convertWithClauses(
                segments: [.kana(testCase.reading)],
                context: .empty
            )
            let initialTop = initial.clauses.map(\.surface).joined()
            let initialCandidates = initial.clauses.first?.candidates.map(\.text) ?? []

            #expect(
                initialTop == testCase.expectedDailyTop,
                "Zenzai Hybrid 初回変換: 読み「\(testCase.reading)」の 1 位が日常語「\(testCase.expectedDailyTop)」であるべき（実際: \(initialTop)）"
            )
            #expect(
                initialCandidates.contains(testCase.userWord),
                "Zenzai Hybrid 初回変換: ユーザー辞書語「\(testCase.userWord)」が候補に含まれるべき（候補: \(initialCandidates)）"
            )

            zenzaiConverter.purgeZenzaiMemoizationCache()
            let reconverted = hybridConverter.reconvertClause(reading: testCase.reading, context: .empty)
            let reconvertedTexts = reconverted.map(\.text)
            #expect(
                reconvertedTexts.first == testCase.expectedDailyTop,
                "Zenzai Hybrid 再変換: 読み「\(testCase.reading)」の 1 位が日常語「\(testCase.expectedDailyTop)」であるべき（実際: \(reconvertedTexts.first ?? "nil")）"
            )
            #expect(
                reconvertedTexts.contains(testCase.userWord),
                "Zenzai Hybrid 再変換: ユーザー辞書語「\(testCase.userWord)」が候補に含まれるべき"
            )
        }

        // 1b. 複文節（日常文）内でも高頻度日常語と同音のユーザー辞書語が 1 位を乗っ取らないこと。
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

        // 2. 文脈あり時は Hybrid リランカーでユーザー辞書語を自然に出せること。
        zenzaiConverter.purgeZenzaiMemoizationCache()
        let contextual = hybridConverter.convertWithClauses(
            segments: [.kana("ことたいぷ")],
            context: InputContext(precedingText: "これからKotoTypeの設定を確認します。")
        )
        #expect(contextual.clauses.first?.surface == "KotoType")

        // 3. 機密入力欄では実 Zenzai + ユーザー辞書でも Plain と完全一致すること。
        for reading in ["ことたいぷ", "きょう"] {
            let plain = plainConverter.convertWithClauses(segments: [.kana(reading)], context: .empty)
            let secureHybrid = hybridConverter.convertWithClauses(segments: [.kana(reading)], context: .secure)
            #expect(secureHybrid == plain)
        }
    }
}
