import Testing
@testable import IMECore

@Suite("ローマ字変換バッファのテスト")
struct RomajiBufferTests {
    @Test("母音・清音・濁音・半濁音の基本変換")
    func basicKanaConversion() {
        var buffer = RomajiBuffer()
        #expect(buffer.append("aiueo") == "あいうえお")
        #expect(buffer.append("kakikukeko") == "かきくけこ")
        #expect(buffer.append("gagigugego") == "がぎぐげご")
        #expect(buffer.append("papipupepo") == "ぱぴぷぺぽ")
        #expect(buffer.isEmpty)
    }

    @Test("拗音・外来音・小書き文字の変換")
    func youonAndSmallKanaConversion() {
        var buffer = RomajiBuffer()
        #expect(buffer.append("kyakyukyo") == "きゃきゅきょ")
        #expect(buffer.append("fafifefo") == "ふぁふぃふぇふぉ")
        #expect(buffer.append("vavivuvevo") == "ゔぁゔぃゔゔぇゔぉ")
        #expect(buffer.append("thi") == "てぃ")
        #expect(buffer.append("dhi") == "でぃ")
        #expect(buffer.append("laxi") == "ぁぃ")
        #expect(buffer.append("ltuxtsu") == "っっ")
        #expect(buffer.append("lyaxyulyo") == "ゃゅょ")
        #expect(buffer.isEmpty)
    }

    @Test("異表記の統一変換")
    func alternativeSpellings() {
        var buffer = RomajiBuffer()
        #expect(buffer.append("sishi") == "しし")
        #expect(buffer.append("tichi") == "ちち")
        #expect(buffer.append("tutsu") == "つつ")
        #expect(buffer.append("hufu") == "ふふ")
        #expect(buffer.append("ziji") == "じじ")
        #expect(buffer.append("jazyajya") == "じゃじゃじゃ")
        #expect(buffer.append("chatyacya") == "ちゃちゃちゃ")
        #expect(buffer.isEmpty)
    }

    @Test("促音（同一子音の連続入力）")
    func sokuonConversion() {
        var buffer = RomajiBuffer()
        #expect(buffer.append("k") == "")
        #expect(buffer.pending == "k")
        #expect(buffer.append("k") == "っ")
        #expect(buffer.pending == "k")
        #expect(buffer.append("a") == "か")
        #expect(buffer.isEmpty)

        #expect(buffer.append("tta") == "った")
        #expect(buffer.append("sshi") == "っし")
        #expect(buffer.append("ccha") == "っちゃ")
        #expect(buffer.append("ttsu") == "っつ")

        // 3連続子音でも順次「っ」が出力され最後の1文字がバッファに残る
        #expect(buffer.append("kkk") == "っっ")
        #expect(buffer.pending == "k")
    }

    @Test("撥音 n / nn / n' および後続文字による確定タイミング")
    func hatsuonConversion() {
        var buffer = RomajiBuffer()
        // nn / n' / xn
        #expect(buffer.append("nn") == "ん")
        #expect(buffer.isEmpty)
        #expect(buffer.append("n'") == "ん")
        #expect(buffer.isEmpty)
        #expect(buffer.append("xn") == "ん")
        #expect(buffer.isEmpty)

        // n + 母音 / y はな行・にゃ行
        #expect(buffer.append("na") == "な")
        #expect(buffer.append("nya") == "にゃ")

        // n + その他子音は「ん」を確定して後続子音を保持
        #expect(buffer.append("n") == "")
        #expect(buffer.pending == "n")
        #expect(buffer.append("t") == "ん")
        #expect(buffer.pending == "t")
        #expect(buffer.append("a") == "た")
        #expect(buffer.isEmpty)

        // n + 記号
        #expect(buffer.append("n.") == "ん。")
        #expect(buffer.isEmpty)

        // 末尾 n の flush
        #expect(buffer.append("nihon") == "にほ")
        #expect(buffer.pending == "n")
        #expect(buffer.flush() == "ん")
        #expect(buffer.isEmpty)
    }

    @Test("句読点・長音・記号の変換")
    func punctuationConversion() {
        var buffer = RomajiBuffer()
        #expect(buffer.append("-,.[") == "ー、。「")
        #expect(buffer.append("]/") == "」・")
        #expect(buffer.isEmpty)
    }

    @Test("バッファ削除と定義外シーケンスの安全フォールバック")
    func deleteLastAndFallback() {
        var buffer = RomajiBuffer()
        #expect(buffer.append("sh") == "")
        #expect(buffer.pending == "sh")
        #expect(buffer.deleteLast() == true)
        #expect(buffer.pending == "s")
        #expect(buffer.deleteLast() == true)
        #expect(buffer.isEmpty)
        #expect(buffer.deleteLast() == false)

        // 定義外シーケンスは先頭文字を安全にフラッシュして継続する
        #expect(buffer.append("k.") == "k。")
        #expect(buffer.isEmpty)

        #expect(buffer.append("bka") == "bか")
        #expect(buffer.isEmpty)

        // n 以外の未変換子音は flush でそのまま残る
        #expect(buffer.append("k") == "")
        #expect(buffer.flush() == "k")
        #expect(buffer.isEmpty)
    }

    @Test("主要記号の全角・和文記号化および生ローマ字保持")
    func fullWidthAndJapaneseSymbolConversion() {
        let cases: [(Character, String, UInt32)] = [
            ("!", "！", 0xFF01),
            ("?", "？", 0xFF1F),
            ("(", "（", 0xFF08),
            (")", "）", 0xFF09),
            ("{", "｛", 0xFF5B),
            ("}", "｝", 0xFF5D),
            (":", "：", 0xFF1A),
            (";", "；", 0xFF1B),
            ("~", "\u{301C}", 0x301C),
            ("'", "\u{2019}", 0x2019),
            ("\"", "\u{201D}", 0x201D),
            ("\u{00A5}", "\u{FFE5}", 0xFFE5),
            ("\\", "\u{FF3C}", 0xFF3C),
            ("@", "＠", 0xFF20),
            ("#", "＃", 0xFF03),
            ("$", "＄", 0xFF04),
            ("%", "％", 0xFF05),
            ("&", "＆", 0xFF06),
            ("*", "＊", 0xFF0A),
            ("+", "＋", 0xFF0B),
            ("=", "＝", 0xFF1D),
            ("<", "＜", 0xFF1C),
            (">", "＞", 0xFF1E),
            ("^", "＾", 0xFF3E),
            ("_", "＿", 0xFF3F),
            ("`", "｀", 0xFF40),
            ("|", "｜", 0xFF5C),
        ]

        for (inputChar, expectedKana, expectedScalar) in cases {
            var buffer = RomajiBuffer()
            let units = buffer.appendWithUnits(inputChar)
            #expect(units == [RomajiOutputUnit(kana: expectedKana, romaji: String(inputChar))])
            #expect(units.first?.kana.unicodeScalars.first?.value == expectedScalar)
            #expect(buffer.isEmpty)
        }
    }

    @Test("n' 撥音維持と単独 ' および撥音直後の各種記号変換")
    func hatsuonApostrophePreservedAlongsideQuoteAndSymbols() {
        var buffer = RomajiBuffer()
        #expect(buffer.append("n'") == "ん")
        #expect(buffer.append("n'a") == "んあ")
        #expect(buffer.append("'") == "\u{2019}")
        #expect(buffer.append("a'") == "あ\u{2019}")
        #expect(buffer.append("nn'") == "ん\u{2019}")
        #expect(buffer.append("n!") == "ん！")
        #expect(buffer.append("n?") == "ん？")
        #expect(buffer.append("n\"") == "ん\u{201D}")
        #expect(buffer.append("n~") == "ん\u{301C}")
        #expect(buffer.append("n\u{00A5}") == "ん\u{FFE5}")
        #expect(buffer.append("n\\") == "ん＼")
        #expect(buffer.isEmpty)
    }

    @Test("数字 0-9 は既定半角・fullWidthNumbers テーブルで全角に変換され生ローマ字は半角を保持する")
    func numberWidthHalfAndFullInRomajiBuffer() {
        // 既定（半角）
        var halfBuffer = RomajiBuffer(table: .default)
        #expect(halfBuffer.append("0123456789") == "0123456789")
        #expect(halfBuffer.append("n0") == "ん0")
        #expect(halfBuffer.isEmpty)

        // 全角数字ベーステーブル
        var fullBuffer = RomajiBuffer(table: .fullWidthNumbers)
        let units = "0123456789".flatMap { fullBuffer.appendWithUnits($0) }
        #expect(units.map(\.kana).joined() == "０１２３４５６７８９")
        #expect(units.map(\.romaji).joined() == "0123456789")
        #expect(fullBuffer.append("n0") == "ん０")
        #expect(fullBuffer.isEmpty)
    }
}
