import CoreFoundation
import Foundation
import KotoTypeStorage
import Testing

@Suite("他 IME 辞書インポート・フォーマット自動判別・一括非破壊マージのテスト")
struct UserDictionaryImporterTests {
    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func encodeUTF16(_ text: String, bigEndian: Bool) throws -> Data {
        let bom: [UInt8] = bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE]
        let encoding: String.Encoding = bigEndian ? .utf16BigEndian : .utf16LittleEndian
        let body = try #require(text.data(using: encoding))
        var data = Data(bom)
        data.append(body)
        return data
    }

    private func encodeCP932(_ text: String) throws -> Data {
        let rawEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
        )
        let encoding = String.Encoding(rawValue: rawEncoding)
        return try #require(text.data(using: encoding))
    }

    // MARK: - 1. Google 日本語入力 (Mozc) TSV 形式

    @Test("Google 日本語入力 (Mozc) 形式の UTF-8 (BOM あり/なし)・CRLF・抑制単語スキップを正しく処理する")
    func parsesGoogleJapaneseInputTSV() throws {
        let body = [
            "ことたいぷ\tKotoType\t固有名詞\tアプリ名",
            "めーる\tuser@example.com\t短縮よみ\t連絡先\t補足メモ",
            "かおもじ\t(^_^)\t顔文字",
            "よみかた\t除外候補\t抑制単語\t変換しない",
            "けいよう\t素敵テスト\t形容詞\tフォールバック確認",
            "invalid_ascii\t不正読み\t名詞",
        ].joined(separator: "\r\n")

        // BOM なし UTF-8
        let plainData = Data(body.utf8)
        let plainResult = try UserDictionaryImporter.parse(data: plainData, fileName: "mozc.txt")
        #expect(plainResult.format == .googleJapaneseInput)
        #expect(plainResult.encoding == .utf8)
        #expect(plainResult.parsedEntries.count == 4)
        #expect(plainResult.suppressedWordCount == 1)
        #expect(plainResult.invalidCount == 2) // 抑制単語 1 + ASCII 読み 1

        #expect(plainResult.parsedEntries[0].entry.word == "KotoType")
        #expect(plainResult.parsedEntries[0].entry.partOfSpeech == .properNoun)
        #expect(plainResult.parsedEntries[0].usedUnknownPartOfSpeechFallback == false)

        #expect(plainResult.parsedEntries[1].entry.partOfSpeech == .properNoun)
        #expect(plainResult.parsedEntries[1].entry.comment == "連絡先 補足メモ")

        #expect(plainResult.parsedEntries[2].entry.partOfSpeech == .symbol)
        #expect(plainResult.parsedEntries[2].usedUnknownPartOfSpeechFallback == false)

        #expect(plainResult.parsedEntries[3].entry.partOfSpeech == .properNoun)
        #expect(plainResult.parsedEntries[3].usedUnknownPartOfSpeechFallback == true)

        // BOM あり UTF-8
        var bomData = Data([0xEF, 0xBB, 0xBF])
        bomData.append(plainData)
        let bomResult = try UserDictionaryImporter.parse(data: bomData, fileName: "mozc_bom.tsv")
        #expect(bomResult.format == .googleJapaneseInput)
        #expect(bomResult.encoding == .utf8WithBOM)
        #expect(bomResult.parsedEntries.count == 4)
        #expect(bomResult.parsedEntries[0].entry.reading == "ことたいぷ")
    }

    // MARK: - 2. Microsoft IME 形式 (UTF-16LE / UTF-16BE / UTF-8 / Shift_JIS)

    @Test("Microsoft IME 形式の ! ヘッダ・UTF-16LE/BE BOM・Shift_JIS (CP932) を自動判別して読み込む")
    func parsesMicrosoftIMEDictionariesAcrossEncodings() throws {
        let msIMEText = [
            "!Microsoft IME Dictionary Tool",
            "!Version:",
            "!Format:WORDLIST",
            "!Output File Name: sample.txt",
            "",
            "さんぷる\tサンプル語\t普通名詞\t一般語",
            "へんかん\t変換テスト\tさ変名詞",
            "ちめい\t架空市\t地名その他",
            "にこ\t(*'▽')\t顔文字",
        ].joined(separator: "\r\n")

        // UTF-16LE BOM
        let leData = try encodeUTF16(msIMEText, bigEndian: false)
        let leResult = try UserDictionaryImporter.parse(data: leData, fileName: "msime_le.txt")
        #expect(leResult.format == .microsoftIME)
        #expect(leResult.encoding == .utf16LE)
        #expect(leResult.parsedEntries.count == 4)
        #expect(leResult.invalidCount == 0)
        #expect(leResult.parsedEntries.map(\.entry.partOfSpeech) == [.noun, .sahenNoun, .placeName, .symbol])

        // UTF-16BE BOM
        let beData = try encodeUTF16(msIMEText, bigEndian: true)
        let beResult = try UserDictionaryImporter.parse(data: beData, fileName: "msime_be.txt")
        #expect(beResult.format == .microsoftIME)
        #expect(beResult.encoding == .utf16BE)
        #expect(beResult.parsedEntries.count == 4)

        // Shift_JIS (CP932) 条件付きフォールバック
        let sjisData = try encodeCP932(msIMEText)
        let sjisResult = try UserDictionaryImporter.parse(data: sjisData, fileName: "msime_sjis.txt")
        #expect(sjisResult.format == .microsoftIME)
        #expect(sjisResult.encoding == .shiftJIS)
        #expect(sjisResult.parsedEntries.count == 4)
        #expect(sjisResult.parsedEntries[0].entry.word == "サンプル語")

        // ヘッダなし Shift_JIS でも有効エントリが抽出できれば受理する
        let headerlessSJIS = try encodeCP932("てすと\t試験語\t名詞\r\n")
        let headerlessResult = try UserDictionaryImporter.parse(data: headerlessSJIS, fileName: "legacy.txt")
        #expect(headerlessResult.format == .microsoftIME)
        #expect(headerlessResult.encoding == .shiftJIS)
        #expect(headerlessResult.parsedEntries.count == 1)
    }

    // MARK: - 3. macOS テキスト辞書 / KotoType 形式

    @Test("macOS テキスト辞書 / KotoType 形式の # コメント・品詞省略を正しく処理し未知品詞フォールバックと区別する")
    func parsesKotoTypeAndMacOSTextDictionary() throws {
        let text = [
            "# KotoType / macOS テキスト辞書サンプル",
            "",
            "あぷり\tテストアプリ",
            "めいし\t普通語\t普通名詞",
            "ふくし\tすごくテスト\t副詞",
        ].joined(separator: "\n")

        let parsed = try UserDictionaryImporter.parse(data: Data(text.utf8), fileName: "macos_dict.tsv")
        #expect(parsed.format == .kotoTypeOrMacOSText)
        #expect(parsed.encoding == .utf8)
        #expect(parsed.parsedEntries.count == 3)
        #expect(parsed.invalidCount == 0)

        // 品詞省略は既定品詞だが未知品詞フォールバックではない
        #expect(parsed.parsedEntries[0].entry.partOfSpeech == .properNoun)
        #expect(parsed.parsedEntries[0].usedUnknownPartOfSpeechFallback == false)

        // 普通名詞は名詞へ明示マッピング
        #expect(parsed.parsedEntries[1].entry.partOfSpeech == .noun)
        #expect(parsed.parsedEntries[1].usedUnknownPartOfSpeechFallback == false)

        // 副詞は未知品詞フォールバックとしてカウント対象
        #expect(parsed.parsedEntries[2].entry.partOfSpeech == .properNoun)
        #expect(parsed.parsedEntries[2].usedUnknownPartOfSpeechFallback == true)

        let plan = UserDictionaryImporter.makePlan(
            from: parsed,
            sourceFileName: "macos_dict.tsv",
            existingText: nil
        )
        #expect(plan.fallbackPartOfSpeechCount == 1)
    }

    // MARK: - 4. macOS 標準ユーザ辞書 (.plist)

    @Test("macOS 標準ユーザ辞書 (.plist) の XML / Binary 双方と英字ショートカット除外を正しく処理する")
    func parsesMacOSUserDictionaryPlistXMLAndBinary() throws {
        let payload: [[String: Any]] = [
            ["shortcut": "ことたいぷ", "phrase": "KotoType"],
            ["shortcut": "カタカナ", "phrase": "全角カタカナ読み"],
            ["shortcut": "omw", "phrase": "On my way!"],
            ["shortcut": String(repeating: "あ", count: 21), "phrase": "読み超過"],
            ["shortcut": "せいぎょ", "phrase": "改行\n混入"],
            ["shortcut": "欠損確認"],
        ]

        // XML plist
        let xmlData = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        let xmlResult = try UserDictionaryImporter.parse(data: xmlData, fileName: "ユーザ辞書.plist")
        #expect(xmlResult.format == .macOSUserDictionaryPlist)
        #expect(xmlResult.encoding == .plistXML)
        #expect(xmlResult.parsedEntries.count == 2)
        #expect(xmlResult.invalidCount == 4)
        #expect(xmlResult.parsedEntries.allSatisfy { $0.entry.partOfSpeech == .properNoun })
        #expect(xmlResult.parsedEntries.allSatisfy { !$0.usedUnknownPartOfSpeechFallback })

        // Binary plist（拡張子 .txt にリネームされていてもマジックバイト bplist00 で自動判別）
        let binData = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        let binResult = try UserDictionaryImporter.parse(data: binData, fileName: "renamed.txt")
        #expect(binResult.format == .macOSUserDictionaryPlist)
        #expect(binResult.encoding == .plistBinary)
        #expect(binResult.parsedEntries.count == 2)
        #expect(binResult.invalidCount == 4)

        // 空配列 [] は 0 件の正常結果
        let emptyPlist = try PropertyListSerialization.data(fromPropertyList: [], format: .xml, options: 0)
        let emptyResult = try UserDictionaryImporter.parse(data: emptyPlist, fileName: "empty.plist")
        #expect(emptyResult.format == .macOSUserDictionaryPlist)
        #expect(emptyResult.parsedEntries.isEmpty)
        #expect(emptyResult.invalidCount == 0)

        // ルートが Dictionary の別用途 plist は構造エラー
        let dictPlist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleName": "Sample"],
            format: .xml,
            options: 0
        )
        #expect(throws: UserDictionaryImportError.unsupportedPlistStructure) {
            _ = try UserDictionaryImporter.parse(data: dictPlist, fileName: "Info.plist")
        }

        // 破損 plist は corruptedPlist エラー
        #expect(throws: UserDictionaryImportError.corruptedPlist) {
            _ = try UserDictionaryImporter.parse(data: Data("<plist><broken".utf8), fileName: "broken.plist")
        }
    }

    // MARK: - 5. 品詞マッピング表

    @Test("他 IME 主要品詞名が仕様どおり UserDictionaryPartOfSpeech へマッピングされる")
    func mapsThirdPartyPartOfSpeechAccurately() {
        let mappedCases: [(String, UserDictionaryPartOfSpeech)] = [
            ("固有名詞", .properNoun),
            ("短縮よみ", .properNoun),
            ("名詞", .noun),
            ("普通名詞", .noun),
            ("名詞形動", .noun),
            ("単漢字", .noun),
            ("サ変名詞", .sahenNoun),
            ("さ変名詞", .sahenNoun),
            ("名詞サ変", .sahenNoun),
            ("人名", .personName),
            ("姓", .familyName),
            ("名", .givenName),
            ("組織", .organization),
            ("団体", .organization),
            ("会社", .organization),
            ("地名", .placeName),
            ("地名その他", .placeName),
            ("記号", .symbol),
            ("顔文字", .symbol),
        ]

        for (raw, expected) in mappedCases {
            #expect(UserDictionaryImportPartOfSpeechMapper.resolve(raw) == .mapped(expected))
        }

        #expect(UserDictionaryImportPartOfSpeechMapper.resolve(nil) == .omittedDefault(.properNoun))
        #expect(UserDictionaryImportPartOfSpeechMapper.resolve("") == .omittedDefault(.properNoun))
        #expect(UserDictionaryImportPartOfSpeechMapper.resolve("   ") == .omittedDefault(.properNoun))
        #expect(UserDictionaryImportPartOfSpeechMapper.resolve("抑制単語") == .excluded)

        for unknown in ["形容詞", "副詞", "感動詞", "接続詞", "未知の品詞"] {
            #expect(UserDictionaryImportPartOfSpeechMapper.resolve(unknown) == .unknownFallback(.properNoun))
        }
    }

    // MARK: - 6. 重複判定・先勝ち・0 件理由表示

    @Test("既存重複（かな/カナ・NFD/NFC・品詞差含む）とファイル内重複が先勝ちで正確に集計される")
    func deduplicatesAgainstExistingAndWithinFileFirstWins() throws {
        let existingText = [
            "# 既存コメント",
            "がっこう\t学校テスト\t名詞",
            "ことたいぷ\tKotoType\t固有名詞",
        ].joined(separator: "\n") + "\n"

        let importText = [
            "か\u{3099}っこう\t学校テスト\t固有名詞", // NFD + 品詞違い → 既存重複
            "コトタイプ\tKotoType\t名詞",            // カタカナ違い → 既存重複
            "しんき\t新規単語\t名詞\t先勝ち",
            "シンキ\t新規単語\t固有名詞\t後発重複",     // ファイル内重複
            "しんき\t別単語\t名詞",                    // 同一読み・別単語は許可
        ].joined(separator: "\n")

        let parsed = try UserDictionaryImporter.parse(data: Data(importText.utf8), fileName: "import.tsv")
        let plan = UserDictionaryImporter.makePlan(
            from: parsed,
            sourceFileName: "import.tsv",
            existingText: existingText
        )

        #expect(plan.entriesToAdd.count == 2)
        #expect(plan.entriesToAdd[0].word == "新規単語")
        #expect(plan.entriesToAdd[0].partOfSpeech == .noun)
        #expect(plan.entriesToAdd[0].comment == "先勝ち")
        #expect(plan.entriesToAdd[1].word == "別単語")
        #expect(plan.existingDuplicateCount == 2)
        #expect(plan.inFileDuplicateCount == 1)
        #expect(plan.duplicateCount == 3)
        #expect(plan.canImport == true)
        #expect(plan.zeroImportReason == nil)

        // 全件既存重複のときは取り込み不可＋理由文あり
        let allDupText = "ことたいぷ\tKotoType\t名詞\n"
        let allDupParsed = try UserDictionaryImporter.parse(data: Data(allDupText.utf8), fileName: "dup.tsv")
        let allDupPlan = UserDictionaryImporter.makePlan(
            from: allDupParsed,
            sourceFileName: "dup.tsv",
            existingText: existingText
        )
        #expect(allDupPlan.canImport == false)
        #expect(allDupPlan.zeroImportReason?.contains("すでに登録済み") == true)
    }

    // MARK: - 7. 上限ガード（10,000 件 / 2 MB / 8 MB）

    @Test("10,000 件上限・2 MB 出力サイズ上限・8 MB 入力サイズ上限が安全に適用される")
    func enforcesEntryCountAndFileSizeLimits() throws {
        // 7-1. 10,000 件上限：既存 9,995 件＋新規 10 件 → 5 件採用・5 件切り捨て
        var existingLines: [String] = []
        existingLines.reserveCapacity(9_995)
        for i in 0..<9_995 {
            existingLines.append("てすと\t既存語\(i)\t名詞")
        }
        let existingText = existingLines.joined(separator: "\n") + "\n"

        var incomingEntries: [UserDictionaryImportParsedEntry] = []
        for i in 0..<10 {
            let entry = try UserDictionaryEntry.validated(
                reading: "しんき",
                word: "新規語\(i)",
                partOfSpeech: .properNoun
            ).get()
            incomingEntries.append(
                UserDictionaryImportParsedEntry(entry: entry, usedUnknownPartOfSpeechFallback: false)
            )
        }
        let parseResult = UserDictionaryImportParseResult(
            format: .googleJapaneseInput,
            encoding: .utf8,
            parsedEntries: incomingEntries
        )

        let plan = UserDictionaryImporter.makePlan(
            from: parseResult,
            sourceFileName: "bulk.tsv",
            existingText: existingText
        )
        #expect(plan.entriesToAdd.count == 5)
        #expect(plan.truncatedByEntryLimitCount == 5)
        #expect(plan.truncatedByFileSizeLimitCount == 0)

        // 7-2. 2 MB 出力サイズ上限：残り約 200 バイトの既存辞書へ 10 件追記すると収まる分だけ採用
        let fillerBytes = Int(UserDictionaryTSVCodec.maxFileSizeBytes) - 200
        let existingNear2MB = "# " + String(repeating: "a", count: fillerBytes - 3) + "\n"
        #expect(existingNear2MB.utf8.count == fillerBytes)

        let sizePlan = UserDictionaryImporter.makePlan(
            from: parseResult,
            sourceFileName: "size_edge.tsv",
            existingText: existingNear2MB
        )
        #expect(sizePlan.entriesToAdd.count > 0)
        #expect(sizePlan.entriesToAdd.count < 10)
        #expect(sizePlan.truncatedByFileSizeLimitCount == 10 - sizePlan.entriesToAdd.count)
        let merged = UserDictionaryTSVCodec.appendingEntries(sizePlan.entriesToAdd, to: existingNear2MB)
        #expect(UInt64(merged.utf8.count) <= UserDictionaryTSVCodec.maxFileSizeBytes)

        // 7-3. 8 MB 超インポート元ファイルは読み込み前にエラー拒否
        let oversizedData = Data(count: Int(UserDictionaryImporter.maxSourceFileSizeBytes) + 1)
        #expect(throws: UserDictionaryImportError.sourceFileSizeLimitExceeded(
            maxBytes: UserDictionaryImporter.maxSourceFileSizeBytes
        )) {
            _ = try UserDictionaryImporter.parse(data: oversizedData, fileName: "huge.tsv")
        }
    }

    // MARK: - 8. 異常系・バイナリ破損・一括非破壊マージと元ファイル不変性

    @Test("バイナリ破損・UTF-32 BOM・非通常ファイルを安全に拒否する")
    func rejectsCorruptBinaryUTF32AndDirectories() throws {
        // NUL 混入バイナリ
        let binaryData = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(throws: UserDictionaryImportError.unsupportedEncodingOrBinary) {
            _ = try UserDictionaryImporter.parse(data: binaryData, fileName: "image.txt")
        }

        // UTF-32LE BOM
        let utf32LE = Data([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00])
        #expect(throws: UserDictionaryImportError.unsupportedEncodingOrBinary) {
            _ = try UserDictionaryImporter.parse(data: utf32LE, fileName: "utf32.txt")
        }

        // 無意味な非 UTF-8 ランダムバイト（Shift_JIS ゲートで弾かれる）
        let randomHighBytes = Data([0x81, 0x40, 0xFE, 0xFD, 0xFC, 0x82, 0xA0])
        #expect(throws: UserDictionaryImportError.unsupportedEncodingOrBinary) {
            _ = try UserDictionaryImporter.parse(data: randomHighBytes, fileName: "garbage.txt")
        }

        // ディレクトリ URL
        let tempDir = try makeTempDirectory(prefix: "kototype-import-dir")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let paths = KotoTypePaths(baseDirectoryURL: tempDir)
        #expect(throws: UserDictionaryImportError.fileNotFoundOrNotRegularFile) {
            _ = try UserDictionaryImporter.analyzeFile(
                at: tempDir,
                existingDictionaryURL: paths.userDictionaryFileURL
            )
        }
    }

    @Test("UserDictionaryStore.appendEntries が既存コメント保持・1 回 atomic 保存・TOCTOU 再照合・元ファイル非変更・破損保護を満たす")
    func appendsEntriesAtomicallyWithoutMutatingSourceOrCorruptExistingFile() throws {
        let tempDir = try makeTempDirectory(prefix: "kototype-batch-import")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = KotoTypePaths(baseDirectoryURL: tempDir)
        let store = UserDictionaryStore(paths: paths)

        // 既存辞書にコメントと 1 エントリを用意（末尾改行なしでも安全に連結されること）
        let initialExisting = "# カスタムヘッダ\n\nやまだ\t既存語\t固有名詞"
        try KotoTypeAtomicFileWriter.write(Data(initialExisting.utf8), to: paths.userDictionaryFileURL)
        _ = store.forceReload()

        // インポート元ファイルを作成
        let sourceURL = tempDir.appendingPathComponent("source_mozc.txt", isDirectory: false)
        let sourceText = [
            "やまだ\t既存語\t名詞",          // 既存重複
            "あたらしい\t新語A\t固有名詞\tメモA",
            "つぎの\t新語B\t組織",
            "アオイ\t新語C\t短縮よみ",
        ].joined(separator: "\r\n")
        try Data(sourceText.utf8).write(to: sourceURL)

        let fingerprintBefore = try #require(FileFingerprint.capture(at: sourceURL))

        // 1. 事前解析（プレビュー計画）
        let plan = try UserDictionaryImporter.analyzeFile(
            at: sourceURL,
            existingDictionaryURL: paths.userDictionaryFileURL
        )
        #expect(plan.entriesToAdd.count == 3)
        #expect(plan.existingDuplicateCount == 1)

        // 2. TOCTOU シミュレーション：プレビュー後に外部から「新語A」が追記されたケース
        _ = try store.addEntry(reading: "あたらしい", word: "新語A", partOfSpeech: .noun)

        // 3. 計画エントリを一括追記 → 新語A は最新ディスク照合で重複スキップされ、新語B・新語C のみ追記
        let batchResult = try store.appendEntries(plan.entriesToAdd)
        #expect(batchResult.addedCount == 2)
        #expect(batchResult.skippedExistingDuplicateCount == 1)
        #expect(batchResult.addedEntries.map(\.word) == ["新語B", "新語C"])

        // 4. 保存ファイルはコメント保持・BOM なし UTF-8・LF 固定
        let savedData = try Data(contentsOf: paths.userDictionaryFileURL)
        #expect(!savedData.starts(with: [0xEF, 0xBB, 0xBF]))
        let savedText = try #require(String(data: savedData, encoding: .utf8))
        #expect(savedText.hasPrefix("# カスタムヘッダ\n\n"))
        #expect(!savedText.contains("\r"))
        #expect(savedText.hasSuffix("\n"))
        #expect(store.currentIndex().count == 4)

        // 5. インポート元ファイルは一切変更されていないこと
        let fingerprintAfter = try #require(FileFingerprint.capture(at: sourceURL))
        #expect(fingerprintAfter == fingerprintBefore)
        #expect(try Data(contentsOf: sourceURL) == Data(sourceText.utf8))

        // 6. 既存 user_dictionary.tsv が非 UTF-8 に破損している場合、appendEntries は上書き破壊せずエラーを投げる
        let brokenBytes = Data([0xFF, 0xFE, 0x80, 0x81])
        try KotoTypeAtomicFileWriter.write(brokenBytes, to: paths.userDictionaryFileURL)
        #expect(throws: UserDictionaryValidationError.unreadableExistingFile) {
            _ = try store.appendEntries(plan.entriesToAdd)
        }
        #expect(try Data(contentsOf: paths.userDictionaryFileURL) == brokenBytes)
    }
}
