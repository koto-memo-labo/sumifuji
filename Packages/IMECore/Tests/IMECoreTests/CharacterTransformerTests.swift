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
}
