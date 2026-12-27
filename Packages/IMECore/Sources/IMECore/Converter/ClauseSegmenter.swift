import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// `AzooKeyKanaKanjiConverter` の変換候補（`Candidate`）から文節列（`[ConversionClause]`）を抽出する純粋ロジック。
/// - Stage 1（境界またぎ連語 `mid == 17` の安全なサブトークン展開）→ Stage 2（トークン列の文節境界判定）
///   の純粋 Swift・$O(M)$ 2 段階パイプラインで日本語文法に則った文節区切りを行う。
/// - 読み長ズレ・テンプレート展開ズレ・範囲外品詞 ID などの異常系ではクラッシュせず安全に単一文節へフォールバックする。
public enum ClauseSegmenter {
    /// `Candidate` と元の入力読みから文節配列を構築する。
    public static func segment(
        candidate: Candidate,
        inputReading: String,
        fullCandidates: [ConversionCandidate] = []
    ) -> [ConversionClause] {
        segment(
            data: candidate.data,
            candidateText: candidate.text,
            inputReading: inputReading,
            fullCandidates: fullCandidates
        )
    }

    /// 形態素列と表記・入力読みから文節配列を構築する（単体テストから異常系も含めて直接検証可能）。
    internal static func segment(
        data: [DicdataElement],
        candidateText: String,
        inputReading: String,
        fullCandidates: [ConversionCandidate] = []
    ) -> [ConversionClause] {
        guard !inputReading.isEmpty else {
            return []
        }

        let fallbackSurface = candidateText.isEmpty ? inputReading : candidateText

        // 1. 基本的な健全性・整合性チェック（失敗時は安全に単一文節フォールバック）
        guard !data.isEmpty else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        let validCIDRange = DicdataStore.wordTypes.indices
        guard data.allSatisfy({ validCIDRange.contains($0.lcid) && validCIDRange.contains($0.rcid) }) else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        // テンプレート展開等で `candidate.text` と `data` の表記連結がズレている場合は単一文節へフォールバックする。
        let joinedWord = data.map(\.word).joined()
        guard joinedWord == candidateText else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        let totalRubyCount = data.reduce(0) { $0 + $1.ruby.count }
        guard totalRubyCount == inputReading.count else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        // 2. Stage 1：境界またぎ連語（mid == 17）の安全なサブトークン展開
        let subTokens = expandSubTokens(from: data)
        guard !subTokens.isEmpty else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        // 3. Stage 2：トークン列の文節境界判定（B0〜B3）
        var clauses: [ConversionClause] = []
        var readingCursor = inputReading.startIndex
        var clauseStart = 0
        var currentClauseRubyLen = subTokens[0].ruby.count

        for index in 1..<subTokens.count {
            let prev = subTokens[index - 1]
            let next = subTokens[index]
            let shouldCut = shouldCutBoundary(
                prev: prev,
                next: next,
                nextIndex: index,
                tokens: subTokens,
                currentClauseRubyLen: currentClauseRubyLen
            )
            if shouldCut {
                guard let clause = buildClause(
                    tokens: subTokens[clauseStart..<index],
                    inputReading: inputReading,
                    readingCursor: &readingCursor
                ) else {
                    return [makeFallbackSingleClause(
                        reading: inputReading,
                        surface: fallbackSurface,
                        fullCandidates: fullCandidates
                    )]
                }
                clauses.append(clause)
                clauseStart = index
                currentClauseRubyLen = next.ruby.count
            } else {
                currentClauseRubyLen += next.ruby.count
            }
        }

        guard let finalClause = buildClause(
            tokens: subTokens[clauseStart..<subTokens.count],
            inputReading: inputReading,
            readingCursor: &readingCursor
        ) else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }
        clauses.append(finalClause)

        guard readingCursor == inputReading.endIndex, !clauses.isEmpty else {
            return [makeFallbackSingleClause(
                reading: inputReading,
                surface: fallbackSurface,
                fullCandidates: fullCandidates
            )]
        }

        // 単一文節の場合は、初回変換で取得済みの全文候補をそのままロード済み候補として引き継ぐ。
        if clauses.count == 1, !fullCandidates.isEmpty {
            clauses[0] = makeFallbackSingleClause(
                reading: inputReading,
                surface: clauses[0].originalSurface,
                fullCandidates: fullCandidates
            )
        }

        return clauses
    }

    /// 異常系または単一文節時の安全な単一文節モデルを構築する。
    internal static func makeFallbackSingleClause(
        reading: String,
        surface: String,
        fullCandidates: [ConversionCandidate]
    ) -> ConversionClause {
        let effectiveSurface = surface.isEmpty ? reading : surface
        if fullCandidates.isEmpty {
            return ConversionClause(
                reading: reading,
                originalSurface: effectiveSurface,
                kind: .kana,
                candidates: [ConversionCandidate(text: effectiveSurface, reading: reading)],
                selectedIndex: 0,
                candidatesState: .initialOnly
            )
        }

        var ordered: [ConversionCandidate] = []
        var seen = Set<String>()
        if seen.insert(effectiveSurface).inserted {
            ordered.append(ConversionCandidate(text: effectiveSurface, reading: reading))
        }
        for candidate in fullCandidates where !candidate.text.isEmpty {
            if seen.insert(candidate.text).inserted {
                ordered.append(ConversionCandidate(text: candidate.text, reading: reading))
            }
        }
        return ConversionClause(
            reading: reading,
            originalSurface: effectiveSurface,
            kind: .kana,
            candidates: ordered,
            selectedIndex: 0,
            candidatesState: .loaded
        )
    }

    // MARK: - 内部トークン表現

    private struct SubToken {
        let word: String
        let ruby: String
        let lcid: Int
        let rcid: Int
        let wordTypeL: UInt8
        let wordTypeR: UInt8
        let forceCutBefore: Bool

        static func unexpanded(from element: DicdataElement) -> SubToken {
            SubToken(
                word: element.word,
                ruby: element.ruby,
                lcid: element.lcid,
                rcid: element.rcid,
                wordTypeL: DicdataStore.wordTypes[element.lcid],
                wordTypeR: DicdataStore.wordTypes[element.rcid],
                forceCutBefore: false
            )
        }
    }

    private struct SurfaceRubyPair {
        let surface: String
        let katakanaRuby: String
    }

    private struct JoshiRule {
        let base: SurfaceRubyPair
        let stacks: [SurfaceRubyPair]
    }

    // MARK: - Stage 1：境界またぎ連語（mid == 17）の安全なサブトークン展開

    private static let collocationMID = 17
    private static let connectiveTeCID = 307
    private static let connectiveDeCID = 308
    private static let adnominalNaCID = 454
    private static let verbCIDRange = 561...867
    private static let sahenNounCID = 1283
    private static let nonIndependentVerbCIDRange = 895...1280
    private static let auxiliaryVerbCIDRange = 369...554
    private static let suffixVerbCIDRange = 868...894
    private static let compoundJoshiCIDRange = 173...253
    private static let formalNounCIDs: Set<Int> = [1310, 1312]

    private static func expandSubTokens(from data: [DicdataElement]) -> [SubToken] {
        var result: [SubToken] = []
        result.reserveCapacity(data.count * 2)

        for index in data.indices {
            let element = data[index]
            let previousElement = index > 0 ? data[index - 1] : nil

            // 過細分化防止ガード：mid != 17 の単一要素（複合名詞・固有名詞等）は展開しない。
            guard element.mid == collocationMID else {
                result.append(.unexpanded(from: element))
                continue
            }

            if let expanded = expandCollocationElement(element, previousElement: previousElement) {
                result.append(contentsOf: validatedExpansion(original: element, expanded: expanded))
            } else {
                result.append(.unexpanded(from: element))
            }
        }

        return result
    }

    private static func expandCollocationElement(
        _ element: DicdataElement,
        previousElement: DicdataElement?
    ) -> [SubToken]? {
        let hasPrevAndNotComma = previousElement.map { !$0.word.hasSuffix("、") } ?? false

        // S1：助詞先頭連語の分離（文頭・読点直後は抑止して B2 を優先）
        if CIDData.isJoshi(cid: element.lcid), hasPrevAndNotComma {
            return expandJoshiLeading(element)
        }

        // S2：連体助動詞「な」先頭連語の分離（文頭・読点直後は抑止）
        if element.lcid == adnominalNaCID, hasPrevAndNotComma {
            return expandAdnominalNaLeading(element)
        }

        // S3：形式名詞＋助詞＋自立語連語の分離
        if formalNounCIDs.contains(element.lcid) {
            return expandFormalNounLeading(element)
        }

        // S4：1 要素融合の「動詞＋て/で＋補助動詞」の分離
        if (verbCIDRange.contains(element.lcid) || element.lcid == sahenNounCID),
           DicdataStore.wordTypes[element.rcid] == 2 {
            return expandVerbTeAuxiliary(
                word: element.word,
                ruby: element.ruby,
                lcid: element.lcid,
                rcid: element.rcid,
                wordTypeL: DicdataStore.wordTypes[element.lcid],
                forceCutBeforeFirst: false
            )
        }

        return nil
    }

    /// 展開前後の `word` 連結とカタカナ正規化 `ruby` 連結・文字数が 100% 一致するときのみ展開を採用する。
    private static func validatedExpansion(
        original: DicdataElement,
        expanded: [SubToken]
    ) -> [SubToken] {
        guard expanded.count >= 2,
              expanded.allSatisfy({ !$0.word.isEmpty && !$0.ruby.isEmpty }) else {
            return [.unexpanded(from: original)]
        }

        let joinedWord = expanded.map(\.word).joined()
        guard joinedWord == original.word else {
            return [.unexpanded(from: original)]
        }

        let totalRubyCount = expanded.reduce(0) { $0 + $1.ruby.count }
        guard totalRubyCount == original.ruby.count else {
            return [.unexpanded(from: original)]
        }

        let joinedRubyKatakana = CharacterTransformer.toFullWidthKatakana(expanded.map(\.ruby).joined())
        let originalRubyKatakana = CharacterTransformer.toFullWidthKatakana(original.ruby)
        guard joinedRubyKatakana == originalRubyKatakana else {
            return [.unexpanded(from: original)]
        }

        return expanded
    }

    // MARK: S1（助詞先頭連語の分離）

    private static func expandJoshiLeading(_ element: DicdataElement) -> [SubToken]? {
        let word = element.word
        let rubyKatakana = CharacterTransformer.toFullWidthKatakana(element.ruby)

        // S1 特殊規則：接続助詞 て/で（307/308）は許可補助動詞・補助形容詞（読み長 >= 3）のみ分離
        if element.lcid == connectiveTeCID || element.lcid == connectiveDeCID {
            return expandConnectiveTeDe(element, word: word, rubyKatakana: rubyKatakana)
        }

        // 複合機能語・複合助詞ブロックリストに該当する全体語は分割しない
        if isBlockedCompoundFunctionWord(word) {
            return nil
        }

        guard let rule = joshiRule(for: element.lcid) else {
            return nil
        }

        guard let prefix = matchJoshiPrefix(
            rule: rule,
            word: word,
            rubyKatakana: rubyKatakana,
            rcid: element.rcid
        ) else {
            return nil
        }

        let remWord = String(word.dropFirst(prefix.surface.count))
        let remRuby = String(rubyKatakana.dropFirst(prefix.katakanaRuby.count))
        guard !remWord.isEmpty, !remRuby.isEmpty else {
            return nil
        }

        let rightWordType = DicdataStore.wordTypes[element.rcid]

        // 助詞＋機能語単体終端（のことを、のうち 等）や純機能語残余は分割しない
        if isFunctionWordOnlyRemainder(remWord, remRuby: remRuby, rightWordType: rightWordType) {
            return nil
        }

        let leftToken = SubToken(
            word: prefix.surface,
            ruby: prefix.katakanaRuby,
            lcid: element.lcid,
            rcid: element.lcid,
            wordTypeL: 2,
            wordTypeR: 2,
            forceCutBefore: false
        )

        // rcid が前置（wordType == 0、例：は非, の大, はご）なら残余の wordTypeL/R を 0 に保ち後続内容語と結合させる
        let remWordTypeL: UInt8 = (rightWordType == 0) ? 0 : 1
        let remWordTypeR: UInt8 = rightWordType

        // S1 → S4 の 1 段連鎖適用（例：となってしまいました → と | なって | しまいました）
        if rightWordType == 2,
           let chained = expandVerbTeAuxiliary(
               word: remWord,
               ruby: remRuby,
               lcid: element.rcid,
               rcid: element.rcid,
               wordTypeL: remWordTypeL,
               forceCutBeforeFirst: true
           ) {
            return [leftToken] + chained
        }

        let rightToken = SubToken(
            word: remWord,
            ruby: remRuby,
            lcid: element.rcid,
            rcid: element.rcid,
            wordTypeL: remWordTypeL,
            wordTypeR: remWordTypeR,
            forceCutBefore: true
        )
        return [leftToken, rightToken]
    }

    private static func expandConnectiveTeDe(
        _ element: DicdataElement,
        word: String,
        rubyKatakana: String
    ) -> [SubToken]? {
        let prefix: SurfaceRubyPair = (element.lcid == connectiveTeCID)
            ? SurfaceRubyPair(surface: "て", katakanaRuby: "テ")
            : SurfaceRubyPair(surface: "で", katakanaRuby: "デ")

        guard word.hasPrefix(prefix.surface), rubyKatakana.hasPrefix(prefix.katakanaRuby) else {
            return nil
        }

        let remWord = String(word.dropFirst(prefix.surface.count))
        let remRuby = String(rubyKatakana.dropFirst(prefix.katakanaRuby.count))

        guard rubyLengthExcludingPunctuation(remRuby) >= 3,
              matchesAllowedAuxiliaryPrefix(word: remWord, rubyKatakana: remRuby) else {
            return nil
        }

        let rightWordType = DicdataStore.wordTypes[element.rcid]
        let leftToken = SubToken(
            word: prefix.surface,
            ruby: prefix.katakanaRuby,
            lcid: element.lcid,
            rcid: element.lcid,
            wordTypeL: 2,
            wordTypeR: 2,
            forceCutBefore: false
        )
        let rightToken = SubToken(
            word: remWord,
            ruby: remRuby,
            lcid: element.rcid,
            rcid: element.rcid,
            wordTypeL: (rightWordType == 0) ? 0 : 1,
            wordTypeR: rightWordType,
            forceCutBefore: true
        )
        return [leftToken, rightToken]
    }

    /// 助詞プレフィックス（スタック助詞優先、ただし後続動詞の語頭かな誤吸収を防ぐガード付き）を一致させる。
    private static func matchJoshiPrefix(
        rule: JoshiRule,
        word: String,
        rubyKatakana: String,
        rcid: Int
    ) -> SurfaceRubyPair? {
        for stack in rule.stacks {
            guard word.hasPrefix(stack.surface), rubyKatakana.hasPrefix(stack.katakanaRuby) else {
                continue
            }
            let remWord = String(word.dropFirst(stack.surface.count))
            let remRuby = String(rubyKatakana.dropFirst(stack.katakanaRuby.count))

            // スタック助詞そのもので終端する場合は、基本助詞と 2 文字目助詞に割らず分割抑止する。
            if remWord.isEmpty || remRuby.isEmpty {
                return nil
            }

            if canSafelyAcceptStackedJoshi(
                stackSurface: stack.surface,
                remWord: remWord,
                remRuby: remRuby,
                rcid: rcid
            ) {
                return stack
            }
        }

        if word.hasPrefix(rule.base.surface), rubyKatakana.hasPrefix(rule.base.katakanaRuby) {
            return rule.base
        }
        return nil
    }

    /// スタック助詞（では/でも/には/にも/とも/とは/との 等）の 2 文字目が後続動詞・語の語頭かなを誤吸収していないかを検証する。
    private static func canSafelyAcceptStackedJoshi(
        stackSurface: String,
        remWord: String,
        remRuby: String,
        rcid: Int
    ) -> Bool {
        guard let firstChar = remWord.first else {
            return false
        }

        // 後続が漢字・カタカナ・英数字などの非ひらがな開始であれば、助詞 2 文字目が後続語頭かなである誤吸収は起きない。
        if !isHiragana(firstChar) {
            return true
        }

        // 前置接頭辞（例：へのご, にはお）で rcid が前置（wordType == 0）の場合は許容する。
        if DicdataStore.wordTypes[rcid] == 0,
           (remWord == "お" || remWord == "ご" || remWord.hasPrefix("この") || remWord.hasPrefix("その")
               || remWord.hasPrefix("あの") || remWord.hasPrefix("どの")) {
            return true
        }

        // ひらがな開始残余は、スタック助詞直後に自然に接続する既知の自立語・指示詞・副詞開始に限定する。
        // これにより「ではじまる（で|はじまる）」「からもらった（から|もらった）」「でもう（で|もう）」
        // 「でもっと（で|もっと）」「とのべる（と|のべる）」「でもつ（で|もつ）」等の誤吸収を防ぐ。
        if stackSurface == "には", remWord.hasPrefix("いる") || remWord.hasPrefix("いっ") {
            // 「にはいる（に入る）」の誤吸収を抑止する。
            return false
        }

        return safeHiraganaAfterStackedJoshiPrefixes.contains { remWord.hasPrefix($0) }
    }

    // MARK: S2（連体助動詞「な」先頭連語の分離）

    private static func expandAdnominalNaLeading(_ element: DicdataElement) -> [SubToken]? {
        let word = element.word
        let rubyKatakana = CharacterTransformer.toFullWidthKatakana(element.ruby)
        guard word.hasPrefix("な"), rubyKatakana.hasPrefix("ナ") else {
            return nil
        }

        let remWord = String(word.dropFirst())
        let remRuby = String(rubyKatakana.dropFirst())
        guard !remWord.isEmpty, !remRuby.isEmpty else {
            return nil
        }

        // 「なのです」「なんですよ」「なのが」「なだけ」「なもん」等の機能語連続は分割しない。
        if blockedAdnominalNaRemainderPrefixes.contains(where: { remWord.hasPrefix($0) }) {
            return nil
        }

        let rightWordType = DicdataStore.wordTypes[element.rcid]
        if isFunctionWordOnlyRemainder(remWord, remRuby: remRuby, rightWordType: rightWordType) {
            return nil
        }

        let leftToken = SubToken(
            word: "な",
            ruby: "ナ",
            lcid: element.lcid,
            rcid: element.lcid,
            wordTypeL: 2,
            wordTypeR: 2,
            forceCutBefore: false
        )
        let rightToken = SubToken(
            word: remWord,
            ruby: remRuby,
            lcid: element.rcid,
            rcid: element.rcid,
            wordTypeL: (rightWordType == 0) ? 0 : 1,
            wordTypeR: rightWordType,
            forceCutBefore: true
        )
        return [leftToken, rightToken]
    }

    // MARK: S3（形式名詞＋助詞＋自立語連語の分離）

    private static func expandFormalNounLeading(_ element: DicdataElement) -> [SubToken]? {
        let word = element.word
        let rubyKatakana = CharacterTransformer.toFullWidthKatakana(element.ruby)

        // 複合助詞で終端する連語（例：ことによって, ことにより, ことについて）は分割しない。
        if compoundJoshiCIDRange.contains(element.rcid) {
            return nil
        }

        for noun in formalNounPrefixes {
            guard word.hasPrefix(noun.surface), rubyKatakana.hasPrefix(noun.katakanaRuby) else {
                continue
            }
            let afterNounWord = String(word.dropFirst(noun.surface.count))
            let afterNounRuby = String(rubyKatakana.dropFirst(noun.katakanaRuby.count))

            for particle in formalNounFollowingParticles {
                guard afterNounWord.hasPrefix(particle.pair.surface),
                      afterNounRuby.hasPrefix(particle.pair.katakanaRuby) else {
                    continue
                }
                let remWord = String(afterNounWord.dropFirst(particle.pair.surface.count))
                let remRuby = String(afterNounRuby.dropFirst(particle.pair.katakanaRuby.count))

                guard rubyLengthExcludingPunctuation(remRuby) >= 2 else {
                    return nil
                }

                // 助詞＋残余が複合助詞・複合機能語（例：によって, について, ではない）に当たる場合は分割しない。
                let particleAndRemainder = particle.pair.surface + remWord
                if isBlockedCompoundFunctionWord(particleAndRemainder) {
                    return nil
                }

                // 残余先頭が孤立助詞（例：ことには... の は）で始まる場合や機能語終端は分割しない。
                if let firstChar = remWord.first, strandedParticleStarts.contains(firstChar),
                   !safeHiraganaAfterStackedJoshiPrefixes.contains(where: { remWord.hasPrefix($0) }) {
                    return nil
                }

                let rightWordType = DicdataStore.wordTypes[element.rcid]
                if isFunctionWordOnlyRemainder(remWord, remRuby: remRuby, rightWordType: rightWordType) {
                    return nil
                }

                let leftWord = noun.surface + particle.pair.surface
                let leftRuby = noun.katakanaRuby + particle.pair.katakanaRuby
                let leftToken = SubToken(
                    word: leftWord,
                    ruby: leftRuby,
                    lcid: element.lcid,
                    rcid: particle.cid,
                    wordTypeL: 2,
                    wordTypeR: 2,
                    forceCutBefore: false
                )
                let rightToken = SubToken(
                    word: remWord,
                    ruby: remRuby,
                    lcid: element.rcid,
                    rcid: element.rcid,
                    wordTypeL: (rightWordType == 0) ? 0 : 1,
                    wordTypeR: rightWordType,
                    forceCutBefore: true
                )
                return [leftToken, rightToken]
            }
        }

        return nil
    }

    // MARK: S4（1 要素融合の「動詞＋て/で＋補助動詞」の分離）

    private static func expandVerbTeAuxiliary(
        word: String,
        ruby: String,
        lcid: Int,
        rcid: Int,
        wordTypeL: UInt8,
        forceCutBeforeFirst: Bool
    ) -> [SubToken]? {
        let rubyKatakana = CharacterTransformer.toFullWidthKatakana(ruby)
        let characters = Array(word)
        guard characters.count >= 4, rubyKatakana.count >= 5 else {
            return nil
        }

        // 「動詞 + て/で + 許可補助動詞」の境界を探索する（複数 て がある場合は後ろ側を優先確認）
        for splitIdx in stride(from: characters.count - 2, through: 1, by: -1) {
            let connChar = characters[splitIdx]
            let connKatakana: String
            let connCID: Int
            if connChar == "て" {
                connKatakana = "テ"
                connCID = connectiveTeCID
            } else if connChar == "で" {
                connKatakana = "デ"
                connCID = connectiveDeCID
            } else {
                continue
            }

            let auxWord = String(characters[(splitIdx + 1)...])
            guard let auxRubyKatakana = matchedAuxiliaryRubyKatakana(for: auxWord) else {
                continue
            }

            guard rubyLengthExcludingPunctuation(auxRubyKatakana) >= 3 else {
                continue
            }

            let expectedTailRuby = connKatakana + auxRubyKatakana
            guard rubyKatakana.hasSuffix(expectedTailRuby) else {
                continue
            }

            let prefixRubyCount = rubyKatakana.count - auxRubyKatakana.count
            guard prefixRubyCount >= 2 else {
                continue
            }

            let prefixWord = String(characters[0...splitIdx])
            let prefixRuby = String(rubyKatakana.prefix(prefixRubyCount))
            guard prefixRuby.hasSuffix(connKatakana) else {
                continue
            }

            let rightWordType = DicdataStore.wordTypes[rcid]
            let leftToken = SubToken(
                word: prefixWord,
                ruby: prefixRuby,
                lcid: lcid,
                rcid: connCID,
                wordTypeL: wordTypeL,
                wordTypeR: 2,
                forceCutBefore: forceCutBeforeFirst
            )
            let rightToken = SubToken(
                word: auxWord,
                ruby: auxRubyKatakana,
                lcid: rcid,
                rcid: rcid,
                wordTypeL: (rightWordType == 0) ? 0 : 1,
                wordTypeR: rightWordType,
                forceCutBefore: true
            )
            return [leftToken, rightToken]
        }

        return nil
    }

    // MARK: - Stage 2：トークン列の文節境界判定

    private static func shouldCutBoundary(
        prev: SubToken,
        next: SubToken,
        nextIndex: Int,
        tokens: [SubToken],
        currentClauseRubyLen: Int
    ) -> Bool {
        // B0：既存の DicdataStore.isClause(prev.rcid, next.lcid) と同等の wordType 判定
        // ただし連続する純全角カタカナ短断片（未登録カタカナ語・入力揺れ由来）の過細分化は抑止する。
        if isClauseBoundary(formerWordType: prev.wordTypeR, latterWordType: next.wordTypeL) {
            if shouldMergeKatakanaFragments(prev: prev, next: next) {
                return false
            }
            return true
        }

        // B1：Stage 1 展開由来の明示的文節境界
        if next.forceCutBefore {
            return true
        }

        // B2：読点「、」直後（文頭単独読点「、と」で 1 文字孤立文節を作らないよう累積読み長 > 1 を要求）
        if prev.word.hasSuffix("、"), currentClauseRubyLen > 1 {
            return true
        }

        // B3：接続助詞 て/で（307/308）直後の非自立動詞（895...1280）かつ補助動詞句の句読点除く読み長 >= 3
        if (prev.rcid == connectiveTeCID || prev.rcid == connectiveDeCID),
           nonIndependentVerbCIDRange.contains(next.lcid) {
            let auxLen = auxiliaryPhraseReadingLengthExcludingPunctuation(from: nextIndex, in: tokens)
            if auxLen >= 3 {
                return true
            }
        }

        return false
    }

    /// 連続する純全角カタカナ短断片（未登録カタカナ語・入力揺れ由来）について、
    /// B0（`prev.wordTypeR == 1 && next.wordTypeL == 1`）での過細分化を抑止して結合すべきかを判定する。
    private static func shouldMergeKatakanaFragments(prev: SubToken, next: SubToken) -> Bool {
        guard prev.wordTypeR == 1, next.wordTypeL == 1 else {
            return false
        }
        guard !prev.forceCutBefore, !next.forceCutBefore else {
            return false
        }
        guard !endsWithPunctuation(prev.word), !endsWithPunctuation(next.word) else {
            return false
        }
        guard prev.word == prev.ruby, next.word == next.ruby else {
            return false
        }
        guard isPureFullWidthKatakana(prev.word), isPureFullWidthKatakana(next.word) else {
            return false
        }

        if let nextFirst = next.word.first, smallKatakanaOrLongVowelStarts.contains(nextFirst) {
            return true
        }
        if prev.word.count <= 2 || next.word.count <= 2 {
            return true
        }
        return false
    }

    /// `DicdataStore.isClause` と同一の品詞タイプ境界判定。
    private static func isClauseBoundary(formerWordType: UInt8, latterWordType: UInt8) -> Bool {
        if latterWordType == 3 || formerWordType == 3 {
            return false
        }
        if latterWordType == 0 || latterWordType == 1 {
            return formerWordType != 0
        }
        return false
    }

    /// B3 用：非自立動詞から連続する補助動詞＋助動詞句の句読点除く読み長を計測する。
    /// 後続の助詞（の/が/から 等）や形式名詞（こと 等）は長さ加算対象から外し、「ているの」等の誤分割を防ぐ。
    private static func auxiliaryPhraseReadingLengthExcludingPunctuation(
        from startIndex: Int,
        in tokens: [SubToken]
    ) -> Int {
        var total = rubyLengthExcludingPunctuation(tokens[startIndex].ruby)
        var cursor = startIndex

        while cursor + 1 < tokens.count {
            let current = tokens[cursor]
            let following = tokens[cursor + 1]

            if isClauseBoundary(formerWordType: current.wordTypeR, latterWordType: following.wordTypeL)
                || following.forceCutBefore
                || current.word.hasSuffix("、") {
                break
            }

            let isAuxContinuation = auxiliaryVerbCIDRange.contains(following.lcid)
                || nonIndependentVerbCIDRange.contains(following.lcid)
                || suffixVerbCIDRange.contains(following.lcid)
            guard isAuxContinuation else {
                break
            }

            total += rubyLengthExcludingPunctuation(following.ruby)
            cursor += 1
        }

        return total
    }

    private static func buildClause(
        tokens: ArraySlice<SubToken>,
        inputReading: String,
        readingCursor: inout String.Index
    ) -> ConversionClause? {
        guard !tokens.isEmpty else {
            return nil
        }

        let clauseRuby = tokens.map(\.ruby).joined()
        let clauseRubyCount = clauseRuby.count
        guard clauseRubyCount > 0,
              let nextCursor = inputReading.index(
                  readingCursor,
                  offsetBy: clauseRubyCount,
                  limitedBy: inputReading.endIndex
              ) else {
            return nil
        }

        let readingSlice = String(inputReading[readingCursor..<nextCursor])
        guard CharacterTransformer.toFullWidthKatakana(readingSlice)
            == CharacterTransformer.toFullWidthKatakana(clauseRuby) else {
            return nil
        }

        let surfaceText = tokens.map(\.word).joined()
        let surface = surfaceText.isEmpty ? readingSlice : surfaceText
        readingCursor = nextCursor

        return ConversionClause(
            reading: readingSlice,
            originalSurface: surface,
            kind: .kana,
            candidates: [ConversionCandidate(text: surface, reading: readingSlice)],
            selectedIndex: 0,
            candidatesState: .initialOnly
        )
    }

    // MARK: - ヘルパー・辞書テーブル（純粋 Swift 定数）

    private static func rubyLengthExcludingPunctuation(_ ruby: String) -> Int {
        ruby.reduce(0) { count, character in
            (character == "、" || character == "。") ? count : count + 1
        }
    }

    private static func isHiragana(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        return scalar.value >= 0x3041 && scalar.value <= 0x3096
    }

    private static func endsWithPunctuation(_ text: String) -> Bool {
        text.hasSuffix("、") || text.hasSuffix("。")
    }

    private static func isPureFullWidthKatakana(_ text: String) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isKata = (v >= 0x30A1 && v <= 0x30F6) || v == 0x30FC // ァ〜ヶ, ー
            if !isKata {
                return false
            }
        }
        return true
    }

    private static func isPureKanaOrPunctuation(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isHira = (v >= 0x3041 && v <= 0x3096)
            let isKata = (v >= 0x30A1 && v <= 0x30F6)
            let isAllowedMark = (v == 0x30FC || v == 0x3001 || v == 0x3002) // ー、。
            if !isHira && !isKata && !isAllowedMark {
                return false
            }
        }
        return true
    }

    private static func matchesAllowedAuxiliaryPrefix(word: String, rubyKatakana: String) -> Bool {
        allowedAuxiliaryPrefixes.contains { prefix in
            word.hasPrefix(prefix.surface) && rubyKatakana.hasPrefix(prefix.katakanaRuby)
        }
    }

    /// 許可補助動詞の表層文字列からカタカナ読みを厳密算出する（尾部が純かな／句読点でない場合は不一致）。
    private static func matchedAuxiliaryRubyKatakana(for auxWord: String) -> String? {
        for prefix in allowedAuxiliaryPrefixes {
            guard auxWord.hasPrefix(prefix.surface) else {
                continue
            }
            let tail = String(auxWord.dropFirst(prefix.surface.count))
            guard isPureKanaOrPunctuation(tail) else {
                continue
            }
            return prefix.katakanaRuby + CharacterTransformer.toFullWidthKatakana(tail)
        }
        return nil
    }

    /// 複合機能語・複合助詞ブロックリストに一致（または機能語尾部のみで終端）するかを判定する。
    private static func isBlockedCompoundFunctionWord(_ word: String) -> Bool {
        if blockedCompoundExactSet.contains(word) {
            return true
        }
        for stem in blockedCompoundStems {
            guard word.hasPrefix(stem) else {
                continue
            }
            let tail = String(word.dropFirst(stem.count))
            if tail.isEmpty || blockedCompoundAllowedTails.contains(tail) {
                return true
            }
        }
        return false
    }

    /// 助詞等を剥がした残余が「機能語単体終端（のことを・のうち・のような 等）」のみかを判定する。
    private static func isFunctionWordOnlyRemainder(
        _ remWord: String,
        remRuby: String,
        rightWordType: UInt8
    ) -> Bool {
        let trimmedWord = remWord.trimmingCharacters(in: CharacterSet(charactersIn: "、。"))
        if trimmedWord.isEmpty {
            return true
        }
        if functionWordOnlyTerminals.contains(trimmedWord) {
            return true
        }
        // 後置機能語のみで 1 文字残余になる場合は孤立防止のため分割しない（前置=0 / 内容語=1 の 1 文字は許容）。
        if rightWordType == 2, rubyLengthExcludingPunctuation(remRuby) < 2 {
            return true
        }
        return false
    }

    /// 助詞 `lcid` に対応する先頭助詞＋許容スタック助詞テーブル。
    private static func joshiRule(for lcid: Int) -> JoshiRule? {
        switch lcid {
        case 147, 297: // から
            return JoshiRule(
                base: SurfaceRubyPair(surface: "から", katakanaRuby: "カラ"),
                stacks: [
                    SurfaceRubyPair(surface: "からは", katakanaRuby: "カラハ"),
                    SurfaceRubyPair(surface: "からも", katakanaRuby: "カラモ"),
                    SurfaceRubyPair(surface: "からの", katakanaRuby: "カラノ"),
                ]
            )
        case 148, 299: // が
            return JoshiRule(base: SurfaceRubyPair(surface: "が", katakanaRuby: "ガ"), stacks: [])
        case 149: // で（格助詞）
            return JoshiRule(
                base: SurfaceRubyPair(surface: "で", katakanaRuby: "デ"),
                stacks: [
                    SurfaceRubyPair(surface: "では", katakanaRuby: "デハ"),
                    SurfaceRubyPair(surface: "でも", katakanaRuby: "デモ"),
                    SurfaceRubyPair(surface: "での", katakanaRuby: "デノ"),
                ]
            )
        case 150, 164, 309, 363: // と
            return JoshiRule(
                base: SurfaceRubyPair(surface: "と", katakanaRuby: "ト"),
                stacks: [
                    SurfaceRubyPair(surface: "とも", katakanaRuby: "トモ"),
                    SurfaceRubyPair(surface: "とは", katakanaRuby: "トハ"),
                    SurfaceRubyPair(surface: "との", katakanaRuby: "トノ"),
                ]
            )
        case 151, 329: // に
            return JoshiRule(
                base: SurfaceRubyPair(surface: "に", katakanaRuby: "ニ"),
                stacks: [
                    SurfaceRubyPair(surface: "には", katakanaRuby: "ニハ"),
                    SurfaceRubyPair(surface: "にも", katakanaRuby: "ニモ"),
                ]
            )
        case 152: // にて
            return JoshiRule(
                base: SurfaceRubyPair(surface: "にて", katakanaRuby: "ニテ"),
                stacks: [
                    SurfaceRubyPair(surface: "にては", katakanaRuby: "ニテハ"),
                    SurfaceRubyPair(surface: "にても", katakanaRuby: "ニテモ"),
                ]
            )
        case 153, 368: // の
            return JoshiRule(base: SurfaceRubyPair(surface: "の", katakanaRuby: "ノ"), stacks: [])
        case 154: // へ
            return JoshiRule(
                base: SurfaceRubyPair(surface: "へ", katakanaRuby: "ヘ"),
                stacks: [
                    SurfaceRubyPair(surface: "への", katakanaRuby: "ヘノ"),
                    SurfaceRubyPair(surface: "へは", katakanaRuby: "ヘハ"),
                    SurfaceRubyPair(surface: "へも", katakanaRuby: "ヘモ"),
                ]
            )
        case 155: // より
            return JoshiRule(
                base: SurfaceRubyPair(surface: "より", katakanaRuby: "ヨリ"),
                stacks: [
                    SurfaceRubyPair(surface: "よりは", katakanaRuby: "ヨリハ"),
                    SurfaceRubyPair(surface: "よりも", katakanaRuby: "ヨリモ"),
                ]
            )
        case 156: // を
            return JoshiRule(base: SurfaceRubyPair(surface: "を", katakanaRuby: "ヲ"), stacks: [])
        case 179: // として
            return JoshiRule(
                base: SurfaceRubyPair(surface: "として", katakanaRuby: "トシテ"),
                stacks: [
                    SurfaceRubyPair(surface: "としては", katakanaRuby: "トシテハ"),
                    SurfaceRubyPair(surface: "としても", katakanaRuby: "トシテモ"),
                    SurfaceRubyPair(surface: "としての", katakanaRuby: "トシテノ"),
                ]
            )
        case 189: // において
            return JoshiRule(
                base: SurfaceRubyPair(surface: "において", katakanaRuby: "ニオイテ"),
                stacks: [
                    SurfaceRubyPair(surface: "においては", katakanaRuby: "ニオイテハ"),
                    SurfaceRubyPair(surface: "においても", katakanaRuby: "ニオイテモ"),
                ]
            )
        case 199: // について
            return JoshiRule(
                base: SurfaceRubyPair(surface: "について", katakanaRuby: "ニツイテ"),
                stacks: [
                    SurfaceRubyPair(surface: "については", katakanaRuby: "ニツイテハ"),
                    SurfaceRubyPair(surface: "についても", katakanaRuby: "ニツイテモ"),
                    SurfaceRubyPair(surface: "についての", katakanaRuby: "ニツイテノ"),
                ]
            )
        case 205: // にとって
            return JoshiRule(
                base: SurfaceRubyPair(surface: "にとって", katakanaRuby: "ニトッテ"),
                stacks: [
                    SurfaceRubyPair(surface: "にとっては", katakanaRuby: "ニトッテハ"),
                    SurfaceRubyPair(surface: "にとっても", katakanaRuby: "ニトッテモ"),
                    SurfaceRubyPair(surface: "にとっての", katakanaRuby: "ニトッテノ"),
                ]
            )
        case 210: // によって
            return JoshiRule(
                base: SurfaceRubyPair(surface: "によって", katakanaRuby: "ニヨッテ"),
                stacks: [
                    SurfaceRubyPair(surface: "によっては", katakanaRuby: "ニヨッテハ"),
                    SurfaceRubyPair(surface: "によっても", katakanaRuby: "ニヨッテモ"),
                ]
            )
        case 221: // に関して
            return JoshiRule(
                base: SurfaceRubyPair(surface: "に関して", katakanaRuby: "ニカンシテ"),
                stacks: [
                    SurfaceRubyPair(surface: "に関しては", katakanaRuby: "ニカンシテハ"),
                    SurfaceRubyPair(surface: "に関しても", katakanaRuby: "ニカンシテモ"),
                ]
            )
        case 234: // に対して
            return JoshiRule(
                base: SurfaceRubyPair(surface: "に対して", katakanaRuby: "ニタイシテ"),
                stacks: [
                    SurfaceRubyPair(surface: "に対しては", katakanaRuby: "ニタイシテハ"),
                    SurfaceRubyPair(surface: "に対しても", katakanaRuby: "ニタイシテモ"),
                    SurfaceRubyPair(surface: "に対しての", katakanaRuby: "ニタイシテノ"),
                ]
            )
        case 261: // は
            return JoshiRule(base: SurfaceRubyPair(surface: "は", katakanaRuby: "ハ"), stacks: [])
        case 262: // も
            return JoshiRule(base: SurfaceRubyPair(surface: "も", katakanaRuby: "モ"), stacks: [])
        case 316: // ので
            return JoshiRule(base: SurfaceRubyPair(surface: "ので", katakanaRuby: "ノデ"), stacks: [])
        case 341: // でも（副助詞）
            return JoshiRule(base: SurfaceRubyPair(surface: "でも", katakanaRuby: "デモ"), stacks: [])
        case 344: // など
            return JoshiRule(
                base: SurfaceRubyPair(surface: "など", katakanaRuby: "ナド"),
                stacks: [
                    SurfaceRubyPair(surface: "などは", katakanaRuby: "ナドハ"),
                    SurfaceRubyPair(surface: "なども", katakanaRuby: "ナドモ"),
                    SurfaceRubyPair(surface: "などの", katakanaRuby: "ナドノ"),
                    SurfaceRubyPair(surface: "などが", katakanaRuby: "ナドガ"),
                    SurfaceRubyPair(surface: "などを", katakanaRuby: "ナドヲ"),
                    SurfaceRubyPair(surface: "などに", katakanaRuby: "ナドニ"),
                    SurfaceRubyPair(surface: "などで", katakanaRuby: "ナドデ"),
                    SurfaceRubyPair(surface: "などと", katakanaRuby: "ナドト"),
                    SurfaceRubyPair(surface: "などから", katakanaRuby: "ナドカラ"),
                ]
            )
        case 355: // まで
            return JoshiRule(
                base: SurfaceRubyPair(surface: "まで", katakanaRuby: "マデ"),
                stacks: [
                    SurfaceRubyPair(surface: "までは", katakanaRuby: "マデハ"),
                    SurfaceRubyPair(surface: "までも", katakanaRuby: "マデモ"),
                    SurfaceRubyPair(surface: "までの", katakanaRuby: "マデノ"),
                    SurfaceRubyPair(surface: "までに", katakanaRuby: "マデニ"),
                ]
            )
        case 366: // や
            return JoshiRule(base: SurfaceRubyPair(surface: "や", katakanaRuby: "ヤ"), stacks: [])
        default:
            return nil
        }
    }

    /// S1（307/308）および S4 共通の許可補助動詞・補助形容詞プレフィックス（読み長 3 文字以上の活用形のみ許可）。
    private static let allowedAuxiliaryPrefixes: [SurfaceRubyPair] = [
        // しまう系
        SurfaceRubyPair(surface: "しまい", katakanaRuby: "シマイ"),
        SurfaceRubyPair(surface: "しまっ", katakanaRuby: "シマッ"),
        SurfaceRubyPair(surface: "しまう", katakanaRuby: "シマウ"),
        SurfaceRubyPair(surface: "しまえ", katakanaRuby: "シマエ"),
        SurfaceRubyPair(surface: "しまお", katakanaRuby: "シマオ"),
        SurfaceRubyPair(surface: "しまわ", katakanaRuby: "シマワ"),
        // みる系（みました / みます / みない / みよう 等；2 文字の みる/みた は除外）
        SurfaceRubyPair(surface: "みまし", katakanaRuby: "ミマシ"),
        SurfaceRubyPair(surface: "みます", katakanaRuby: "ミマス"),
        SurfaceRubyPair(surface: "みませ", katakanaRuby: "ミマセ"),
        SurfaceRubyPair(surface: "みない", katakanaRuby: "ミナイ"),
        SurfaceRubyPair(surface: "みなか", katakanaRuby: "ミナカ"),
        SurfaceRubyPair(surface: "みよう", katakanaRuby: "ミヨウ"),
        SurfaceRubyPair(surface: "みたい", katakanaRuby: "ミタイ"),
        SurfaceRubyPair(surface: "みたく", katakanaRuby: "ミタク"),
        SurfaceRubyPair(surface: "みれば", katakanaRuby: "ミレバ"),
        SurfaceRubyPair(surface: "みられ", katakanaRuby: "ミラレ"),
        // おく系（おきます / おいた / おいて / おかない / おこう 等）
        SurfaceRubyPair(surface: "おきま", katakanaRuby: "オキマ"),
        SurfaceRubyPair(surface: "おいて", katakanaRuby: "オイテ"),
        SurfaceRubyPair(surface: "おいた", katakanaRuby: "オイタ"),
        SurfaceRubyPair(surface: "おかな", katakanaRuby: "オカナ"),
        SurfaceRubyPair(surface: "おこう", katakanaRuby: "オコウ"),
        SurfaceRubyPair(surface: "おける", katakanaRuby: "オケル"),
        SurfaceRubyPair(surface: "おけま", katakanaRuby: "オケマ"),
        SurfaceRubyPair(surface: "おけな", katakanaRuby: "オケナ"),
        SurfaceRubyPair(surface: "おけば", katakanaRuby: "オケバ"),
        SurfaceRubyPair(surface: "おきた", katakanaRuby: "オキタ"),
        // ある系（あります / ありました / ありません / あった / あって 等）
        SurfaceRubyPair(surface: "ありま", katakanaRuby: "アリマ"),
        SurfaceRubyPair(surface: "あった", katakanaRuby: "アッタ"),
        SurfaceRubyPair(surface: "あって", katakanaRuby: "アッテ"),
        SurfaceRubyPair(surface: "あれば", katakanaRuby: "アレバ"),
        // いく系（いきます / いった / いって / いかない / いこう 等）
        SurfaceRubyPair(surface: "いきま", katakanaRuby: "イキマ"),
        SurfaceRubyPair(surface: "いって", katakanaRuby: "イッテ"),
        SurfaceRubyPair(surface: "いった", katakanaRuby: "イッタ"),
        SurfaceRubyPair(surface: "いかな", katakanaRuby: "イカナ"),
        SurfaceRubyPair(surface: "いこう", katakanaRuby: "イコウ"),
        SurfaceRubyPair(surface: "いける", katakanaRuby: "イケル"),
        SurfaceRubyPair(surface: "いけば", katakanaRuby: "イケバ"),
        SurfaceRubyPair(surface: "いきた", katakanaRuby: "イキタ"),
        SurfaceRubyPair(surface: "行きま", katakanaRuby: "イキマ"),
        SurfaceRubyPair(surface: "行って", katakanaRuby: "イッテ"),
        SurfaceRubyPair(surface: "行った", katakanaRuby: "イッタ"),
        SurfaceRubyPair(surface: "行かな", katakanaRuby: "イカナ"),
        SurfaceRubyPair(surface: "行こう", katakanaRuby: "イコウ"),
        SurfaceRubyPair(surface: "行ける", katakanaRuby: "イケル"),
        // くる系（きます / きました / きません / こない 等；2 文字の くる/きた は除外）
        SurfaceRubyPair(surface: "きます", katakanaRuby: "キマス"),
        SurfaceRubyPair(surface: "きまし", katakanaRuby: "キマシ"),
        SurfaceRubyPair(surface: "きませ", katakanaRuby: "キマセ"),
        SurfaceRubyPair(surface: "こない", katakanaRuby: "コナイ"),
        SurfaceRubyPair(surface: "こなか", katakanaRuby: "コナカ"),
        SurfaceRubyPair(surface: "こられ", katakanaRuby: "コラレ"),
        SurfaceRubyPair(surface: "くれば", katakanaRuby: "クレバ"),
        SurfaceRubyPair(surface: "来ます", katakanaRuby: "キマス"),
        SurfaceRubyPair(surface: "来まし", katakanaRuby: "キマシ"),
        SurfaceRubyPair(surface: "来ませ", katakanaRuby: "キマセ"),
        SurfaceRubyPair(surface: "来ない", katakanaRuby: "コナイ"),
        // いる系（います / いました / いません / いない 等；2 文字の いる/いた/いて は除外）
        SurfaceRubyPair(surface: "います", katakanaRuby: "イマス"),
        SurfaceRubyPair(surface: "いまし", katakanaRuby: "イマシ"),
        SurfaceRubyPair(surface: "いませ", katakanaRuby: "イマセ"),
        SurfaceRubyPair(surface: "いない", katakanaRuby: "イナイ"),
        SurfaceRubyPair(surface: "いなか", katakanaRuby: "イナカ"),
        SurfaceRubyPair(surface: "いられ", katakanaRuby: "イラレ"),
        SurfaceRubyPair(surface: "いれば", katakanaRuby: "イレバ"),
        SurfaceRubyPair(surface: "いよう", katakanaRuby: "イヨウ"),
        SurfaceRubyPair(surface: "いたい", katakanaRuby: "イタイ"),
        SurfaceRubyPair(surface: "いたく", katakanaRuby: "イタク"),
        // おる系（おります / おりました / おります / おった 等；2 文字の おり/おる は除外）
        SurfaceRubyPair(surface: "おりま", katakanaRuby: "オリマ"),
        SurfaceRubyPair(surface: "おって", katakanaRuby: "オッテ"),
        SurfaceRubyPair(surface: "おった", katakanaRuby: "オッタ"),
        SurfaceRubyPair(surface: "おらず", katakanaRuby: "オラズ"),
        SurfaceRubyPair(surface: "おらぬ", katakanaRuby: "オラヌ"),
        SurfaceRubyPair(surface: "おらな", katakanaRuby: "オラナ"),
        SurfaceRubyPair(surface: "おれば", katakanaRuby: "オレバ"),
        // くださる系
        SurfaceRubyPair(surface: "くださ", katakanaRuby: "クダサ"),
        SurfaceRubyPair(surface: "下さ", katakanaRuby: "クダサ"),
        // くれる系
        SurfaceRubyPair(surface: "くれま", katakanaRuby: "クレマ"),
        SurfaceRubyPair(surface: "くれる", katakanaRuby: "クレル"),
        SurfaceRubyPair(surface: "くれた", katakanaRuby: "クレタ"),
        SurfaceRubyPair(surface: "くれて", katakanaRuby: "クレテ"),
        SurfaceRubyPair(surface: "くれな", katakanaRuby: "クレナ"),
        SurfaceRubyPair(surface: "くれれ", katakanaRuby: "クレレ"),
        SurfaceRubyPair(surface: "くれよ", katakanaRuby: "クレヨ"),
        // もらう系
        SurfaceRubyPair(surface: "もらい", katakanaRuby: "モライ"),
        SurfaceRubyPair(surface: "もらっ", katakanaRuby: "モラッ"),
        SurfaceRubyPair(surface: "もらう", katakanaRuby: "モラウ"),
        SurfaceRubyPair(surface: "もらえ", katakanaRuby: "モラエ"),
        SurfaceRubyPair(surface: "もらお", katakanaRuby: "モラオ"),
        SurfaceRubyPair(surface: "もらわ", katakanaRuby: "モラワ"),
        // あげる系
        SurfaceRubyPair(surface: "あげま", katakanaRuby: "アゲマ"),
        SurfaceRubyPair(surface: "あげる", katakanaRuby: "アゲル"),
        SurfaceRubyPair(surface: "あげた", katakanaRuby: "アゲタ"),
        SurfaceRubyPair(surface: "あげて", katakanaRuby: "アゲテ"),
        SurfaceRubyPair(surface: "あげな", katakanaRuby: "アゲナ"),
        SurfaceRubyPair(surface: "あげよ", katakanaRuby: "アゲヨ"),
        SurfaceRubyPair(surface: "あげら", katakanaRuby: "アゲラ"),
        SurfaceRubyPair(surface: "あげれ", katakanaRuby: "アゲレ"),
        // ほしい系（補助形容詞）
        SurfaceRubyPair(surface: "ほしい", katakanaRuby: "ホシイ"),
        SurfaceRubyPair(surface: "ほしく", katakanaRuby: "ホシク"),
        SurfaceRubyPair(surface: "ほしか", katakanaRuby: "ホシカ"),
        SurfaceRubyPair(surface: "ほしけ", katakanaRuby: "ホシケ"),
        SurfaceRubyPair(surface: "欲しい", katakanaRuby: "ホシイ"),
        SurfaceRubyPair(surface: "欲しく", katakanaRuby: "ホシク"),
        SurfaceRubyPair(surface: "欲しか", katakanaRuby: "ホシカ"),
        SurfaceRubyPair(surface: "欲しけ", katakanaRuby: "ホシケ"),
        // いただく系
        SurfaceRubyPair(surface: "いただ", katakanaRuby: "イタダ"),
        SurfaceRubyPair(surface: "頂い", katakanaRuby: "イタダ"),
        SurfaceRubyPair(surface: "頂き", katakanaRuby: "イタダ"),
        SurfaceRubyPair(surface: "頂く", katakanaRuby: "イタダ"),
        SurfaceRubyPair(surface: "頂け", katakanaRuby: "イタダ"),
    ]

    private static let formalNounPrefixes: [SurfaceRubyPair] = [
        SurfaceRubyPair(surface: "こと", katakanaRuby: "コト"),
        SurfaceRubyPair(surface: "事", katakanaRuby: "コト"),
        SurfaceRubyPair(surface: "もの", katakanaRuby: "モノ"),
        SurfaceRubyPair(surface: "物", katakanaRuby: "モノ"),
        SurfaceRubyPair(surface: "よう", katakanaRuby: "ヨウ"),
        SurfaceRubyPair(surface: "様", katakanaRuby: "ヨウ"),
        SurfaceRubyPair(surface: "わけ", katakanaRuby: "ワケ"),
        SurfaceRubyPair(surface: "訳", katakanaRuby: "ワケ"),
        SurfaceRubyPair(surface: "の", katakanaRuby: "ノ"),
    ]

    private static let formalNounFollowingParticles: [(pair: SurfaceRubyPair, cid: Int)] = [
        (SurfaceRubyPair(surface: "が", katakanaRuby: "ガ"), 148),
        (SurfaceRubyPair(surface: "も", katakanaRuby: "モ"), 262),
        (SurfaceRubyPair(surface: "に", katakanaRuby: "ニ"), 151),
        (SurfaceRubyPair(surface: "を", katakanaRuby: "ヲ"), 156),
        (SurfaceRubyPair(surface: "は", katakanaRuby: "ハ"), 261),
    ]

    /// 複合機能語・複合助詞の完全一致ブロックリスト。
    private static let blockedCompoundExactSet: Set<String> = [
        "ではない", "ではなく", "ではなかった", "ではないか", "ではないでしょうか", "ではないです",
        "ではある", "ではあり", "ではあった", "ではあります", "ではありました", "ではあるが", "ではあるけど", "ではあるん",
        "であった", "である", "であり", "であります", "でありました", "であるか", "であるが", "であるから",
        "でない", "でなく", "でなかった",
        "でもある", "でもあり", "でもあった", "でもあります", "でもありました", "でもあるが", "でもあるの",
        "でもない", "でもなく", "でもなかった", "でもないです",
        "でしょう", "でした",
        "によると", "によれば", "による", "により", "によって", "によっては", "によっても", "によるもの", "によるもので",
        "について", "については", "についても", "についての", "につき", "につきまして", "についてです",
        "において", "においては", "においても", "における", "におきまして",
        "に対して", "に対しては", "に対しても", "に対しての", "に対し", "に対する",
        "に関して", "に関しては", "に関しても", "に関し", "に関する",
        "にとって", "にとっては", "にとっても", "にとっての",
        "として", "としては", "としても", "としての", "とした", "とする", "とされる", "とされ", "とされた", "とされている",
        "という", "というのは", "というのも", "というもの", "といった", "といって", "といっても", "というか",
        "とともに", "と共に", "につれて", "にわたって", "にわたり", "にわたる",
        "にかけて", "にかけては", "にかけての", "にもかかわらず", "にあたって", "にあたり",
        "を通じて", "を通して", "をもって", "をめぐって", "をめぐる", "をはじめ", "をもとに", "のもとに", "のもとで",
        "のこと", "のことを", "のことは", "のことも", "のことが", "のことに", "のことだ", "のことです", "のことである",
        "のうち", "のうちの", "のうちに", "のうちは",
        "のもの", "のものを", "のものは", "のものが", "のものだ", "のものです",
        "のため", "のために", "のためには", "のための",
        "のよう", "のような", "のように", "のようだ", "のようです",
        "のほう", "のほうが", "のほうは", "のほうを", "のほうに",
        "のまま", "のうえで", "のうえに", "のなかで", "のなかに", "のせいで", "のおかげで",
    ]

    /// 複合機能語・複合助詞の語幹（直後が機能語尾部のみなら分割抑止）。
    private static let blockedCompoundStems: [String] = [
        "ではなかった", "ではない", "ではなく", "ではあった", "ではある", "ではあり",
        "でもあった", "でもある", "でもあり", "でもない", "でもなく", "でもなかった",
        "であった", "である", "であり", "でない", "でなく", "でなかった",
        "によると", "によれば", "によって", "により", "による",
        "について", "につき", "において", "における",
        "に対して", "に対し", "に対する", "に関して", "に関し", "に関する",
        "にとって", "とともに", "と共に", "につれて", "にわたって", "にわたり", "にわたる",
        "にかけて", "にもかかわらず", "にあたって", "にあたり",
        "を通じて", "を通して", "をもって", "をめぐって", "をめぐる",
        "という", "といった", "といって", "として",
    ]

    private static let blockedCompoundAllowedTails: Set<String> = [
        "は", "も", "の", "が", "を", "に", "で", "と", "か", "な", "ね", "よ",
        "だ", "です", "でした", "だろう", "でしょう", "である", "であった",
        "けど", "けれど", "けれども", "から", "ので", "のに", "もの", "こと", "ん",
        "ます", "ました", "ません", "ない", "なく", "なかった", "、", "。",
    ]

    /// 助詞等を剥がした残余が機能語単体終端に該当する集合。
    private static let functionWordOnlyTerminals: Set<String> = [
        // 助詞・助動詞単体
        "は", "も", "の", "が", "を", "に", "で", "へ", "と", "や", "か", "な", "ね", "よ", "わ", "ぞ", "ぜ", "さ",
        "だけ", "ばかり", "ほど", "くらい", "ぐらい", "など", "のみ", "まで", "から", "より", "しか", "こそ", "さえ", "すら",
        "だ", "です", "でした", "だろ", "だろう", "でしょう", "だった", "だって", "かも", "かな", "のに", "ので",
        "けど", "けれど", "けれども", "って", "とは", "とも", "との", "では", "でも", "には", "にも", "への", "へは", "へも",
        // 形式名詞＋機能語終端
        "こと", "ことを", "ことは", "ことが", "ことに", "ことも", "ことの", "ことだ", "ことです", "ことで", "ことと", "ことである",
        "もの", "ものを", "ものは", "ものが", "ものに", "ものも", "ものの", "ものだ", "ものです", "もので", "ものである",
        "うち", "うちの", "うちに", "うちは", "うちで", "うちから",
        "ため", "ために", "ためは", "ための", "ためだ", "ためです", "ためにも",
        "よう", "ような", "ように", "ようだ", "ようです", "ようで", "ようは", "ようが", "ようを",
        "わけ", "わけだ", "わけです", "わけが", "わけは", "わけに", "わけを", "わけで",
        "はず", "はずだ", "はずです", "はずが", "はずは",
        "まま", "ままで", "ままの", "ままに",
        "ほう", "ほうが", "ほうは", "ほうを", "ほうに", "ほうで",
        "うえ", "うえで", "うえに", "うえは",
        "なか", "なかで", "なかに", "なかは", "なかを",
        "もと", "もとで", "もとに", "もとの",
        "せい", "せいで", "せいか", "せいだ",
        "おかげ", "おかげで", "おかげだ",
        "ところ", "ところで", "ところに", "ところを", "ところが", "ところだ", "ところです",
        "のが", "のを", "のは", "のも", "のだ", "のです", "んだ", "んです", "んで", "ん",
    ]

    /// S2（連体「な」）の残余として分割を抑止する機能語開始プレフィックス。
    private static let blockedAdnominalNaRemainderPrefixes: [String] = [
        "の", "ん", "だけ", "ばかり", "ほど", "くらい", "ぐらい", "など", "かも", "もん", "ので", "のに", "なら", "だ", "で", "です",
    ]

    /// Stage 2 の純カタカナ断片結合ガードで次断片先頭として結合対象にする小書きカタカナ・長音記号。
    private static let smallKatakanaOrLongVowelStarts: Set<Character> = [
        "ァ", "ィ", "ゥ", "ェ", "ォ",
        "ャ", "ュ", "ョ", "ッ", "ヮ",
        "ヵ", "ヶ", "ー",
    ]

    /// S3 で残余先頭に孤立させない助詞文字集合。
    private static let strandedParticleStarts: Set<Character> = [
        "は", "も", "の", "を", "が", "に", "で", "へ", "と",
    ]

    /// スタック助詞の直後にひらがな開始で自然に接続する安全な自立語・指示詞・副詞プレフィックス。
    private static let safeHiraganaAfterStackedJoshiPrefixes: [String] = [
        "この", "その", "あの", "どの", "これ", "それ", "あれ", "どれ", "こちら", "そちら", "あちら",
        "どう", "まだ", "もう", "あまり", "よく", "なん", "なに", "ほか", "すべて", "ほぼ", "すぐ",
        "ただ", "なぜ", "いつ", "どこ", "だれ", "とても", "かなり", "さらに", "すでに", "かつて",
        "むしろ", "やはり", "おそらく", "もちろん", "いわゆる", "ほとんど", "もっとも", "しばしば",
        "なる", "なり", "なっ", "なれ", "なら", "ある", "あり", "あっ", "ない", "なく", "なかっ",
        "よる", "より", "よっ", "いく", "いか", "いっ", "いう", "いえ", "いわ",
        "でき", "する", "した", "して", "しな", "され", "お", "ご",
    ]
}
