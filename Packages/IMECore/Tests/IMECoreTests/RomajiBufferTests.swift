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
}
