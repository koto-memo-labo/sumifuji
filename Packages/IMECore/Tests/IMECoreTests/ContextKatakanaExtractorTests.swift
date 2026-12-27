import Foundation
import Testing
@testable import IMECore

@Suite("ContextKatakanaExtractor の抽出・逆算・フィルタテスト")
struct ContextKatakanaExtractorTests {
    @Test("3〜20文字のカタカナ語を抽出し、1〜2文字と21文字以上を除外する")
    func extractsKatakanaSpansWithinLengthBounds() {
        let twentyChars = String(repeating: "カキ", count: 10) // 20文字
        let twentyOneChars = twentyChars + "ク" // 21文字
        let context = InputContext(
            precedingText: "ア イウ シカモノドン \(twentyChars) \(twentyOneChars) グリモワール"
        )

        let entries = ContextKatakanaExtractor.extract(from: context, configuration: .enabledDefault)
        let words = entries.map(\.word)

        #expect(words == ["グリモワール", twentyChars, "シカモノドン"])
        #expect(!words.contains("ア"))
        #expect(!words.contains("イウ"))
        #expect(!words.contains(twentyOneChars))

        // 逆算ひらがな・カタカナキー・コスト調整の整合
        let longEntry = entries.first { $0.word == "シカモノドン" }
        #expect(longEntry?.katakanaReading == "シカモノドン")
        #expect(longEntry?.hiraganaReading == "しかものどん")
        #expect(longEntry?.value == -10.0)
    }

    @Test("3文字語は短語ペナルティ付きの保守的コストが設定される")
    func appliesShortEntryPenaltyToThreeCharWords() {
        let context = InputContext(precedingText: "グールとドラゴニア")
        let entries = ContextKatakanaExtractor.extract(from: context, configuration: .enabledDefault)

        let threeChar = entries.first { $0.word == "グール" }
        let fiveChar = entries.first { $0.word == "ドラゴニア" }
        #expect(threeChar?.value == -11.0)
        #expect(fiveChar?.value == -10.0)
    }

    @Test("長音記号の先頭トリム・連続長音除外・正常長音保持が正しく機能する")
    func handlesProlongedSoundMarksSafely() {
        let context = InputContext(
            precedingText: "ーフェニックス キャーーー ーーー アーッ グリモワール"
        )

        let entries = ContextKatakanaExtractor.extract(from: context, configuration: .enabledDefault)
        let words = entries.map(\.word)

        #expect(words == ["グリモワール", "フェニックス"])
        #expect(!words.contains("キャーーー"))
        #expect(!words.contains("ーーー"))
        #expect(!words.contains("アーッ"))
    }

    @Test("中黒は3文字以上の分割パートと中黒ありフル語を抽出し、連続読み生成は既定オフ")
    func handlesNakaguroCompoundTerms() {
        let context = InputContext(
            precedingText: "・アルベルト・アインシュタイン・・ボブ・キャロル・"
        )

        let defaultEntries = ContextKatakanaExtractor.extract(from: context, configuration: .enabledDefault)
        // アインシュタイン(8), アルベルト(5), アルベルト・アインシュタイン(14), キャロル(4), ボブ・キャロル(7)
        // ボブ(2文字)は単独除外
        let defaultPairs = Set(defaultEntries.map { "\($0.word)|\($0.katakanaReading)" })
        #expect(defaultPairs.contains("アルベルト|アルベルト"))
        #expect(defaultPairs.contains("アインシュタイン|アインシュタイン"))
        #expect(defaultPairs.contains("アルベルト・アインシュタイン|アルベルト・アインシュタイン"))
        #expect(defaultPairs.contains("キャロル|キャロル"))
        #expect(defaultPairs.contains("ボブ・キャロル|ボブ・キャロル"))
        #expect(!defaultPairs.contains("ボブ|ボブ"))
        #expect(!defaultPairs.contains("アルベルト・アインシュタイン|アルベルトアインシュタイン"))
        #expect(!defaultPairs.contains("ボブ・キャロル|ボブキャロル"))

        // enableNakaguroConcatenatedReading: true のときのみ中黒除去読みが追加される
        let concatConfig = DynamicKatakanaVocabularyConfiguration(
            isEnabled: true,
            enableNakaguroConcatenatedReading: true
        )
        let concatEntries = ContextKatakanaExtractor.extract(from: context, configuration: concatConfig)
        let concatPairs = Set(concatEntries.map { "\($0.word)|\($0.katakanaReading)" })
        #expect(concatPairs.contains("ボブ・キャロル|ボブキャロル"))
        #expect(concatPairs.contains("アルベルト・アインシュタイン|アルベルトアインシュタイン"))
    }

    @Test("小書き文字・ヴのバ行代替読み・NFD合成濁点のNFC正規化が正しく機能する")
    func handlesSmallKanaVuFallbackAndNFDNormalization() {
        // NFD 形式の「ガジェット」（カ + U+3099, シ + U+3099, ェ, ッ, ト）
        let nfdGadget = "カ\u{3099}シ\u{3099}ェット"
        let context = InputContext(
            precedingText: "\(nfdGadget)とヴァルキリーとヴュルツブルク"
        )

        let entries = ContextKatakanaExtractor.extract(from: context, configuration: .enabledDefault)
        let pairs = Set(entries.map { "\($0.word)|\($0.katakanaReading)|\($0.hiraganaReading)" })

        // NFD は NFC に正規化されて抽出される
        #expect(pairs.contains("ガジェット|ガジェット|がじぇっと"))
        // ヴ基本読み＋バ行代替読み（1パターンのみ）
        #expect(pairs.contains("ヴァルキリー|ヴァルキリー|ゔぁるきりー"))
        #expect(pairs.contains("ヴァルキリー|バルキリー|ばるきりー"))
        #expect(pairs.contains("ヴュルツブルク|ヴュルツブルク|ゔゅるつぶるく"))
        #expect(pairs.contains("ヴュルツブルク|ビュルツブルク|びゅるつぶるく"))

        // enableVuBaFallback: false 時は代替読みを生成しない
        let noVuFallback = ContextKatakanaExtractor.extract(
            from: context,
            configuration: DynamicKatakanaVocabularyConfiguration(isEnabled: true, enableVuBaFallback: false)
        )
        #expect(!noVuFallback.contains { $0.katakanaReading == "バルキリー" })
    }

    @Test("反復擬音・末尾促音3文字・セリフ和語ストップワード・一般UI語を除外する")
    func filtersNoiseAndStopWords() {
        let context = InputContext(
            windowTitle: "ページ システム データ メモ ファンタジア",
            precedingText: "アアア ハハハ ッテスト グハッ オマエ ワタシ ホント ヤバイ アルカディア"
        )

        let entries = ContextKatakanaExtractor.extract(from: context, configuration: .enabledDefault)
        let words = entries.map(\.word)

        #expect(words == ["アルカディア", "ファンタジア"])
    }

    @Test("ソース優先順（直前末尾優先→直後先頭優先→タイトル）と上限キャップ・履歴フォールバック制約を守る")
    func respectsSourcePriorityLimitsAndHistoryFallbackRules() {
        let context = InputContext(
            windowTitle: "タイトル語イチ タイトル語ニ",
            precedingText: "ムカシノゴ チョクゼンゴ",
            followingText: "チョクゴイチ チョクゴニ",
            isSecureField: false,
            isHistoryFallback: false
        )

        let entries = ContextKatakanaExtractor.extract(from: context, configuration: .enabledDefault)
        let words = entries.map(\.word)
        // 「タイトル語イチ」は漢字「語」で区切られるため「タイトル」(ストップワード)＋「イチ」(2文字)となり抽出されない。
        #expect(words == ["チョクゼンゴ", "ムカシノゴ", "チョクゴイチ", "チョクゴニ"])

        // カタカナのみのタイトル語でも優先順位を確認
        let pureKatakanaContext = InputContext(
            windowTitle: "タイトルカタカナ",
            precedingText: "ゼンブンカタカナ",
            followingText: "コウブンカタカナ"
        )
        let ordered = ContextKatakanaExtractor.extract(from: pureKatakanaContext, configuration: .enabledDefault)
        #expect(ordered.map(\.word) == ["ゼンブンカタカナ", "コウブンカタカナ", "タイトルカタカナ"])

        // includeWindowTitle: false 時はタイトル語を除外
        let noTitle = ContextKatakanaExtractor.extract(
            from: pureKatakanaContext,
            configuration: DynamicKatakanaVocabularyConfiguration(isEnabled: true, includeWindowTitle: false)
        )
        #expect(noTitle.map(\.word) == ["ゼンブンカタカナ", "コウブンカタカナ"])

        // isHistoryFallback == true かつ hasSessionFollowingContext == false では外部 followingText を無視
        let historyContext = InputContext(
            windowTitle: "タイトルカタカナ",
            precedingText: "リレキカタカナ",
            followingText: "ガイブミギブンミャク",
            isSecureField: false,
            isHistoryFallback: true,
            hasSessionFollowingContext: false
        )
        let historyEntries = ContextKatakanaExtractor.extract(from: historyContext, configuration: .enabledDefault)
        #expect(historyEntries.map(\.word) == ["リレキカタカナ", "タイトルカタカナ"])

        // maxExtractedEntries 上限
        let capped = ContextKatakanaExtractor.extract(
            from: pureKatakanaContext,
            configuration: DynamicKatakanaVocabularyConfiguration(isEnabled: true, maxExtractedEntries: 2)
        )
        #expect(capped.map(\.word) == ["ゼンブンカタカナ", "コウブンカタカナ"])
    }

    @Test("extractMatching は入力読みに含まれる語のみを長語優先でスコープ絞込し、不一致時は空を返す")
    func filtersToMatchingReadingScopeAndReturnsEmptyOnMiss() {
        let context = InputContext(
            precedingText: "シカモノとシカモノドンとグリモワールとフェニックス"
        )

        // 一致語なし → 空配列（静的キャッシュ非阻害）
        let missed = ContextKatakanaExtractor.extractMatching(
            from: context,
            forReading: "きょうはいいてんきですね",
            configuration: .enabledDefault
        )
        #expect(missed.isEmpty)

        // 複数一致 → 該当語のみ抽出され、長い語が先頭
        let matched = ContextKatakanaExtractor.extractMatching(
            from: context,
            forReading: "しかものどんがうごいた",
            configuration: .enabledDefault
        )
        #expect(matched.map(\.word) == ["シカモノドン", "シカモノ"])
        #expect(!matched.contains { $0.word == "グリモワール" })
        #expect(!matched.contains { $0.word == "フェニックス" })

        // バ行入力でも ヴ 語がヒットする
        let vuContext = InputContext(precedingText: "ヴァルキリーが登場した。")
        let vuMatched = ContextKatakanaExtractor.extractMatching(
            from: vuContext,
            forReading: "ばるきりーがとんだ",
            configuration: .enabledDefault
        )
        #expect(vuMatched.count == 1)
        #expect(vuMatched[0].word == "ヴァルキリー")
        #expect(vuMatched[0].katakanaReading == "バルキリー")
    }

    @Test("本番既定 DynamicKatakanaVocabularyConfiguration.default が確定パラメータと一致する")
    func verifiesDefaultConfigurationParameters() {
        let config = DynamicKatakanaVocabularyConfiguration.default
        #expect(config.isEnabled == true)
        #expect(config.minimumLength == 3)
        #expect(config.maximumLength == 20)
        #expect(config.baseEntryValue == -10.0)
        #expect(config.shortEntryValuePenalty == -1.0)
        #expect(config.includeWindowTitle == true)
        #expect(config.enableVuBaFallback == true)
        #expect(config.enableNakaguroConcatenatedReading == false)
        #expect(DynamicKatakanaVocabularyConfiguration.disabled.isEnabled == false)
    }

    @Test("InputContext.secure および disabled 設定時は抽出・スコープ絞込を完全にスキップする")
    func skipsExtractionForSecureFieldAndDisabledConfiguration() {
        let secureExplicit = InputContext(
            windowTitle: "シカモノドン",
            precedingText: "グリモワール",
            followingText: "アルカディア",
            isSecureField: true
        )
        #expect(ContextKatakanaExtractor.extract(from: .secure, configuration: .enabledDefault).isEmpty)
        #expect(ContextKatakanaExtractor.extract(from: secureExplicit, configuration: .enabledDefault).isEmpty)
        #expect(
            ContextKatakanaExtractor.extractMatching(
                from: secureExplicit,
                forReading: "しかものどん",
                configuration: .enabledDefault
            ).isEmpty
        )

        let normal = InputContext(precedingText: "シカモノドン")
        #expect(ContextKatakanaExtractor.extract(from: normal, configuration: .disabled).isEmpty)
        #expect(
            ContextKatakanaExtractor.extractMatching(
                from: normal,
                forReading: "しかものどんが",
                configuration: .disabled
            ).isEmpty
        )
    }
}
