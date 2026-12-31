import Foundation
import SumiFujiStorage
import Testing
@testable import IMECore

@Suite("ローマ字カスタム（ストレージ・テーブルオーバーレイ・最長一致・idle 境界反映）のテスト")
struct RomajiCustomTests {
    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeEntry(
        _ input: String,
        _ output: String,
        comment: String = ""
    ) throws -> RomajiCustomEntry {
        try RomajiCustomEntry.validated(input: input, output: output, comment: comment).get()
    }

    // MARK: - SumiFujiPaths / SumiFujiSettings 互換

    @Test("SumiFujiPaths に romaji_custom.tsv パスと分散通知名が定義されている")
    func resolvesRomajiCustomPathsAndNotification() {
        let fakeHome = URL(fileURLWithPath: "/tmp/sumifuji-romaji-home", isDirectory: true)
        let paths = SumiFujiPaths(baseDirectoryURL: SumiFujiPaths.defaultBaseDirectoryURL(homeDirectoryURL: fakeHome))

        #expect(SumiFujiPaths.romajiCustomFileName == "romaji_custom.tsv")
        #expect(paths.romajiCustomFileURL.lastPathComponent == "romaji_custom.tsv")
        #expect(paths.romajiCustomFileURL.path == "/tmp/sumifuji-romaji-home/Library/Application Support/SumiFuji/romaji_custom.tsv")
        #expect(
            SumiFujiIPCConstants.romajiCustomDidChangeNotification.rawValue
                == "io.github.koto-memo-labo.SumiFuji.romajiCustomDidChange"
        )
    }

    @Test("SumiFujiSettings の romajiCustomEnabled が欠損・型不正時も他フィールドを壊さず true へフォールバックする")
    func decodesAndPersistsRomajiCustomEnabledSafely() throws {
        let decoder = JSONDecoder()

        // 欠損キーは既定 true
        let missingKey = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"inputMode": "kana", "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(missingKey.romajiCustomEnabled == true)
        #expect(missingKey.inputMode == .kana)
        #expect(missingKey.accessibilityContextEnabled == false)

        // 明示 false
        let explicitFalse = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"romajiCustomEnabled": false, "inputMode": "romaji"}"#.utf8)
        )
        #expect(explicitFalse.romajiCustomEnabled == false)
        #expect(explicitFalse.inputMode == .romaji)

        // 型不正（文字列・数値）は他フィールドを壊さず true へフォールバック
        let wrongTypeString = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"romajiCustomEnabled": "false", "inputMode": "kana", "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(wrongTypeString.romajiCustomEnabled == true)
        #expect(wrongTypeString.inputMode == .kana)
        #expect(wrongTypeString.accessibilityContextEnabled == false)

        let wrongTypeNumber = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"romajiCustomEnabled": 0, "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(wrongTypeNumber.romajiCustomEnabled == true)
        #expect(wrongTypeNumber.accessibilityContextEnabled == false)

        // SettingsStore での永続化ラウンドトリップ（かな入力へ切り替えても romajiCustomEnabled は維持される）
        let tempDir = try makeTempDirectory(prefix: "sumifuji-settings-romaji")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = SumiFujiPaths(baseDirectoryURL: tempDir)
        let store = SettingsStore(paths: paths)
        try store.save(SumiFujiSettings(accessibilityContextEnabled: true, inputMode: .kana, romajiCustomEnabled: false))

        let reader = SettingsStore(paths: paths)
        #expect(reader.currentSettings().inputMode == .kana)
        #expect(reader.currentSettings().romajiCustomEnabled == false)
    }

    // MARK: - RomajiCustomEntry バリデーション

    @Test("RomajiCustomEntry の打鍵・出力・コメントの検証と正規化が仕様どおり動作する")
    func validatesRomajiCustomEntryRules() throws {
        // 正常系: 大文字 ASCII 小文字正規化・6 文字上限・記号打鍵・ひらがな/カタカナ/記号/漢字/英数字出力・NFC 正規化
        let upper = try makeEntry("ZH", "←", comment: "  左矢印\tメモ\n追記 ")
        #expect(upper.input == "zh")
        #expect(upper.output == "←")
        #expect(upper.comment == "左矢印 メモ 追記")

        let sixChars = try makeEntry("a1-_.!", "あア漢A1!")
        #expect(sixChars.input == "a1-_.!")
        #expect(sixChars.output == "あア漢A1!")

        // 非先頭の # は ASCII 印字文字として許可
        let nonLeadingHash = try makeEntry("a#", "＃")
        #expect(nonLeadingHash.input == "a#")

        // NFD の濁点分解文字列は NFC 正規化後 1 文字として受理される（16 文字境界も NFC 後で判定）
        let nfdGa = "\u{304B}\u{3099}" // か + 結合濁点
        let nfd16 = String(repeating: nfdGa, count: 16)
        let nfcEntry = try makeEntry("ga16", nfd16)
        #expect(nfcEntry.output.count == 16)
        #expect(nfcEntry.output == String(repeating: "が", count: 16))

        // 異常系: 打鍵
        #expect(RomajiCustomEntry.validated(input: "", output: "あ") == .failure(.emptyInput))
        #expect(RomajiCustomEntry.validated(input: "abcdefg", output: "あ") == .failure(.inputTooLong(maxLength: 6)))
        #expect(RomajiCustomEntry.validated(input: "#a", output: "あ") == .failure(.leadingHashNotAllowed))
        #expect(RomajiCustomEntry.validated(input: "#", output: "あ") == .failure(.leadingHashNotAllowed))
        #expect(RomajiCustomEntry.validated(input: "a b", output: "あ") == .failure(.invalidInputCharacter))
        #expect(RomajiCustomEntry.validated(input: "a\tb", output: "あ") == .failure(.invalidInputCharacter))
        #expect(RomajiCustomEntry.validated(input: "a\nb", output: "あ") == .failure(.invalidInputCharacter))
        #expect(RomajiCustomEntry.validated(input: "あ", output: "い") == .failure(.invalidInputCharacter))
        #expect(RomajiCustomEntry.validated(input: "\u{001F}", output: "あ") == .failure(.invalidInputCharacter))

        // 異常系: 出力
        #expect(RomajiCustomEntry.validated(input: "zh", output: "") == .failure(.emptyOutput))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "   ") == .failure(.emptyOutput))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "　") == .failure(.emptyOutput))
        #expect(RomajiCustomEntry.validated(input: "zh", output: String(repeating: "あ", count: 17)) == .failure(.outputTooLong(maxLength: 16)))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "あ\tい") == .failure(.invalidOutputControlCharacter))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "あ\nい") == .failure(.invalidOutputControlCharacter))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "あ\rい") == .failure(.invalidOutputControlCharacter))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "あ\u{2028}い") == .failure(.invalidOutputControlCharacter))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "あ\u{2029}い") == .failure(.invalidOutputControlCharacter))
        #expect(RomajiCustomEntry.validated(input: "zh", output: "あ\u{0000}い") == .failure(.invalidOutputControlCharacter))
    }

    // MARK: - RomajiCustomTSVCodec

    @Test("RomajiCustomTSVCodec が BOM・CRLF・CR・コメント保持・先勝ち重複排除・全クリアを正しく処理する")
    func codecHandlesBOMLineEndingsCommentsDeduplicationAndClearAll() throws {
        // BOM + CRLF + CR 混在 + コメント行 + 重複（大文字小文字差含む）+ 不正行
        let raw = "\u{FEFF}# ヘッダーコメント\r\n"
            + "\r\n"
            + "ZH\t←\t左矢印\r\n"
            + "zh\t≪\t重複は後勝ちせず無視\r"
            + "--\t—\tダッシュ\n"
            + "bad_line_without_tab\n"
            + "#badkey\tああ\n"
            + "zj\t↓\n"

        let parsed = RomajiCustomTSVCodec.parse(data: Data(raw.utf8))
        #expect(parsed.entries.count == 3)
        #expect(parsed.entries[0].input == "zh")
        #expect(parsed.entries[0].output == "←")
        #expect(parsed.entries[0].comment == "左矢印")
        #expect(parsed.entries[1].input == "--")
        #expect(parsed.entries[1].output == "—")
        #expect(parsed.entries[2].input == "zj")
        #expect(parsed.entries[2].output == "↓")
        #expect(parsed.duplicateCount == 1)
        // "#badkey\tああ" は先頭 '#' なのでコメント行扱い、タブなし 1 行が invalid
        #expect(parsed.invalidLineCount == 1)
        #expect(parsed.truncatedByLimit == false)

        // 追加・削除・全クリアでコメント行を保持し、BOM なし LF になること
        let appended = RomajiCustomTSVCodec.appendingEntry(
            try makeEntry("zk", "↑", comment: "上矢印"),
            to: raw
        )
        #expect(!appended.hasPrefix("\u{FEFF}"))
        #expect(!appended.contains("\r"))
        #expect(appended.contains("# ヘッダーコメント\n"))
        #expect(appended.contains("zk\t↑\t上矢印\n"))

        let afterRemove = RomajiCustomTSVCodec.removingEntry(input: "ZH", from: appended)
        #expect(afterRemove.removed == true)
        #expect(afterRemove.updatedText.contains("# ヘッダーコメント\n"))
        #expect(!afterRemove.updatedText.contains("ZH\t←"))
        #expect(!afterRemove.updatedText.contains("zh\t≪"))
        #expect(afterRemove.updatedText.contains("zk\t↑\t上矢印\n"))

        let afterClear = RomajiCustomTSVCodec.clearingAllEntries(from: afterRemove.updatedText)
        #expect(afterClear.removedCount > 0)
        #expect(afterClear.updatedText.contains("# ヘッダーコメント\n"))
        #expect(RomajiCustomTSVCodec.parse(text: afterClear.updatedText).entries.isEmpty)
    }

    @Test("RomajiCustomTSVCodec が 1,000 件上限・256 KB 上限を安全に強制する")
    func codecEnforcesEntryCountAndSizeLimits() {
        var lines: [String] = []
        lines.reserveCapacity(1_050)
        for index in 0..<1_050 {
            let key = String(format: "k%04d", index)
            lines.append("\(key)\tあ")
        }
        let text = lines.joined(separator: "\n") + "\n"
        let parsed = RomajiCustomTSVCodec.parse(text: text)
        #expect(parsed.entries.count == RomajiCustomTSVCodec.maxEntryCount)
        #expect(parsed.truncatedByLimit == true)

        // 256 KB 超過データは安全に空結果へフォールバック
        let oversized = Data(repeating: UInt8(ascii: "a"), count: Int(RomajiCustomTSVCodec.maxFileSizeBytes) + 1)
        let oversizedResult = RomajiCustomTSVCodec.parse(data: oversized)
        #expect(oversizedResult == .empty)
    }

    // MARK: - RomajiCustomStore

    @Test("RomajiCustomStore が未作成時に自動生成せず、追加・削除・全クリア・変更検知・世代番号を正しく管理する")
    func storeManagesLifecycleFingerprintAndGeneration() throws {
        let tempDir = try makeTempDirectory(prefix: "sumifuji-romaji-store")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = SumiFujiPaths(baseDirectoryURL: tempDir)
        let store = RomajiCustomStore(paths: paths)

        // 初期化および reloadIfChanged ではファイルを自動生成しない
        #expect(!FileManager.default.fileExists(atPath: paths.romajiCustomFileURL.path))
        #expect(store.currentEntries().isEmpty)
        let initialGeneration = store.currentGeneration()
        #expect(initialGeneration >= 1)
        #expect(store.reloadIfChanged() == false)
        #expect(store.currentGeneration() == initialGeneration)

        // 未作成時の clearAllEntries もファイルを生成しない
        #expect(try store.clearAllEntries() == 0)
        #expect(!FileManager.default.fileExists(atPath: paths.romajiCustomFileURL.path))

        // 初回 addEntry でテンプレート付きファイルを作成（BOM なし LF）
        let added = try store.addEntry(input: "ZH", output: "←", comment: "左矢印")
        #expect(added.input == "zh")
        #expect(FileManager.default.fileExists(atPath: paths.romajiCustomFileURL.path))
        let afterAddGen = store.currentGeneration()
        #expect(afterAddGen > initialGeneration)

        let rawData = try Data(contentsOf: paths.romajiCustomFileURL)
        #expect(!(rawData.count >= 3 && rawData[0] == 0xEF && rawData[1] == 0xBB && rawData[2] == 0xBF))
        let rawText = try #require(String(data: rawData, encoding: .utf8))
        #expect(!rawText.contains("\r"))
        #expect(rawText.contains("# SumiFuji ローマ字カスタムテーブル"))
        #expect(rawText.contains("zh\t←\t左矢印\n"))

        // 重複追加はエラー
        #expect(throws: RomajiCustomValidationError.duplicateInput) {
            _ = try store.addEntry(input: "zh", output: "≪")
        }

        // 別ストアからの変更を (mtime, size, inode) で検知し世代番号が上がる
        let watcherStore = RomajiCustomStore(paths: paths)
        let watcherGen1 = watcherStore.currentGeneration()
        #expect(watcherStore.currentEntries().count == 1)
        #expect(watcherStore.reloadIfChanged() == false)

        _ = try store.addEntry(input: "zj", output: "↓", comment: "下矢印")
        #expect(watcherStore.reloadIfChanged() == true)
        #expect(watcherStore.currentGeneration() > watcherGen1)
        #expect(watcherStore.currentEntries().count == 2)

        // 個別削除・全クリア後もコメント行は保持される
        #expect(try store.removeEntry(input: "zh") == true)
        #expect(store.currentEntries().map(\.input) == ["zj"])

        let clearedCount = try store.clearAllEntries()
        #expect(clearedCount == 1)
        #expect(store.currentEntries().isEmpty)
        let afterClearText = try String(contentsOf: paths.romajiCustomFileURL, encoding: .utf8)
        #expect(afterClearText.contains("# SumiFuji ローマ字カスタムテーブル"))
    }

    @Test("RomajiCustomStore が破損 UTF-8 や 256 KB 超過ファイルでもクラッシュせず安全にフォールバックする")
    func storeHandlesCorruptAndOversizedFilesSafely() throws {
        let tempDir = try makeTempDirectory(prefix: "sumifuji-romaji-corrupt")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = SumiFujiPaths(baseDirectoryURL: tempDir)

        // 不正 UTF-8 バイト列
        let invalidUTF8 = Data([0xFF, 0xFE, 0x80, 0x81])
        try SumiFujiAtomicFileWriter.write(invalidUTF8, to: paths.romajiCustomFileURL)

        let store = RomajiCustomStore(paths: paths)
        let corruptSnapshot = store.currentLoadResult()
        #expect(corruptSnapshot.fileExists == true)
        #expect(corruptSnapshot.didFailToDecodeUTF8 == true)
        #expect(corruptSnapshot.entries.isEmpty)

        // 256 KB 超過ファイル
        let oversized = Data(repeating: UInt8(ascii: "x"), count: Int(RomajiCustomTSVCodec.maxFileSizeBytes) + 64)
        try SumiFujiAtomicFileWriter.write(oversized, to: paths.romajiCustomFileURL)

        #expect(store.reloadIfChanged() == true)
        let oversizedSnapshot = store.currentLoadResult()
        #expect(oversizedSnapshot.fileExists == true)
        #expect(oversizedSnapshot.exceededFileSizeLimit == true)
        #expect(oversizedSnapshot.entries.isEmpty)

        // 超過ファイルに対する addEntry は fileSizeLimitExceeded を返す
        #expect(throws: RomajiCustomValidationError.fileSizeLimitExceeded(maxBytes: RomajiCustomTSVCodec.maxFileSizeBytes)) {
            _ = try store.addEntry(input: "zh", output: "←")
        }
    }

    // MARK: - RomajiRuleTable オーバーレイ・デフォルト 100% 一致

    @Test("無効または空エントリ時は .default を返し、既存デフォルト挙動と 100% 一致する")
    func disabledOrEmptyMatchesDefaultBehavior100Percent() throws {
        let customEntries = [
            try makeEntry("zh", "←"),
            try makeEntry("--", "—"),
            try makeEntry("ka", "ヵ"),
        ]

        let disabledTable = RomajiRuleTable.overlaying(customEntries: customEntries, enabled: false)
        let emptyTable = RomajiRuleTable.overlaying(customEntries: [], enabled: true)

        #expect(disabledTable == .default)
        #expect(disabledTable.isDefault == true)
        #expect(emptyTable == .default)
        #expect(emptyTable.isDefault == true)
        #expect(disabledTable.entries == RomajiTable.entries)
        #expect(disabledTable.validPrefixes == RomajiTable.validPrefixes)

        // 全デフォルトエントリおよび代表的な複合入力（促音・撥音・記号・定義外フォールバック）を網羅比較
        let testInputs = Array(RomajiTable.entries.keys).sorted() + [
            "kyouhaiitenkidesune.",
            "nippon",
            "nihon",
            "n'a",
            "ntak",
            "kkattasshi",
            "bka",
            "k.",
            "-,.[a]/",
            "sh",
        ]

        for input in testInputs {
            var defaultBuf = RomajiBuffer(table: .default)
            var disabledBuf = RomajiBuffer(table: disabledTable)
            var emptyBuf = RomajiBuffer(table: emptyTable)

            let defaultOut = defaultBuf.append(input) + defaultBuf.flush()
            let disabledOut = disabledBuf.append(input) + disabledBuf.flush()
            let emptyOut = emptyBuf.append(input) + emptyBuf.flush()

            #expect(disabledOut == defaultOut)
            #expect(emptyOut == defaultOut)
        }
    }

    @Test("オーバーレイで新規ルール追加および既存ルール上書きが正しく機能する")
    func overlayAddsNewRulesAndOverridesDefaults() throws {
        let table = RomajiRuleTable.overlaying(
            customEntries: [
                try makeEntry("zh", "←"),
                try makeEntry("zj", "↓"),
                try makeEntry("zk", "↑"),
                try makeEntry("zl", "→"),
                try makeEntry(",", "，"), // 既存上書き
                try makeEntry(".", "．"), // 既存上書き
                try makeEntry("zh", "無視される後発重複"), // 先勝ち
            ],
            enabled: true
        )

        #expect(table.isDefault == false)
        var buffer = RomajiBuffer(table: table)
        #expect(buffer.append("zhzjzkzl") == "←↓↑→")
        #expect(buffer.append("a,i.") == "あ，い．")
        // 上書きしていないデフォルトルールは維持される
        #expect(buffer.append("za") == "ざ")
        #expect(buffer.append("kyou") == "きょう")
        #expect(buffer.isEmpty)
    }

    // MARK: - プレフィックス衝突・最長一致バックトラック・flushUnit()

    @Test("プレフィックス衝突: '-' と '--' の待機・確定・バックトラック・flushUnit() が正しく動作する")
    func prefixCollisionDashAndDoubleDash() throws {
        let table = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("--", "—")],
            enabled: true
        )
        #expect(table.entries["-"] == "ー")
        #expect(table.entries["--"] == "—")
        #expect(table.validPrefixes.contains("-"))

        // '-' 単打はプレフィックス待機、2 打目 '-' で '—' が確定
        var buf1 = RomajiBuffer(table: table)
        #expect(buf1.append("-") == "")
        #expect(buf1.pending == "-")
        #expect(buf1.append("-") == "—")
        #expect(buf1.isEmpty)

        // '-' の後に 'a' を打つと最長一致プレフィックス '-' ('ー') を確定して 'a' ('あ') も確定
        var buf2 = RomajiBuffer(table: table)
        #expect(buf2.append("-a") == "ーあ")
        #expect(buf2.isEmpty)

        // '-' 待機中に flushUnit() するとテーブル照合で 'ー' を確定
        var buf3 = RomajiBuffer(table: table)
        #expect(buf3.append("-") == "")
        let flushed = buf3.flushUnit()
        #expect(flushed == RomajiOutputUnit(kana: "ー", romaji: "-"))
        #expect(buf3.isEmpty)
    }

    @Test("プレフィックス衝突: 'ca' と 'can' の待機・確定・バックトラック・flushUnit() が正しく動作する")
    func prefixCollisionCaAndCan() throws {
        let table = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("can", "きゃん")],
            enabled: true
        )
        #expect(table.entries["ca"] == "か")
        #expect(table.entries["can"] == "きゃん")
        #expect(table.validPrefixes.contains("ca"))

        // 'ca' で待機 → 'n' で 'きゃん'
        var buf1 = RomajiBuffer(table: table)
        #expect(buf1.append("ca") == "")
        #expect(buf1.pending == "ca")
        #expect(buf1.append("n") == "きゃん")
        #expect(buf1.isEmpty)

        // 'ca' で待機 → 'k' で 'か' を確定しつつ 'k' を保持 → 'i' で 'き'
        var buf2 = RomajiBuffer(table: table)
        #expect(buf2.append("cak") == "か")
        #expect(buf2.pending == "k")
        #expect(buf2.append("i") == "き")
        #expect(buf2.isEmpty)

        // 'ca' で待機中に flushUnit() → テーブル照合で 'か'
        var buf3 = RomajiBuffer(table: table)
        #expect(buf3.append("ca") == "")
        #expect(buf3.flushUnit() == RomajiOutputUnit(kana: "か", romaji: "ca"))
        #expect(buf3.isEmpty)
    }

    @Test("単一子音カスタムルール（例: 'z' → 'ず'）と多段拡張（'a' + 'abc'）の解決と flushUnit()")
    func singleConsonantCustomAndMultiStepExtension() throws {
        let singleConsonantTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("z", "ず")],
            enabled: true
        )

        var buf = RomajiBuffer(table: singleConsonantTable)
        // 'z' は 'za' 等のプレフィックスでもあるため待機
        #expect(buf.append("z") == "")
        #expect(buf.pending == "z")
        // 'a' を続けると既存の 'za' ('ざ') が優先確定
        #expect(buf.append("a") == "ざ")
        #expect(buf.isEmpty)
        // 'z' + 't' → 'z' ('ず') が確定し 't' が残る
        #expect(buf.append("zt") == "ず")
        #expect(buf.pending == "t")
        #expect(buf.append("a") == "た")
        // 'z' + 'z' → 最長一致プレフィックス 'z' が促音ルールより先に確定し、2 文字目 'z' が残る
        #expect(buf.append("zz") == "ず")
        #expect(buf.pending == "z")
        // flushUnit() で残り 'z' がテーブル照合され 'ず' になる
        #expect(buf.flushUnit() == RomajiOutputUnit(kana: "ず", romaji: "z"))
        #expect(buf.isEmpty)

        // 多段拡張: 'a' ('あ') と 'abc' ('あいう') がある状態で 'ab' → 'd' や 'ab' → flushUnit()
        let multiStepTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("abc", "あいう")],
            enabled: true
        )
        var multi1 = RomajiBuffer(table: multiStepTable)
        #expect(multi1.append("ab") == "")
        #expect(multi1.pending == "ab")
        #expect(multi1.append("c") == "あいう")

        var multi2 = RomajiBuffer(table: multiStepTable)
        #expect(multi2.append("abd") == "あb")
        #expect(multi2.pending == "d")

        var multi3 = RomajiBuffer(table: multiStepTable)
        #expect(multi3.append("ab") == "")
        #expect(multi3.flushUnit() == RomajiOutputUnit(kana: "あb", romaji: "ab"))
        #expect(multi3.isEmpty)
    }

    @Test("撥音 n および促音ルールとカスタムルールの相互作用が正しく動作する")
    func interactionsWithHatsuonAndSokuon() throws {
        // 1. 'nn' を拡張する 'nna' → 'んな'
        let nnaTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("nna", "んな")],
            enabled: true
        )
        var nnaBuf = RomajiBuffer(table: nnaTable)
        #expect(nnaBuf.append("nn") == "")
        #expect(nnaBuf.pending == "nn")
        #expect(nnaBuf.append("a") == "んな")
        #expect(nnaBuf.append("nnt") == "ん")
        #expect(nnaBuf.pending == "t")
        #expect(nnaBuf.append("a") == "た")

        // 2. 'ntk' → 'んとく' がある場合、'nta' は撥音ルールで 'んた' へ安全にバックトラックする
        let ntkTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("ntk", "んとく")],
            enabled: true
        )
        var ntkBuf = RomajiBuffer(table: ntkTable)
        #expect(ntkBuf.append("ntk") == "んとく")
        #expect(ntkBuf.append("nta") == "んた")
        #expect(ntkBuf.isEmpty)

        // 3. 'tt' → 'っと' で促音パターンを上書き
        let ttTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("tt", "っと")],
            enabled: true
        )
        var ttBuf = RomajiBuffer(table: ttTable)
        #expect(ttBuf.append("tt") == "っと")
        #expect(ttBuf.isEmpty)

        // 4. 'ttk' → 'っとく' がある場合、'tta' は促音ルールで 'った' へ安全にバックトラックする
        let ttkTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("ttk", "っとく")],
            enabled: true
        )
        var ttkBuf = RomajiBuffer(table: ttkTable)
        #expect(ttkBuf.append("ttk") == "っとく")
        #expect(ttkBuf.append("tta") == "った")
        #expect(ttkBuf.isEmpty)

        // 5. 単一 'n' をカスタム上書きした場合、flushUnit() でもカスタム出力が優先される
        let customNTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("n", "ぬ")],
            enabled: true
        )
        var customNBuf = RomajiBuffer(table: customNTable)
        #expect(customNBuf.append("na") == "な")
        #expect(customNBuf.append("n") == "")
        #expect(customNBuf.flushUnit() == RomajiOutputUnit(kana: "ぬ", romaji: "n"))
    }

    // MARK: - InputStateMachine の idle 境界反映

    @Test("InputConfiguration(settings:romajiTable:) は romajiCustomEnabled == false で強制的に .default を使う")
    func inputConfigurationRespectsRomajiCustomEnabledFlag() throws {
        let customTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("zh", "←")],
            enabled: true
        )

        let enabledConfig = InputConfiguration(
            settings: SumiFujiSettings(inputMode: .romaji, romajiCustomEnabled: true),
            romajiTable: customTable
        )
        #expect(enabledConfig.romajiTable == customTable)

        let disabledConfig = InputConfiguration(
            settings: SumiFujiSettings(inputMode: .romaji, romajiCustomEnabled: false),
            romajiTable: customTable
        )
        #expect(disabledConfig.romajiTable == .default)
    }

    @Test("未確定・変換中にローマ字テーブルを更新しても現セッションを壊さず idle 境界で安全反映される")
    func defersRomajiTableUpdateUntilIdleBoundary() throws {
        let customTable = RomajiRuleTable.overlaying(
            customEntries: [
                try makeEntry("zh", "←"),
                try makeEntry("--", "—"),
            ],
            enabled: true
        )

        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .romaji, romajiTable: .default))

        // デフォルトテーブルで "z" 入力中（composingKana）
        _ = sm.handle(KeyEvent(key: .character("z")))
        #expect(sm.state.displayText == "z")

        // 途中でカスタムテーブルへ更新 → 現セッションは既定テーブルを維持
        sm.updateInputConfiguration(InputConfiguration(inputMode: .romaji, romajiTable: customTable))
        #expect(sm.inputConfiguration.romajiTable == .default)

        // "h" を打っても現セッションは既定テーブルのまま（"zh" はカスタム適用されず "zh" のフォールバック動作）
        _ = sm.handle(KeyEvent(key: .character("h")))
        #expect(sm.state.displayText == "zh")

        // Enter で確定 → idle 復帰と同時にカスタムテーブルが自動反映
        _ = sm.handle(KeyEvent(key: .enter))
        #expect(sm.state == .idle)
        #expect(sm.inputConfiguration.romajiTable == customTable)

        // 直後の入力から即座に "zh" → "←" と "--" → "—" が効く
        _ = sm.handle(KeyEvent(key: .character("z")))
        let zhAction = sm.handle(KeyEvent(key: .character("h")))
        #expect(zhAction == .handled([.updateMarkedText("←")]))

        _ = sm.handle(KeyEvent(key: .character("-")))
        #expect(sm.state.displayText == "←-")
        // プレフィックス待機 '-' のまま Enter で確定すると flushRomajiBuffer() がテーブル照合して 'ー' で確定
        let commitDash = sm.handle(KeyEvent(key: .enter))
        #expect(commitDash == .handled([.commitText("←ー")]))
        #expect(sm.state == .idle)

        // 変換中に既定テーブルへ戻す更新 → 変換中に次文字を入力すると確定後の新規入力から既定テーブルに戻る
        _ = sm.handle(KeyEvent(key: .character("z")))
        _ = sm.handle(KeyEvent(key: .character("h")))
        _ = sm.handle(KeyEvent(key: .space))
        sm.updateInputConfiguration(InputConfiguration(inputMode: .romaji, romajiTable: .default))
        #expect(sm.inputConfiguration.romajiTable == customTable)

        // 変換中から "-" を入力すると "←" を確定し、既定テーブルで即座に "ー" が出る（待機しない）
        let commitAndDash = sm.handle(KeyEvent(key: .character("-")))
        #expect(commitAndDash == .handled([.commitText("←"), .updateMarkedText("ー")]))
        #expect(sm.inputConfiguration.romajiTable == .default)
    }

    @Test("Esc・Backspace 全消去・reset() の idle 復帰でも保留中のローマ字テーブルが反映される")
    func appliesDeferredRomajiTableOnEscapeBackspaceAndReset() throws {
        let customTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("zh", "←")],
            enabled: true
        )
        let customConfig = InputConfiguration(inputMode: .romaji, romajiTable: customTable)

        // Esc 復帰
        var smEsc = InputStateMachine()
        _ = smEsc.handle(KeyEvent(key: .character("k")))
        smEsc.updateInputConfiguration(customConfig)
        _ = smEsc.handle(KeyEvent(key: .escape))
        #expect(smEsc.state == .idle)
        #expect(smEsc.inputConfiguration.romajiTable == customTable)

        // Backspace 全消去復帰
        var smBS = InputStateMachine()
        _ = smBS.handle(KeyEvent(key: .character("a")))
        smBS.updateInputConfiguration(customConfig)
        _ = smBS.handle(KeyEvent(key: .backspace))
        #expect(smBS.state == .idle)
        #expect(smBS.inputConfiguration.romajiTable == customTable)

        // reset() 復帰
        var smReset = InputStateMachine()
        _ = smReset.handle(KeyEvent(key: .character("A"), modifiers: .shift))
        smReset.updateInputConfiguration(customConfig)
        smReset.reset()
        #expect(smReset.state == .idle)
        #expect(smReset.inputConfiguration.romajiTable == customTable)
    }

    // MARK: - 数字幅設定との 3 層優先順位・複数打鍵拡張・idle 境界反映

    @Test("優先順位: romaji_custom.tsv > 数字幅設定 > 既定ローマ字テーブルが厳密に適用される")
    func priorityCustomOverNumberWidthOverDefaultTable() throws {
        let customEntries = [
            try makeEntry("1", "1"), // 全角数字設定を上書きして半角に戻す
            try makeEntry("2", "②"), // 全角数字設定を独自記号で上書き
            try makeEntry("!", "!"), // 既定全角記号を上書きして半角に戻す
            try makeEntry("~", "\u{FF5E}"), // 波ダッシュを全角チルダへ上書き
        ]

        // 1. fullWidth + カスタム有効: カスタムが数字幅・既定記号の双方を上書きし、未定義数字は全角のまま
        let fullWithCustom = RomajiRuleTable.overlaying(
            customEntries: customEntries,
            enabled: true,
            numberWidthMode: .fullWidth
        )
        var buf1 = RomajiBuffer(table: fullWithCustom)
        #expect(buf1.append("0123!~?") == "０1②３!\u{FF5E}？")
        #expect(buf1.isEmpty)

        // 2. fullWidth + カスタム無効: カスタムは無効化されるが数字幅（全角）は維持される
        let fullWithoutCustom = RomajiRuleTable.overlaying(
            customEntries: customEntries,
            enabled: false,
            numberWidthMode: .fullWidth
        )
        #expect(fullWithoutCustom == .fullWidthNumbers)
        var buf2 = RomajiBuffer(table: fullWithoutCustom)
        #expect(buf2.append("0123!~") == "０１２３！\u{301C}")
        #expect(buf2.isEmpty)

        // 3. halfWidth + カスタム有効: 2 のみカスタム、他数字は半角
        let halfWithCustom = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("2", "②")],
            enabled: true,
            numberWidthMode: .halfWidth
        )
        var buf3 = RomajiBuffer(table: halfWithCustom)
        #expect(buf3.append("123") == "1②3")
        #expect(buf3.isEmpty)
    }

    @Test("複数打鍵拡張: fullWidth + '10'→'十' および ''→'『' の待機・バックトラック・flushUnit()・n' 維持")
    func multiKeyExtensionOverFullWidthDigitsAndQuotes() throws {
        // 1. fullWidth + "10" → "十"
        let digitExtTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("10", "十")],
            enabled: true,
            numberWidthMode: .fullWidth
        )
        #expect(digitExtTable.entries["1"] == "１")
        #expect(digitExtTable.entries["10"] == "十")
        #expect(digitExtTable.validPrefixes.contains("1"))

        var d1 = RomajiBuffer(table: digitExtTable)
        #expect(d1.append("1") == "")
        #expect(d1.pending == "1")
        #expect(d1.append("0") == "十")
        #expect(d1.isEmpty)

        var d2 = RomajiBuffer(table: digitExtTable)
        #expect(d2.append("12") == "１２")
        #expect(d2.isEmpty)

        var d3 = RomajiBuffer(table: digitExtTable)
        #expect(d3.append("1") == "")
        #expect(d3.flushUnit() == RomajiOutputUnit(kana: "１", romaji: "1"))
        #expect(d3.isEmpty)

        // 2. "''" → "『" を追加しても n' → "ん" が維持され、単独 ' のバックトラック・flushUnit() も動作
        let quoteExtTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("''", "『")],
            enabled: true
        )
        var q1 = RomajiBuffer(table: quoteExtTable)
        #expect(q1.append("n'") == "ん")
        #expect(q1.append("''") == "『")
        #expect(q1.append("'a") == "\u{2019}あ")
        #expect(q1.append("'") == "")
        #expect(q1.flushUnit() == RomajiOutputUnit(kana: "\u{2019}", romaji: "'"))
        #expect(q1.isEmpty)
    }

    @Test("InputConfiguration(settings:romajiTable:) と InputStateMachine の idle 境界で numberWidthMode が安全反映される")
    func inputConfigurationAndIdleBoundaryForNumberWidthMode() throws {
        let customTable = RomajiRuleTable.overlaying(
            customEntries: [try makeEntry("1", "①")],
            enabled: true,
            numberWidthMode: .fullWidth
        )

        // romajiCustomEnabled == false でも numberWidthMode == .fullWidth は fullWidthNumbers を維持する
        let disabledCustomFullWidth = InputConfiguration(
            settings: SumiFujiSettings(
                inputMode: .romaji,
                romajiCustomEnabled: false,
                numberWidthMode: .fullWidth
            ),
            romajiTable: customTable
        )
        #expect(disabledCustomFullWidth.numberWidthMode == .fullWidth)
        #expect(disabledCustomFullWidth.romajiTable == .fullWidthNumbers)

        // 未確定中に numberWidthMode を halfWidth → fullWidth へ変更しても現セッションは維持され、idle 復帰で反映される
        var sm = InputStateMachine(inputConfiguration: InputConfiguration(inputMode: .romaji, numberWidthMode: .halfWidth))
        _ = sm.handle(KeyEvent(key: .character("1")))
        #expect(sm.state.displayText == "1")

        sm.updateInputConfiguration(InputConfiguration(inputMode: .romaji, numberWidthMode: .fullWidth))
        #expect(sm.inputConfiguration.numberWidthMode == .halfWidth)

        // 未確定セッション中は引き続き半角
        _ = sm.handle(KeyEvent(key: .character("2")))
        #expect(sm.state.displayText == "12")

        // Enter 確定 → idle 復帰で全角数字設定へ自動反映
        #expect(sm.handle(KeyEvent(key: .enter)) == .handled([.commitText("12")]))
        #expect(sm.state == .idle)
        #expect(sm.inputConfiguration.numberWidthMode == .fullWidth)

        // 次の入力から即座に全角数字
        #expect(sm.handle(KeyEvent(key: .character("3"))) == .handled([.updateMarkedText("３")]))
    }
}
