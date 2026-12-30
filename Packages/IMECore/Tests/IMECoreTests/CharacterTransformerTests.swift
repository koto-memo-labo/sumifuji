import Testing
@testable import IMECore

@Suite("文字種変換（CharacterTransformer）のテスト")
struct CharacterTransformerTests {
    @Test("ひらがな・全角カタカナの相互変換（拗音・促音・長音・ゔ含む）")
    func hiraganaAndFullWidthKatakana() {
        #expect(CharacterTransformer.toFullWidthKatakana("きょうはヴゔー、。っ") == "キョウハヴヴー、。ッ")
        #expect(CharacterTransformer.toHiragana("キョウハヴー、。ッ") == "きょうはゔー、。っ")
    }

    @Test("半角カタカナ変換（濁点・半濁点の結合展開および長音・句読点・小書き含む）")
    func halfWidthKatakanaWithDakutenAndHandakuten() {
        #expect(CharacterTransformer.toHalfWidthKatakana("きょうは") == "ｷｮｳﾊ")
        #expect(CharacterTransformer.toHalfWidthKatakana("がぎぐげござじずぜぞだぢづでどばびぶべぼゔ") == "ｶﾞｷﾞｸﾞｹﾞｺﾞｻﾞｼﾞｽﾞｾﾞｿﾞﾀﾞﾁﾞﾂﾞﾃﾞﾄﾞﾊﾞﾋﾞﾌﾞﾍﾞﾎﾞｳﾞ")
        #expect(CharacterTransformer.toHalfWidthKatakana("ぱぴぷぺぽ") == "ﾊﾟﾋﾟﾌﾟﾍﾟﾎﾟ")
        #expect(CharacterTransformer.toHalfWidthKatakana("パーティー「きょう」、テスト。") == "ﾊﾟｰﾃｨｰ｢ｷｮｳ｣､ﾃｽﾄ｡")
        #expect(CharacterTransformer.toHalfWidthKatakana("っぁぃぅぇぉゃゅょ") == "ｯｧｨｩｪｫｬｭｮ")
    }

    @Test("全角英数・半角英数のケース変換と記号・スペース変換")
    func fullWidthAndHalfWidthAlphanumeric() {
        #expect(CharacterTransformer.toFullWidthAlphanumeric("kyouha", caseMode: .lowercase) == "ｋｙｏｕｈａ")
        #expect(CharacterTransformer.toFullWidthAlphanumeric("kyouha", caseMode: .uppercase) == "ＫＹＯＵＨＡ")
        #expect(CharacterTransformer.toFullWidthAlphanumeric("kyouha", caseMode: .capitalized) == "Ｋｙｏｕｈａ")
        #expect(CharacterTransformer.toFullWidthAlphanumeric("a-1!", caseMode: .lowercase) == "ａ－１！")

        #expect(CharacterTransformer.toHalfWidthAlphanumeric("ＫｙｏｕＨａ", caseMode: .lowercase) == "kyouha")
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("kyouha", caseMode: .uppercase) == "KYOUHA")
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("KYOUHA", caseMode: .capitalized) == "Kyouha")
    }

    @Test("英数ケース変換の .original 維持・空白区切りキャピタライズ・重複除去ローテーション")
    func originalCaseCapitalizationAndDeduplicatedCycle() {
        // .original は元の大小文字を維持し、全角入力も幅のみ正規化する
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("Apple", caseMode: .original) == "Apple")
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("iPhone", caseMode: .original) == "iPhone")
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("Ａｐｐｌｅ", caseMode: .original) == "Apple")
        #expect(CharacterTransformer.toFullWidthAlphanumeric("Apple", caseMode: .original) == "Ａｐｐｌｅ")
        #expect(CharacterTransformer.toFullWidthAlphanumeric("iPhone", caseMode: .original) == "ｉＰｈｏｎｅ")

        // .capitalized は単一語は先頭大文字、空白区切り複数語は各単語先頭大文字（記号直後は維持）
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("hello world", caseMode: .capitalized) == "Hello World")
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("  hello\tworld", caseMode: .capitalized) == "  Hello\tWorld")
        #expect(CharacterTransformer.toFullWidthAlphanumeric("hello world", caseMode: .capitalized) == "Ｈｅｌｌｏ　Ｗｏｒｌｄ")
        #expect(CharacterTransformer.toHalfWidthAlphanumeric("at@f[", caseMode: .capitalized) == "At@f[")

        // ヘルパー：指定回数連続押下した出力列を収集する
        func collectOutputs(_ raw: String, kind: TextTransformKind, presses: Int) -> [String] {
            var previous: ActiveTransform? = nil
            var outputs: [String] = []
            for _ in 0..<presses {
                let mode = CharacterTransformer.nextAlphanumericCaseMode(for: raw, kind: kind, after: previous)
                let out: String = (kind == .fullWidthAlphanumeric)
                    ? CharacterTransformer.toFullWidthAlphanumeric(raw, caseMode: mode)
                    : CharacterTransformer.toHalfWidthAlphanumeric(raw, caseMode: mode)
                outputs.append(out)
                previous = ActiveTransform(kind: kind, caseMode: mode)
            }
            return outputs
        }

        // Apple: Apple → apple → APPLE → Apple（3 状態循環）
        #expect(collectOutputs("Apple", kind: .halfWidthAlphanumeric, presses: 4) == ["Apple", "apple", "APPLE", "Apple"])
        #expect(collectOutputs("Apple", kind: .fullWidthAlphanumeric, presses: 4) == ["Ａｐｐｌｅ", "ａｐｐｌｅ", "ＡＰＰＬＥ", "Ａｐｐｌｅ"])

        // apple: apple → APPLE → Apple → apple（3 状態循環）
        #expect(collectOutputs("apple", kind: .halfWidthAlphanumeric, presses: 4) == ["apple", "APPLE", "Apple", "apple"])

        // APPLE: APPLE → apple → Apple → APPLE（3 状態循環）
        #expect(collectOutputs("APPLE", kind: .halfWidthAlphanumeric, presses: 4) == ["APPLE", "apple", "Apple", "APPLE"])

        // iPhone: iPhone → iphone → IPHONE → Iphone → iPhone（4 状態循環）
        #expect(collectOutputs("iPhone", kind: .halfWidthAlphanumeric, presses: 5) == ["iPhone", "iphone", "IPHONE", "Iphone", "iPhone"])
        #expect(collectOutputs("iPhone", kind: .fullWidthAlphanumeric, presses: 5) == ["ｉＰｈｏｎｅ", "ｉｐｈｏｎｅ", "ＩＰＨＯＮＥ", "Ｉｐｈｏｎｅ", "ｉＰｈｏｎｅ"])

        // 単一文字・英字なしでも同一文字列が連続しない
        #expect(collectOutputs("a", kind: .halfWidthAlphanumeric, presses: 3) == ["a", "A", "a"])
        #expect(collectOutputs("A", kind: .halfWidthAlphanumeric, presses: 3) == ["A", "a", "A"])
        #expect(CharacterTransformer.alphanumericCaseCycle(for: "123", kind: .halfWidthAlphanumeric) == [.original])
        #expect(collectOutputs("123", kind: .halfWidthAlphanumeric, presses: 2) == ["123", "123"])
    }
}
