import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary
import Testing
@testable import IMECore

@Suite("AzooKeyConverter の変換テスト")
struct AzooKeyConverterTests {
    /// テスト全体で辞書ロードを共有し、スレッドセーフ性も併せて検証する。
    private static let converter = AzooKeyConverter()

    @Test("通常のかな文を漢字混じり候補へ変換できる")
    func convertsStandardKanaSentence() {
        let reading = "きょうはいいてんき"
        let candidates = Self.converter.convert(reading: reading, context: .empty)

        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.reading == reading })

        // 元のひらがな読み以外の漢字変換候補が含まれること（例: 「今日はいい天気」等）
        let texts = candidates.map(\.text)
        #expect(texts.contains { $0 != reading && ($0.contains("今日") || $0.contains("天気")) })
        // 元の読みもフォールバック候補として選択可能であること
        #expect(texts.contains(reading))
        // 重複候補が存在しないこと
        #expect(Set(texts).count == texts.count)
    }

    @Test("かな・英字混在文で英字区間が破壊されず保持され、かな区間が変換される")
    func convertsMixedKanaAndAlphanumericWithoutDestroyingAscii() {
        let segments: [CompositionSegment] = [
            .kana("きょうは"),
            .alphanumeric("GitHub"),
            .kana("をひらく"),
        ]
        let candidates = Self.converter.convert(segments: segments, context: .empty)

        #expect(!candidates.isEmpty)
        let texts = candidates.map(\.text)

        // 全候補において英字区間 "GitHub" が大文字・小文字そのまま保持されること
        #expect(candidates.allSatisfy { $0.text.contains("GitHub") })
        // かな部分が漢字変換された候補（例: 「今日はGitHubを開く」等）が含まれること
        #expect(texts.contains { $0.contains("今日") && $0.contains("GitHub") })
        // 元の混在文字列もフォールバック候補として含まれること
        #expect(texts.contains("きょうはGitHubをひらく"))
        // 重複候補が存在しないこと
        #expect(Set(texts).count == texts.count)
    }

    @Test("複数の英字区間を含む混在文でもすべての英字区間が保持される")
    func preservesMultipleAlphanumericSegments() {
        let segments: [CompositionSegment] = [
            .kana("きょうは"),
            .alphanumeric("GitHub"),
            .kana("で"),
            .alphanumeric("Swift"),
            .kana("をかく"),
        ]
        let candidates = Self.converter.convert(segments: segments, context: .empty)

        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.text.contains("GitHub") && $0.text.contains("Swift") })
        #expect(candidates.contains { $0.text.contains("今日") && $0.text.contains("GitHub") && $0.text.contains("Swift") })
    }

    @Test("英字区間のみのセグメントはそのまま保持される")
    func keepsAlphanumericOnlySegmentAsIs() {
        let candidates = Self.converter.convert(
            segments: [.alphanumeric("GitHub")],
            context: .empty
        )

        #expect(candidates == [ConversionCandidate(text: "GitHub", reading: "GitHub")])
    }

    @Test("空セグメント列および機密入力欄コンテキストでも安全に動作する")
    func handlesEmptySegmentsAndSecureContextSafely() {
        #expect(Self.converter.convert(segments: [], context: .empty).isEmpty)
        #expect(Self.converter.convert(segments: [.kana("")], context: .empty).isEmpty)

        // 機密入力欄コンテキストを渡しても変換自体はエラーなく動作する
        let candidates = Self.converter.convert(reading: "きょうは", context: .secure)
        #expect(!candidates.isEmpty)
    }

    @Test("InputStateMachine と連携してShift一時英数を含む未確定文字列を変換・確定できる")
    func integratesWithInputStateMachineForMixedInput() {
        var sm = InputStateMachine()
        sm.typeCharacters("kyouha")
        _ = sm.handle(KeyEvent(key: .character("G"), modifiers: .shift))
        sm.typeCharacters("it")
        _ = sm.handle(KeyEvent(key: .character("H"), modifiers: .shift))
        sm.typeCharacters("ub")

        let spaceAction = sm.handle(KeyEvent(key: .space))
        guard case .handled(let effects) = spaceAction,
              case .requestConversion(let requestedSegments) = effects.first else {
            Issue.record("Space で requestConversion が発行されるべき")
            return
        }

        let candidates = Self.converter.convert(segments: requestedSegments, context: .empty)
        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.text.contains("GitHub") })

        _ = sm.applyCandidates(candidates)
        let enterAction = sm.handle(KeyEvent(key: .enter))
        guard case .handled(let commitEffects) = enterAction,
              case .commitText(let committed) = commitEffects.first else {
            Issue.record("Enter で commitText が発行されるべき")
            return
        }
        #expect(committed.contains("GitHub"))
        #expect(sm.state == .idle)
    }

    // MARK: - 部分候補除外・後半欠落防止・フォールバック

    @Test("あたらしいりふぁくたりんぐの変換で部分候補が混入せず全読み候補が返る")
    func excludesPartialCandidatesForRefactoringReading() {
        let reading = "あたらしいりふぁくたりんぐ"
        let candidates = Self.converter.convert(reading: reading, context: .empty)
        let texts = candidates.map(\.text)

        #expect(!candidates.isEmpty)
        #expect(candidates.allSatisfy { $0.reading == reading })
        #expect(texts.first == "新しいリファクタリング")

        // 先頭文節のみの部分候補が一切混入しないこと
        let forbiddenPartials = ["新しい", "新しいり", "あたらしい", "新し位", "新し医", "新らしい", "新し"]
        for partial in forbiddenPartials {
            #expect(!texts.contains(partial), "部分候補「\(partial)」が混入してはいけない（候補: \(texts)）")
        }

        // 部分候補に押し出されず全角カタカナおよび元の読みも含まれること
        #expect(texts.contains("アタラシイリファクタリング"))
        #expect(texts.contains(reading))
        #expect(Set(texts).count == texts.count)
    }

    @Test("辞書語＋カタカナ語・未知語・長文・句読点混在でも部分候補が混入しない")
    func excludesPartialCandidatesAcrossCompoundAndLongReadings() {
        let cases: [(reading: String, forbiddenPartials: [String])] = [
            ("あたらしいぷろぐらみんぐ", ["新しい", "あたらしい", "新し"]),
            ("あたらしいでぷろいめんと", ["新しい", "あたらしい", "新し"]),
            ("あたらしいぞんびーずんば", ["新しい", "あたらしい", "新し"]),
            ("あたらしいりふぁくたりんぐをじっそうしてからてすとをかく", ["新しい", "あたらしい", "新し"]),
            ("あたらしい、りふぁくたりんぐ。", ["新しい、", "新しい", "あたらしい、", "あたらしい"]),
        ]

        for item in cases {
            let candidates = Self.converter.convert(reading: item.reading, context: .empty)
            let texts = candidates.map(\.text)

            #expect(!candidates.isEmpty)
            #expect(candidates.allSatisfy { $0.reading == item.reading })
            #expect(texts.contains(item.reading))
            for partial in item.forbiddenPartials {
                #expect(!texts.contains(partial), "[\(item.reading)] 部分候補「\(partial)」が混入してはいけない（候補: \(texts)）")
            }
        }
    }

    @Test("かな・英字混在および1文字・小書き・長音・特殊変換でも整合性が保たれる")
    func preservesMixedSegmentsSingleCharsAndSpecialCandidates() {
        // かな・英字混在で後続が長めカタカナ語でも後半欠落しない
        let mixedSegments: [CompositionSegment] = [
            .kana("あたらしい"),
            .alphanumeric("GitHub"),
            .kana("りふぁくたりんぐ"),
        ]
        let mixedCandidates = Self.converter.convert(segments: mixedSegments, context: .empty)
        let mixedTexts = mixedCandidates.map(\.text)
        #expect(!mixedCandidates.isEmpty)
        #expect(mixedCandidates.allSatisfy { $0.text.contains("GitHub") })
        #expect(mixedTexts.contains { $0.contains("新しい") && $0.contains("GitHub") && $0.contains("リファクタリング") })
        #expect(!mixedTexts.contains { $0.hasSuffix("GitHubリファ") || $0.hasSuffix("GitHubり") })

        // 1文字・小書き・長音
        for single in ["あ", "ん", "っ", "ー", "ぁ"] {
            let candidates = Self.converter.convert(reading: single, context: .empty)
            #expect(!candidates.isEmpty)
            #expect(candidates.map(\.text).contains(single))
        }

        // 特殊変換候補（時刻・カンマ区切り数値）が保持される
        let timeTexts = Self.converter.convert(reading: "1230", context: .empty).map(\.text)
        #expect(timeTexts.contains("12:30"))
        #expect(!timeTexts.contains("1"))

        let numberTexts = Self.converter.convert(reading: "10000", context: .empty).map(\.text)
        #expect(numberTexts.contains("10,000"))
        #expect(!numberTexts.contains("1"))
    }

    @Test("InputStateMachine 経由で あたらしいりふぁくたりんぐ を変換・確定しても後半が欠落しない")
    func commitsFullTextViaInputStateMachineWithoutDroppingSuffix() {
        var sm = InputStateMachine()
        sm.typeCharacters("atarashiirifakutaringu")

        let spaceAction = sm.handle(KeyEvent(key: .space))
        guard case .handled(let effects) = spaceAction,
              case .requestConversion(let requestedSegments) = effects.first else {
            Issue.record("Space で requestConversion が発行されるべき")
            return
        }

        let candidates = Self.converter.convert(segments: requestedSegments, context: .empty)
        _ = sm.applyCandidates(candidates)

        let enterAction = sm.handle(KeyEvent(key: .enter))
        guard case .handled(let commitEffects) = enterAction,
              case .commitText(let committed) = commitEffects.first else {
            Issue.record("Enter で commitText が発行されるべき")
            return
        }

        #expect(committed == "新しいリファクタリング")
        #expect(sm.state == .idle)
    }

    @Test("consumesEntireInput が direct・roman2kana・composite・負値・過大値を安全かつ厳密に判定する")
    func validatesConsumesEntireInputAcrossComposingCountVariants() {
        // direct 入力（input.count == convertTarget.count == 13）
        var directText = ComposingText()
        directText.insertAtCursorPosition("あたらしいりふぁくたりんぐ", inputStyle: .direct)

        #expect(AzooKeyConverter.consumesEntireInput(.inputCount(13), for: directText))
        #expect(AzooKeyConverter.consumesEntireInput(.surfaceCount(13), for: directText))
        #expect(
            AzooKeyConverter.consumesEntireInput(
                .composite(lhs: .composite(lhs: .inputCount(0), rhs: .surfaceCount(5)), rhs: .surfaceCount(8)),
                for: directText
            )
        )
        #expect(!AzooKeyConverter.consumesEntireInput(.surfaceCount(5), for: directText))
        #expect(!AzooKeyConverter.consumesEntireInput(.inputCount(12), for: directText))
        #expect(!AzooKeyConverter.consumesEntireInput(.inputCount(14), for: directText))
        #expect(!AzooKeyConverter.consumesEntireInput(.surfaceCount(14), for: directText))
        #expect(!AzooKeyConverter.consumesEntireInput(.inputCount(-1), for: directText))
        #expect(!AzooKeyConverter.consumesEntireInput(.surfaceCount(-5), for: directText))
        #expect(!AzooKeyConverter.consumesEntireInput(.composite(lhs: .surfaceCount(13), rhs: .surfaceCount(-1)), for: directText))
        #expect(!AzooKeyConverter.consumesEntireInput(.composite(lhs: .inputCount(Int.max), rhs: .inputCount(1)), for: directText))

        // 空の ComposingText
        let emptyText = ComposingText()
        #expect(!AzooKeyConverter.consumesEntireInput(.inputCount(0), for: emptyText))
        #expect(!AzooKeyConverter.consumesEntireInput(.surfaceCount(0), for: emptyText))

        // 非 direct（roman2kana: input.count=4 "kyou", convertTarget.count=3 "きょう"）の一般経路
        var romanText = ComposingText()
        romanText.insertAtCursorPosition("kyou", inputStyle: .roman2kana)
        #expect(romanText.input.count == 4)
        #expect(romanText.convertTarget.count == 3)

        #expect(AzooKeyConverter.consumesEntireInput(.inputCount(4), for: romanText))
        #expect(AzooKeyConverter.consumesEntireInput(.surfaceCount(3), for: romanText))
        #expect(
            AzooKeyConverter.consumesEntireInput(
                .composite(lhs: .surfaceCount(2), rhs: .surfaceCount(1)),
                for: romanText
            )
        )
        #expect(!AzooKeyConverter.consumesEntireInput(.inputCount(3), for: romanText))
        #expect(!AzooKeyConverter.consumesEntireInput(.surfaceCount(2), for: romanText))
        #expect(!AzooKeyConverter.consumesEntireInput(.inputCount(5), for: romanText))
        #expect(!AzooKeyConverter.consumesEntireInput(.surfaceCount(4), for: romanText))
        #expect(!AzooKeyConverter.consumesEntireInput(.inputCount(-1), for: romanText))
        #expect(!AzooKeyConverter.consumesEntireInput(.surfaceCount(-1), for: romanText))
    }

    @Test("全読み候補が0件または部分候補のみの場合は元の読み・全角カタカナへ安全にフォールバックする")
    func fallsBackSafelyWhenEngineProducesNoFullInputCandidates() {
        let reading = "あたらしいりふぁくたりんぐ"
        var composingText = ComposingText()
        composingText.insertAtCursorPosition(reading, inputStyle: .direct)

        let partialOnly: [Candidate] = [
            Candidate(text: "新しい", value: -10, composingCount: .surfaceCount(5), lastMid: 0, data: []),
            Candidate(text: "新しいり", value: -12, composingCount: .surfaceCount(6), lastMid: 0, data: []),
            Candidate(text: "非入力候補", value: -1, composingCount: .surfaceCount(13), lastMid: 0, data: [], inputable: false),
            Candidate(text: "", value: -1, composingCount: .surfaceCount(13), lastMid: 0, data: []),
        ]

        // 部分候補・非入力候補・空候補のみでも後半が欠落せず安全フォールバックする
        let fallbackFromPartial = AzooKeyConverter.extractFullInputCandidateTexts(
            from: partialOnly,
            for: composingText,
            fallbackReading: reading,
            maxCount: 10
        )
        #expect(fallbackFromPartial == [reading, "アタラシイリファクタリング"])

        // 空配列でも同様
        let fallbackFromEmpty = AzooKeyConverter.extractFullInputCandidateTexts(
            from: [],
            for: composingText,
            fallbackReading: reading,
            maxCount: 10
        )
        #expect(fallbackFromEmpty == [reading, "アタラシイリファクタリング"])

        // maxCount == 1 でも元の読みを 1 件返す
        let fallbackSingle = AzooKeyConverter.extractFullInputCandidateTexts(
            from: partialOnly,
            for: composingText,
            fallbackReading: reading,
            maxCount: 1
        )
        #expect(fallbackSingle == [reading])

        // 既にカタカナや記号のみの読みでは重複させず元の読みのみ返す
        var katakanaText = ComposingText()
        katakanaText.insertAtCursorPosition("リファクタリング", inputStyle: .direct)
        let katakanaFallback = AzooKeyConverter.extractFullInputCandidateTexts(
            from: [],
            for: katakanaText,
            fallbackReading: "リファクタリング",
            maxCount: 10
        )
        #expect(katakanaFallback == ["リファクタリング"])

        // 全読み候補が混在する場合は部分候補のみ除外して元順位・重複排除・maxCount を維持する
        let mixed: [Candidate] = [
            Candidate(text: "新しい", value: -5, composingCount: .surfaceCount(5), lastMid: 0, data: []),
            Candidate(text: "新しいリファクタリング", value: -10, composingCount: .surfaceCount(13), lastMid: 0, data: []),
            Candidate(text: "新しいリファクタリング", value: -11, composingCount: .inputCount(13), lastMid: 0, data: []),
            Candidate(text: "アタラシイリファクタリング", value: -14, composingCount: .inputCount(13), lastMid: 0, data: []),
        ]
        let filtered = AzooKeyConverter.extractFullInputCandidateTexts(
            from: mixed,
            for: composingText,
            fallbackReading: reading,
            maxCount: 10
        )
        #expect(filtered == ["新しいリファクタリング", "アタラシイリファクタリング"])
    }

    // MARK: - 周囲テキスト由来カタカナ語の動的辞書注入

    @Test("動的辞書注入により助詞衝突する未知カタカナ造語が単一文節先頭として正しく変換・分割される")
    func injectsDynamicKatakanaAndFixesClauseBoundaryCollapse() {
        let reading = "しかものどんがはしった"
        let contextWithCoinage = InputContext(
            precedingText: "森の奥にシカモノドンが現れた。"
        )

        let disabledConverter = AzooKeyConverter(
            preloadDictionary: true,
            dynamicKatakanaConfiguration: .disabled
        )
        let enabledConverter = AzooKeyConverter(
            preloadDictionary: true,
            dynamicKatakanaConfiguration: .enabledDefault
        )

        let withoutInjection = disabledConverter.convertWithClauses(
            segments: [.kana(reading)],
            context: contextWithCoinage
        )
        let withInjection = enabledConverter.convertWithClauses(
            segments: [.kana(reading)],
            context: contextWithCoinage
        )

        let joinedWithout = withoutInjection.clauses.map(\.surface).joined()
        let joinedWith = withInjection.clauses.map(\.surface).joined()

        #expect(joinedWithout != joinedWith)
        #expect(joinedWith.hasPrefix("シカモノドンが"))
        #expect(withInjection.clauses.first?.surface == "シカモノドンが")
        #expect(withInjection.clauses.first?.reading == "しかものどんが")
        // 読み連結不変条件
        #expect(withInjection.clauses.map(\.reading).joined() == reading)
    }

    @Test("動的辞書注入はリクエスト終了時に即座にクリアされ、別文書・文脈なし・機密入力欄・軽量辞書参照へ残留しない")
    func clearsDynamicKatakanaAfterConversionWithoutLeakingAcrossDocumentsOrSecureFields() {
        let reading = "しかものどんがはしった"
        let docAContext = InputContext(precedingText: "森の奥にシカモノドンが現れた。")
        let docBContext = InputContext(precedingText: "別の会議資料でスケジュールを確認した。")

        let converter = AzooKeyConverter(
            preloadDictionary: true,
            dynamicKatakanaConfiguration: .enabledDefault
        )
        let plainConverter = AzooKeyConverter(
            preloadDictionary: true,
            dynamicKatakanaConfiguration: .disabled
        )

        let baselineEmpty = plainConverter.convert(reading: reading, context: .empty).first?.text
        let baselineSecure = plainConverter.convert(reading: reading, context: .secure).first?.text
        let baselineLookup = plainConverter.lookupDictionaryCandidates(reading: "しかものどん", maxCount: 10).map(\.text)

        // 1. 文書 A で動的辞書注入を発火させる
        let docAResult = converter.convert(reading: reading, context: docAContext).first?.text
        #expect(docAResult?.hasPrefix("シカモノドンが") == true)

        // 2. 直後に文脈なしへ遷移しても前文書の語が一切残留しない
        let afterEmpty = converter.convert(reading: reading, context: .empty).first?.text
        #expect(afterEmpty == baselineEmpty)
        #expect(afterEmpty?.contains("シカモノドン") == false)

        // 3. 再度文書 A で発火させた直後に別文書 B へ遷移しても残留しない
        _ = converter.convert(reading: reading, context: docAContext)
        let docBResult = converter.convert(reading: reading, context: docBContext).first?.text
        #expect(docBResult == baselineEmpty)
        #expect(docBResult?.contains("シカモノドン") == false)

        // 4. 再度文書 A で発火させた直後に InputContext.secure で変換しても完全バイパス・非残留
        _ = converter.convert(reading: reading, context: docAContext)
        let secureResult = converter.convert(reading: reading, context: .secure).first?.text
        #expect(secureResult == baselineSecure)
        #expect(secureResult?.contains("シカモノドン") == false)

        // 5. lookupDictionaryCandidates（文脈なしの軽量辞書参照）にも一切影響しない
        let lookupAfter = converter.lookupDictionaryCandidates(reading: "しかものどん", maxCount: 10).map(\.text)
        #expect(lookupAfter == baselineLookup)
        #expect(lookupAfter.first != "シカモノドン")
        let clauseLookupAfter = converter.lookupDictionaryCandidates(reading: reading, maxCount: 10).map(\.text)
        #expect(!clauseLookupAfter.contains { $0.hasPrefix("シカモノドンが") })
    }

    // MARK: - 単文節再変換（reconvertClause）および単文節初回変換の軽量辞書候補補完

    @Test("mergeSupplementaryCandidates はプライマリ 1 位・順序を維持しつつ補助候補を重複排除して補完する")
    func mergesSupplementaryDictionaryCandidatesPreservingPrimaryOrder() {
        let reading = "しょうかい"
        let primary = [
            ConversionCandidate(text: "紹介", reading: reading),
            ConversionCandidate(text: "ショウカイ", reading: reading),
            ConversionCandidate(text: "しょうかい", reading: reading),
        ]
        let supplementary = [
            ConversionCandidate(text: "紹介", reading: reading),
            ConversionCandidate(text: "照会", reading: reading),
            ConversionCandidate(text: "商会", reading: reading),
            ConversionCandidate(text: "詳解", reading: reading),
            ConversionCandidate(text: "しょうかい", reading: reading),
        ]

        let merged = AzooKeyConverter.mergeSupplementaryCandidates(
            primary: primary,
            supplementary: supplementary,
            reading: reading,
            maxCount: 10
        )
        let texts = merged.map(\.text)
        #expect(texts == ["紹介", "ショウカイ", "しょうかい", "照会", "商会", "詳解"])
        #expect(Set(texts).count == texts.count)
        #expect(merged.allSatisfy { $0.reading == reading })

        // maxCount 上限に達しても元の読みフォールバックが選択可能に保たれること
        let limited = AzooKeyConverter.mergeSupplementaryCandidates(
            primary: [ConversionCandidate(text: "紹介", reading: reading)],
            supplementary: [
                ConversionCandidate(text: "照会", reading: reading),
                ConversionCandidate(text: "商会", reading: reading),
                ConversionCandidate(text: "詳解", reading: reading),
            ],
            reading: reading,
            maxCount: 3
        )
        #expect(limited.map(\.text) == ["紹介", "照会", "商会", "しょうかい"])
    }

    @Test("reconvertClause は通常時・機密入力欄（InputContext.secure）・空読みで安全に動作する")
    func reconvertClauseWorksSafelyInNormalAndSecureContexts() {
        #expect(Self.converter.reconvertClause(reading: "", context: .empty).isEmpty)

        let reading = "しょうかい"
        let normal = Self.converter.reconvertClause(reading: reading, context: .empty)
        let secure = Self.converter.reconvertClause(reading: reading, context: .secure)
        let plain = Self.converter.convert(reading: reading, context: .empty)

        #expect(normal.count >= 4)
        #expect(normal.allSatisfy { $0.reading == reading })
        #expect(normal.map(\.text).contains(reading))
        #expect(Set(normal.map(\.text)).count == normal.count)
        #expect(secure == plain)
    }

    @Test("ContextRerankingConverter は reconvertClause をベースへ委譲し、単文節初回変換のみ Zenzai 時に辞書補完する")
    func contextRerankingConverterDelegatesReconvertAndSupplementsSingleClauseOnlyWhenZenzaiUsed() {
        final class SpySegmentedConverter: SegmentedCandidateProvidingConverter, ClauseDictionaryLookup, @unchecked Sendable {
            private let lock = NSLock()
            private var reconvertCallsStorage = 0
            private var lookupCallsStorage = 0
            let usedZenzai: Bool
            let clausesPerCandidate: [ConversionClause]

            init(usedZenzai: Bool, clausesPerCandidate: [ConversionClause]) {
                self.usedZenzai = usedZenzai
                self.clausesPerCandidate = clausesPerCandidate
            }

            var candidateLimit: Int { 10 }

            var reconvertCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return reconvertCallsStorage
            }

            var lookupCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return lookupCallsStorage
            }

            func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
                let reading = segments.joinedText
                return [ConversionCandidate(text: "紹介", reading: reading)]
            }

            func convertWithClauses(segments: [CompositionSegment], context: InputContext) -> InitialConversionResult {
                let output = convertWithSegmentedCandidatesOutput(segments: segments, context: context)
                return InitialConversionResult(
                    clauses: output.candidates.first?.clauses ?? [],
                    fullCandidates: output.candidates.map(\.candidate)
                )
            }

            func reconvertClause(reading: String, context: InputContext) -> [ConversionCandidate] {
                lock.lock()
                reconvertCallsStorage += 1
                lock.unlock()
                return [
                    ConversionCandidate(text: "紹介", reading: reading),
                    ConversionCandidate(text: "ショウカイ", reading: reading),
                    ConversionCandidate(text: "照会", reading: reading),
                    ConversionCandidate(text: "しょうかい", reading: reading),
                ]
            }

            func convertWithSegmentedCandidatesOutput(
                segments: [CompositionSegment],
                context: InputContext
            ) -> SegmentedConversionOutput {
                let reading = segments.joinedText
                let primaryText = clausesPerCandidate.map(\.originalSurface).joined()
                let candidates = [
                    SegmentedCandidate(
                        candidate: ConversionCandidate(text: primaryText, reading: reading),
                        clauses: clausesPerCandidate
                    ),
                    SegmentedCandidate(
                        candidate: ConversionCandidate(text: reading, reading: reading),
                        clauses: [ConversionClause(reading: reading, originalSurface: reading, kind: .kana)]
                    ),
                ]
                return SegmentedConversionOutput(candidates: candidates, usedZenzai: usedZenzai)
            }

            func lookupDictionaryCandidates(reading: String, maxCount: Int) -> [ConversionCandidate] {
                lock.lock()
                lookupCallsStorage += 1
                lock.unlock()
                return [
                    ConversionCandidate(text: "紹介", reading: reading),
                    ConversionCandidate(text: "照会", reading: reading),
                    ConversionCandidate(text: "商会", reading: reading),
                    ConversionCandidate(text: reading, reading: reading),
                ]
            }
        }

        // 1. reconvertClause は base.convert ではなく base.reconvertClause を呼び出す
        let singleSpy = SpySegmentedConverter(
            usedZenzai: true,
            clausesPerCandidate: [
                ConversionClause(reading: "しょうかい", originalSurface: "紹介", kind: .kana),
            ]
        )
        let singleReranker = ContextRerankingConverter(base: singleSpy)
        let reconverted = singleReranker.reconvertClause(reading: "しょうかい", context: .empty)
        #expect(singleSpy.reconvertCalls == 1)
        #expect(reconverted.map(\.text) == ["紹介", "ショウカイ", "照会", "しょうかい"])

        // 2. 単文節初回変換（usedZenzai == true）では 1 位を維持したまま軽量辞書候補が補完される
        let singleInitial = singleReranker.convertWithClauses(segments: [.kana("しょうかい")], context: .empty)
        #expect(singleSpy.lookupCalls == 1)
        #expect(singleInitial.clauses.count == 1)
        #expect(singleInitial.clauses[0].candidatesState == .loaded)
        #expect(singleInitial.clauses[0].originalSurface == "紹介")
        #expect(singleInitial.clauses[0].candidates.first?.text == "紹介")
        #expect(singleInitial.clauses[0].candidates.map(\.text).contains("照会"))
        #expect(singleInitial.clauses[0].candidates.map(\.text).contains("商会"))
        #expect(Set(singleInitial.clauses[0].candidates.map(\.text)).count == singleInitial.clauses[0].candidates.count)

        // 3. 複文節初回変換（usedZenzai == true）では追加辞書ルックアップを一切行わない
        let multiSpy = SpySegmentedConverter(
            usedZenzai: true,
            clausesPerCandidate: [
                ConversionClause(reading: "きょうは", originalSurface: "今日は", kind: .kana),
                ConversionClause(reading: "いいてんき", originalSurface: "いい天気", kind: .kana),
            ]
        )
        let multiReranker = ContextRerankingConverter(base: multiSpy)
        let multiInitial = multiReranker.convertWithClauses(segments: [.kana("きょうはいいてんき")], context: .empty)
        #expect(multiSpy.lookupCalls == 0)
        #expect(multiInitial.clauses.count == 2)
        #expect(multiInitial.clauses.allSatisfy { $0.candidatesState == .initialOnly })

        // 4. Zenzai OFF の単文節初回変換では不要な追加辞書ルックアップを行わない
        let plainSingleSpy = SpySegmentedConverter(
            usedZenzai: false,
            clausesPerCandidate: [
                ConversionClause(reading: "しょうかい", originalSurface: "紹介", kind: .kana),
            ]
        )
        let plainSingleReranker = ContextRerankingConverter(base: plainSingleSpy)
        _ = plainSingleReranker.convertWithClauses(segments: [.kana("しょうかい")], context: .empty)
        #expect(plainSingleSpy.lookupCalls == 0)
    }

    // MARK: - 単体全角括弧の半角括弧候補補完

    @Test("読みが単体の全角括弧（（）｛｝）と完全一致する場合に半角括弧候補が重複なく補完され文節不変条件を保つ")
    func supplementsHalfWidthBracketForStandaloneFullWidthBracketReadings() {
        let bracketPairs: [(reading: String, halfWidth: String)] = [
            ("（", "("),
            ("）", ")"),
            ("｛", "{"),
            ("｝", "}"),
        ]

        for pair in bracketPairs {
            // 1. convert
            let converted = Self.converter.convert(reading: pair.reading, context: .empty)
            let convertedTexts = converted.map(\.text)
            #expect(convertedTexts.contains(pair.reading))
            #expect(convertedTexts.contains(pair.halfWidth))
            #expect(Set(convertedTexts).count == convertedTexts.count)
            #expect(converted.allSatisfy { $0.reading == pair.reading })

            // 2. convertWithClauses（文節不変条件・単文節候補リスト整合）
            let initial = Self.converter.convertWithClauses(segments: [.kana(pair.reading)], context: .empty)
            #expect(initial.clauses.count == 1)
            #expect(initial.clauses.map(\.reading).joined() == pair.reading)
            let clauseTexts = initial.clauses[0].candidates.map(\.text)
            #expect(clauseTexts.contains(pair.reading))
            #expect(clauseTexts.contains(pair.halfWidth))
            #expect(Set(clauseTexts).count == clauseTexts.count)
            #expect(initial.fullCandidates.map(\.text).contains(pair.halfWidth))

            // 3. reconvertClause および InputContext.secure
            let reconverted = Self.converter.reconvertClause(reading: pair.reading, context: .empty)
            #expect(reconverted.map(\.text).contains(pair.halfWidth))
            #expect(Set(reconverted.map(\.text)).count == reconverted.count)

            let secureResult = Self.converter.convertWithClauses(segments: [.kana(pair.reading)], context: .secure)
            #expect(secureResult.clauses.count == 1)
            #expect(secureResult.clauses.map(\.reading).joined() == pair.reading)
            #expect(secureResult.clauses[0].candidates.map(\.text).contains(pair.halfWidth))
        }
    }

    @Test("単体括弧補完ヘルパーは既存重複を避け、非単体・他記号には発火せず、上限到達時も半角括弧を落とさない")
    func standaloneBracketSupplementHelpersRespectDeduplicationAndBoundaries() {
        // 既に半角括弧が含まれていれば重複追加しない
        let alreadyPresent = [
            ConversionCandidate(text: "（", reading: "（"),
            ConversionCandidate(text: "(", reading: "（"),
        ]
        #expect(
            AzooKeyConverter.supplementStandaloneBracketCandidates(in: alreadyPresent, reading: "（")
                == alreadyPresent
        )

        // 未含有時は 1 位を保ったまま末尾に補完する
        let missing = [
            ConversionCandidate(text: "（", reading: "（"),
            ConversionCandidate(text: "【", reading: "（"),
        ]
        let supplemented = AzooKeyConverter.supplementStandaloneBracketCandidates(in: missing, reading: "（")
        #expect(supplemented.map(\.text) == ["（", "【", "("])

        // 非単体（「（あ）」「（（」等）や対象外記号（「「」「！」）では補完しない
        for nonTarget in ["（あ）", "（（", "あ（", "「", "！"] {
            let base = [ConversionCandidate(text: nonTarget, reading: nonTarget)]
            #expect(
                AzooKeyConverter.supplementStandaloneBracketCandidates(in: base, reading: nonTarget) == base
            )
        }

        // mergeSupplementaryCandidates でも maxCount 上限到達時に半角括弧が欠落しない
        let merged = AzooKeyConverter.mergeSupplementaryCandidates(
            primary: [
                ConversionCandidate(text: "（", reading: "（"),
                ConversionCandidate(text: "【", reading: "（"),
            ],
            supplementary: [
                ConversionCandidate(text: "〔", reading: "（"),
            ],
            reading: "（",
            maxCount: 2
        )
        #expect(merged.map(\.text) == ["（", "【", "("])
        #expect(Set(merged.map(\.text)).count == merged.count)
    }
}
