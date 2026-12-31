import Darwin
import Foundation
import SumiFujiStorage
import Testing

@Suite("SumiFujiStorage（パス・設定 JSON・ユーザー辞書 TSV・インデックス）のテスト")
struct SumiFujiStorageTests {
    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - SumiFujiPaths

    @Test("SumiFujiPaths が Application Support 配下の既定パスとテスト用差し替えパスを正しく解決する")
    func resolvesDefaultAndCustomPaths() {
        let fakeHome = URL(fileURLWithPath: "/tmp/sumifuji-home-test", isDirectory: true)
        let defaultBase = SumiFujiPaths.defaultBaseDirectoryURL(homeDirectoryURL: fakeHome)
        let paths = SumiFujiPaths(baseDirectoryURL: defaultBase)

        #expect(paths.baseDirectoryURL.path == "/tmp/sumifuji-home-test/Library/Application Support/SumiFuji")
        #expect(paths.userDictionaryFileURL.lastPathComponent == "user_dictionary.tsv")
        #expect(paths.settingsFileURL.lastPathComponent == "settings.json")
        #expect(paths.modelsDirectoryURL.lastPathComponent == "Models")
    }

    // MARK: - SumiFujiSettings / SettingsStore

    @Test("SumiFujiSettings が欠損キーを安全に既定値へ補完デコードする")
    func decodesSettingsWithMissingKeysSafely() throws {
        let decoder = JSONDecoder()

        let emptyJSON = try decoder.decode(SumiFujiSettings.self, from: Data("{}".utf8))
        #expect(emptyJSON == .default)
        #expect(emptyJSON.schemaVersion == 1)
        #expect(emptyJSON.accessibilityContextEnabled == true)

        let onlyToggle = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(onlyToggle.schemaVersion == 1)
        #expect(onlyToggle.accessibilityContextEnabled == false)

        let invalidVersion = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"schemaVersion": 0}"#.utf8)
        )
        #expect(invalidVersion.schemaVersion == 1)
        #expect(invalidVersion.accessibilityContextEnabled == true)
        #expect(invalidVersion.inputMode == .romaji)
    }

    @Test("SumiFujiSettings の inputMode が正常値・欠損キー・不正値で安全にデコードおよび保存される")
    func decodesAndPersistsInputModeSafely() throws {
        let decoder = JSONDecoder()

        let kanaJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"inputMode": "kana", "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(kanaJSON.inputMode == .kana)
        #expect(kanaJSON.accessibilityContextEnabled == false)

        let romajiJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"inputMode": "romaji"}"#.utf8)
        )
        #expect(romajiJSON.inputMode == .romaji)

        // 未知文字列は他フィールドを壊さず .romaji へフォールバックする。
        let unknownMode = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"inputMode": "dvorak", "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(unknownMode.inputMode == .romaji)
        #expect(unknownMode.accessibilityContextEnabled == false)

        // 型不正（数値）も .romaji へフォールバックする。
        let wrongTypeMode = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"inputMode": 123, "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(wrongTypeMode.inputMode == .romaji)
        #expect(wrongTypeMode.accessibilityContextEnabled == false)

        // SettingsStore での永続化ラウンドトリップ。
        let tempDir = try makeTempDirectory(prefix: "sumifuji-settings-inputmode")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = SumiFujiPaths(baseDirectoryURL: tempDir)
        let store = SettingsStore(paths: paths)
        try store.save(SumiFujiSettings(accessibilityContextEnabled: true, inputMode: .kana))

        let reader = SettingsStore(paths: paths)
        #expect(reader.currentSettings().inputMode == .kana)
    }

    @Test("SumiFujiSettings の numberWidthMode が正常値・欠損キー・未知値・型不正で安全にデコードおよび保存される")
    func decodesAndPersistsNumberWidthModeSafely() throws {
        let decoder = JSONDecoder()

        // 欠損キーは .halfWidth 既定
        let missingKey = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"inputMode": "kana", "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(missingKey.numberWidthMode == .halfWidth)
        #expect(missingKey.inputMode == .kana)
        #expect(missingKey.accessibilityContextEnabled == false)

        // 正常値 fullWidth / halfWidth
        let fullWidthJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"numberWidthMode": "fullWidth", "inputMode": "romaji"}"#.utf8)
        )
        #expect(fullWidthJSON.numberWidthMode == .fullWidth)
        #expect(fullWidthJSON.inputMode == .romaji)

        let halfWidthJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"numberWidthMode": "halfWidth"}"#.utf8)
        )
        #expect(halfWidthJSON.numberWidthMode == .halfWidth)

        // 未知文字列は他フィールドを壊さず .halfWidth へフォールバック
        let unknownValue = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"numberWidthMode": "wide", "inputMode": "kana", "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(unknownValue.numberWidthMode == .halfWidth)
        #expect(unknownValue.inputMode == .kana)
        #expect(unknownValue.accessibilityContextEnabled == false)

        // 型不正（数値・真偽値）も他フィールドを壊さず .halfWidth へフォールバック
        let wrongTypeNumber = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"numberWidthMode": 123, "romajiCustomEnabled": false}"#.utf8)
        )
        #expect(wrongTypeNumber.numberWidthMode == .halfWidth)
        #expect(wrongTypeNumber.romajiCustomEnabled == false)

        let wrongTypeBool = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"numberWidthMode": true, "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(wrongTypeBool.numberWidthMode == .halfWidth)
        #expect(wrongTypeBool.accessibilityContextEnabled == false)

        // SettingsStore での永続化ラウンドトリップ
        let tempDir = try makeTempDirectory(prefix: "sumifuji-settings-numberwidth")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = SumiFujiPaths(baseDirectoryURL: tempDir)
        let store = SettingsStore(paths: paths)
        try store.save(
            SumiFujiSettings(
                accessibilityContextEnabled: false,
                inputMode: .romaji,
                romajiCustomEnabled: true,
                numberWidthMode: .fullWidth
            )
        )

        let reader = SettingsStore(paths: paths)
        #expect(reader.currentSettings().numberWidthMode == .fullWidth)
        #expect(reader.currentSettings().accessibilityContextEnabled == false)
    }

    @Test("SettingsStore が atomic 保存・破損 JSON フォールバック・メタデータ変更検知を正しく動作させる")
    func handlesSettingsSaveCorruptFallbackAndReload() throws {
        let tempDir = try makeTempDirectory(prefix: "sumifuji-settings-store")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = SumiFujiPaths(baseDirectoryURL: tempDir)
        let store = SettingsStore(paths: paths)

        // 未作成時は既定値を返し、自動作成しない。
        #expect(store.currentSettings() == .default)
        #expect(!FileManager.default.fileExists(atPath: paths.settingsFileURL.path))
        #expect(store.reloadIfChanged() == false)

        // atomic 保存後は即座にキャッシュ反映される。
        let disabled = SumiFujiSettings(schemaVersion: 1, accessibilityContextEnabled: false)
        try store.save(disabled)
        #expect(FileManager.default.fileExists(atPath: paths.settingsFileURL.path))
        #expect(store.currentSettings() == disabled)
        #expect(store.reloadIfChanged() == false)

        // 別インスタンスからの読み込みおよび外部書き換えの変更検知。
        let readerStore = SettingsStore(paths: paths)
        #expect(readerStore.currentSettings() == disabled)

        let reEnabled = SumiFujiSettings(schemaVersion: 1, accessibilityContextEnabled: true)
        try store.save(reEnabled)
        #expect(readerStore.reloadIfChanged() == true)
        #expect(readerStore.currentSettings() == reEnabled)

        // 破損 JSON はクラッシュせず既定値へフォールバックし、元ファイルを上書きしない。
        let brokenContent = "{broken json content"
        try SumiFujiAtomicFileWriter.write(Data(brokenContent.utf8), to: paths.settingsFileURL)
        #expect(readerStore.reloadIfChanged() == true)
        let corruptSnapshot = readerStore.currentSnapshot()
        #expect(corruptSnapshot.settings == .default)
        #expect(corruptSnapshot.didFallbackFromCorruptJSON == true)
        #expect(try String(contentsOf: paths.settingsFileURL, encoding: .utf8) == brokenContent)

        // ファイル削除時は既定値へ戻る。
        try FileManager.default.removeItem(at: paths.settingsFileURL)
        #expect(readerStore.reloadIfChanged() == true)
        #expect(readerStore.currentSnapshot().fileExists == false)
        #expect(readerStore.currentSettings() == .default)
    }

    // MARK: - 品詞マッピング

    @Test("UserDictionaryPartOfSpeech の全 9 品詞が仕様どおりの CID/MID にマッピングされ未知値は固有名詞になる")
    func mapsAllPartOfSpeechCIDAndMIDCorrectly() {
        let expected: [(String, UserDictionaryPartOfSpeech, Int, Int)] = [
            ("固有名詞", .properNoun, 1288, 501),
            ("名詞", .noun, 1285, 501),
            ("サ変名詞", .sahenNoun, 1283, 501),
            ("人名", .personName, 1289, 501),
            ("姓", .familyName, 1290, 344),
            ("名", .givenName, 1291, 370),
            ("組織", .organization, 1292, 378),
            ("地名", .placeName, 1293, 501),
            ("記号", .symbol, 5, 501),
        ]

        #expect(UserDictionaryPartOfSpeech.allCases.count == 9)
        for (raw, pos, cid, mid) in expected {
            #expect(UserDictionaryPartOfSpeech.parse(raw) == pos)
            #expect(pos.cid == cid)
            #expect(pos.mid == mid)
        }

        #expect(UserDictionaryPartOfSpeech.parse(nil) == .properNoun)
        #expect(UserDictionaryPartOfSpeech.parse("") == .properNoun)
        #expect(UserDictionaryPartOfSpeech.parse("   ") == .properNoun)
        #expect(UserDictionaryPartOfSpeech.parse("未知の品詞") == .properNoun)
    }

    // MARK: - バリデーション・TSV コーデック

    @Test("UserDictionaryEntry の読み・単語バリデーションと NFC 正規化が仕様どおりである")
    func validatesReadingsAndWordsStrictly() {
        // NFD（か + 結合濁点）は NFC の「が」に正規化されて受理される。
        let nfdReading = "か\u{3099}くせい"
        let nfdResult = UserDictionaryEntry.validated(reading: nfdReading, word: "学生テスト")
        if case .success(let entry) = nfdResult {
            #expect(entry.reading == "がくせい")
            #expect(entry.katakanaReading == "ガクセイ")
            #expect(entry.hiraganaReading == "がくせい")
        } else {
            Issue.record("NFD 読みは NFC 正規化されて受理されるべき")
        }

        // カタカナ・長音・中黒を含む 20 文字読みは受理される。
        let twentyChars = String(repeating: "ア", count: 18) + "ー・"
        if case .success(let entry) = UserDictionaryEntry.validated(reading: twentyChars, word: "長語") {
            #expect(entry.katakanaReading == twentyChars)
        } else {
            Issue.record("20 文字カタカナ読みは受理されるべき")
        }

        // 21 文字読み・ASCII 混入・漢字混入・空読みは拒否される。
        #expect(UserDictionaryEntry.validated(reading: "", word: "単語") == .failure(.emptyReading))
        #expect(
            UserDictionaryEntry.validated(reading: String(repeating: "あ", count: 21), word: "単語")
                == .failure(.readingTooLong(maxLength: 20))
        )
        #expect(UserDictionaryEntry.validated(reading: "abc", word: "単語") == .failure(.invalidReadingCharacter))
        #expect(UserDictionaryEntry.validated(reading: "漢字", word: "単語") == .failure(.invalidReadingCharacter))
        #expect(UserDictionaryEntry.validated(reading: "あ い", word: "単語") == .failure(.invalidReadingCharacter))

        // 単語の空文字・129 文字・制御文字・タブ・改行は拒否される。
        #expect(UserDictionaryEntry.validated(reading: "てすと", word: "") == .failure(.emptyWord))
        #expect(UserDictionaryEntry.validated(reading: "てすと", word: "   ") == .failure(.emptyWord))
        #expect(
            UserDictionaryEntry.validated(reading: "てすと", word: String(repeating: "漢", count: 129))
                == .failure(.wordTooLong(maxLength: 128))
        )
        #expect(UserDictionaryEntry.validated(reading: "てすと", word: "A\tB") == .failure(.invalidWordControlCharacter))
        #expect(UserDictionaryEntry.validated(reading: "てすと", word: "A\nB") == .failure(.invalidWordControlCharacter))
        #expect(UserDictionaryEntry.validated(reading: "てすと", word: "A\u{0007}B") == .failure(.invalidWordControlCharacter))
    }

    @Test("TSV パースが BOM・CRLF・コメント・品詞省略・先勝ち重複排除・同一読み複数語を正しく処理する")
    func parsesTSVWithBOMCRLFCommentsAndFirstWinsDedup() {
        let tsv = "\u{FEFF}# コメント行\r\n"
            + "\r\n"
            + "すみふじ\tSumiFuji\t固有名詞\tアプリ名\r\n"
            + "スミフジ\tSumiFuji\t名詞\t重複は無視されるべき\r\n"
            + "すみふじ\t墨富士\t名詞\r\n"
            + "さんぷる\tサンプル語\r\n"
            + "めいしょう\t未知品詞語\t謎の品詞\t備考\r\n"
            + "invalid_ascii\t不正読み行\r\n"
            + "読みだけの不正行\r\n"

        let parsed = UserDictionaryTSVCodec.parse(text: tsv)

        #expect(parsed.entries.count == 4)
        #expect(parsed.duplicateCount == 1)
        #expect(parsed.invalidLineCount == 2)
        #expect(parsed.truncatedByLimit == false)

        // 1 件目: 先勝ちで「固有名詞」と「アプリ名」が保持される。
        #expect(parsed.entries[0].katakanaReading == "スミフジ")
        #expect(parsed.entries[0].word == "SumiFuji")
        #expect(parsed.entries[0].partOfSpeech == .properNoun)
        #expect(parsed.entries[0].comment == "アプリ名")

        // 2 件目: 同一読み・別単語は許可される。
        #expect(parsed.entries[1].katakanaReading == "スミフジ")
        #expect(parsed.entries[1].word == "墨富士")
        #expect(parsed.entries[1].partOfSpeech == .noun)

        // 3 件目: 品詞省略時は既定の固有名詞。
        #expect(parsed.entries[2].word == "サンプル語")
        #expect(parsed.entries[2].partOfSpeech == .properNoun)

        // 4 件目: 未知品詞も既定の固有名詞。
        #expect(parsed.entries[3].word == "未知品詞語")
        #expect(parsed.entries[3].partOfSpeech == .properNoun)
        #expect(parsed.entries[3].comment == "備考")
    }

    @Test("UserDictionaryStore の追加・削除が既存コメント行を保持して UTF-8 BOM なし LF で atomic 保存する")
    func preservesCommentsOnAddAndRemoveWithoutAutoCreatingOnHotPath() throws {
        let tempDir = try makeTempDirectory(prefix: "sumifuji-userdict-store")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = SumiFujiPaths(baseDirectoryURL: tempDir)
        let store = UserDictionaryStore(paths: paths)

        // ホットパス（初期化・reloadIfChanged）ではファイルを自動作成しない。
        #expect(store.currentIndex().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.userDictionaryFileURL.path))
        #expect(store.reloadIfChanged() == false)
        #expect(!FileManager.default.fileExists(atPath: paths.userDictionaryFileURL.path))

        // 設定アプリ初回起動経路でのみテンプレート生成される。
        _ = try store.ensureTemplateFileExistsIfNeeded()
        #expect(FileManager.default.fileExists(atPath: paths.userDictionaryFileURL.path))
        let initialData = try Data(contentsOf: paths.userDictionaryFileURL)
        #expect(!initialData.starts(with: [0xEF, 0xBB, 0xBF]))
        let initialText = try #require(String(data: initialData, encoding: .utf8))
        #expect(initialText.contains("# SumiFuji ユーザー辞書"))
        #expect(!initialText.contains("\r"))

        // カスタムコメント行付きで追加・削除してもコメントが保持される。
        let customHeader = "# ユーザー独自コメント\n\n"
        try SumiFujiAtomicFileWriter.write(Data(customHeader.utf8), to: paths.userDictionaryFileURL)
        #expect(store.reloadIfChanged() == true)

        let added1 = try store.addEntry(reading: "やまだ", word: "山田太郎", partOfSpeech: .personName, comment: "同僚")
        _ = try store.addEntry(reading: "やまだ", word: "山田花子", partOfSpeech: .personName)

        // 同一 (katakanaReading, word) は重複エラーになる。
        #expect(throws: UserDictionaryValidationError.duplicateEntry) {
            try store.addEntry(reading: "ヤマダ", word: "山田太郎", partOfSpeech: .properNoun)
        }

        #expect(store.currentIndex().count == 2)
        let afterAddText = try String(contentsOf: paths.userDictionaryFileURL, encoding: .utf8)
        #expect(afterAddText.hasPrefix("# ユーザー独自コメント\n\n"))
        #expect(!afterAddText.contains("\r"))

        // 1 件削除してもコメント行と残りのエントリは保持される。
        let removed = try store.removeEntry(key: added1.identityKey)
        #expect(removed == true)
        #expect(store.currentIndex().count == 1)
        #expect(store.currentIndex().entries.first?.word == "山田花子")
        let afterRemoveText = try String(contentsOf: paths.userDictionaryFileURL, encoding: .utf8)
        #expect(afterRemoveText.hasPrefix("# ユーザー独自コメント\n\n"))
        #expect(!afterRemoveText.contains("山田太郎"))
        #expect(afterRemoveText.contains("山田花子"))
    }

    // MARK: - UserDictionaryIndex

    @Test("UserDictionaryIndex が部分一致スコープ絞込・完全一致優先・上限 32 件・同一読み順を正確に返す")
    func matchesScopedSubstringsWithExactPriorityAndCap() throws {
        var entries: [UserDictionaryEntry] = []
        for idx in 1...40 {
            let entry = try UserDictionaryEntry.validated(
                reading: "てすと",
                word: "候補\(idx)",
                partOfSpeech: .noun
            ).get()
            entries.append(entry)
        }
        let partialEntry = try UserDictionaryEntry.validated(
            reading: "てす",
            word: "部分語",
            partOfSpeech: .properNoun
        ).get()
        entries.append(partialEntry)

        let index = UserDictionaryIndex(entries: entries)

        // 不一致読みでは空配列。
        #expect(index.matchingEntries(forKatakanaReading: "キョウ", maxCount: 32).isEmpty)

        // 完全一致「テスト」が部分一致「テス」より優先され、最大 32 件に収まる。
        let matches = index.matchingEntries(forKatakanaReading: "テスト", maxCount: 32)
        #expect(matches.count == 32)
        #expect(matches.allSatisfy { $0.isExactMatch && $0.entry.katakanaReading == "テスト" })
        #expect(matches[0].sameReadingIndex == 0)
        #expect(matches[31].sameReadingIndex == 31)
    }

    // MARK: - UserDictionaryPrefillSanitizer（Step 4C-2）

    @Test("UserDictionaryPrefillSanitizer が空白トリム・NFC 正規化・制御文字・長文上限を厳格に判定する")
    func sanitizesPrefillSelectionTextStrictly() {
        // 通常語句と前後半角・全角スペースのトリム
        #expect(UserDictionaryPrefillSanitizer.sanitize("  テスト語句　 ") == "テスト語句")
        #expect(UserDictionaryPrefillSanitizer.sanitize("Word With Space") == "Word With Space")

        // NFD → NFC 正規化（が = か + U+3099）
        let nfd = "か\u{3099}っこう"
        #expect(UserDictionaryPrefillSanitizer.sanitize(nfd) == "がっこう")

        // 128 文字境界（128 は許可、129 は拒否）
        let exactly128 = String(repeating: "あ", count: 128)
        let over129 = String(repeating: "あ", count: 129)
        #expect(UserDictionaryPrefillSanitizer.sanitize(exactly128) == exactly128)
        #expect(UserDictionaryPrefillSanitizer.sanitize(over129) == nil)

        // 空文字・空白のみは拒否
        #expect(UserDictionaryPrefillSanitizer.sanitize(nil) == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("   　  ") == nil)

        // 改行・タブ・制御文字・Unicode 行区切りは前後でも中間でも拒否
        #expect(UserDictionaryPrefillSanitizer.sanitize("単語\n") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("\n単語") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("一行目\n二行目") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("単語\r") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("\t単語") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("単\t語") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("単\u{0000}語") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("単\u{007F}語") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("単\u{2028}語") == nil)
        #expect(UserDictionaryPrefillSanitizer.sanitize("単\u{2029}語") == nil)
    }

    // MARK: - UserDictionaryShortcutSetting（Step 4C-2）

    @Test("UserDictionaryShortcutSetting のバリデーション・正規化・単一修飾警告が仕様通り動作する")
    func validatesUserDictionaryShortcutSettings() throws {
        // 既定値
        let def = UserDictionaryShortcutSetting.defaultShortcut
        #expect(def.enabled == true)
        #expect(def.key == "d")
        #expect(def.modifiers == [.control, .shift])
        #expect(def.displaySymbols == "⌃⇧D")
        #expect(def.hasSingleModifierConflictWarning == false)

        // 大文字正規化・修飾キー重複排除と標準順（⌃⌥⇧⌘）
        let normalized = try UserDictionaryShortcutSetting.validate(
            key: "U",
            modifiers: [.command, .option, .shift, .option, .control],
            enabled: true
        ).get()
        #expect(normalized.key == "u")
        #expect(normalized.modifiers == [.control, .option, .shift, .command])
        #expect(normalized.displaySymbols == "⌃⌥⇧⌘U")
        #expect(normalized.hasSingleModifierConflictWarning == false)

        // 単一修飾（Option+D / Ctrl+1）は許可しつつ衝突注意フラグが立つ
        let optD = try UserDictionaryShortcutSetting.validate(key: "d", modifiers: [.option]).get()
        #expect(optD.displaySymbols == "⌥D")
        #expect(optD.hasSingleModifierConflictWarning == true)

        let ctrl1 = try UserDictionaryShortcutSetting.validate(key: "1", modifiers: [.control]).get()
        #expect(ctrl1.displaySymbols == "⌃1")
        #expect(ctrl1.hasSingleModifierConflictWarning == true)

        // Ctrl+Shift+J は種別変換（Ctrl+J 単体）と競合しないため許可
        let ctrlShiftJ = try UserDictionaryShortcutSetting.validate(
            key: "j",
            modifiers: [.control, .shift]
        ).get()
        #expect(ctrlShiftJ.displaySymbols == "⌃⇧J")

        // 拒否: 修飾なし / Shift のみ / Cmd のみ / Shift+Cmd のみ
        #expect(
            UserDictionaryShortcutSetting.validate(key: "d", modifiers: [])
                == .failure(.missingRequiredModifier)
        )
        #expect(
            UserDictionaryShortcutSetting.validate(key: "d", modifiers: [.shift])
                == .failure(.missingRequiredModifier)
        )
        #expect(
            UserDictionaryShortcutSetting.validate(key: "d", modifiers: [.command])
                == .failure(.missingRequiredModifier)
        )
        #expect(
            UserDictionaryShortcutSetting.validate(key: "d", modifiers: [.shift, .command])
                == .failure(.missingRequiredModifier)
        )

        // 拒否: SumiFuji 既定 Ctrl+J/K/L との競合
        for reserved in ["j", "k", "l", "J", "K", "L"] {
            #expect(
                UserDictionaryShortcutSetting.validate(key: reserved, modifiers: [.control])
                    == .failure(.conflictsWithSumiFujiBuiltin)
            )
        }

        // 拒否: 英数字以外のキー
        for invalidKey in ["", " ", "space", "enter", "f6", "!", "あ", "ab"] {
            #expect(
                UserDictionaryShortcutSetting.validate(key: invalidKey, modifiers: [.control, .shift])
                    == .failure(.invalidKey)
            )
        }
    }

    @Test("SumiFujiSettings の JSON デコードでショートカット欠損・明示無効化・不正値フォールバックを区別する")
    func decodesShortcutSettingsSafely() throws {
        let decoder = JSONDecoder()

        // 欠損キー → 既定値（enabled: true, Ctrl+Shift+D）
        let legacyJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"schemaVersion": 1, "accessibilityContextEnabled": false}"#.utf8)
        )
        #expect(legacyJSON.accessibilityContextEnabled == false)
        #expect(legacyJSON.userDictionaryShortcut == .defaultShortcut)

        // 明示的な無効化（enabled: false）は既定値に上書きされず保持される
        let disabledJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"userDictionaryShortcut": {"enabled": false, "key": "u", "modifiers": ["option"]}}"#.utf8)
        )
        #expect(disabledJSON.userDictionaryShortcut.enabled == false)
        #expect(disabledJSON.userDictionaryShortcut.key == "u")
        #expect(disabledJSON.userDictionaryShortcut.modifiers == [.option])

        // 手編集による危険な設定（Ctrl+J / 修飾なし）は enabled を維持しつつキーを安全な既定値へ戻す
        let unsafeJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"userDictionaryShortcut": {"enabled": true, "key": "j", "modifiers": ["control"]}}"#.utf8)
        )
        #expect(unsafeJSON.userDictionaryShortcut == .defaultShortcut)

        let unsafeDisabledJSON = try decoder.decode(
            SumiFujiSettings.self,
            from: Data(#"{"userDictionaryShortcut": {"enabled": false, "key": "space", "modifiers": []}}"#.utf8)
        )
        #expect(unsafeDisabledJSON.userDictionaryShortcut.enabled == false)
        #expect(unsafeDisabledJSON.userDictionaryShortcut.key == "d")
        #expect(unsafeDisabledJSON.userDictionaryShortcut.modifiers == [.control, .shift])

        // エンコード→デコードの往復
        let custom = try UserDictionaryShortcutSetting.validate(
            key: "k",
            modifiers: [.control, .option],
            enabled: true
        ).get()
        let settings = SumiFujiSettings(accessibilityContextEnabled: true, userDictionaryShortcut: custom)
        let encoded = try JSONEncoder().encode(settings)
        let roundTripped = try decoder.decode(SumiFujiSettings.self, from: encoded)
        #expect(roundTripped == settings)
    }

    // MARK: - SettingsLaunchIPC（Step 4C-2）

    @Test("SettingsLaunchIPC が 0600 権限・往復・ワンショット消費・クリア・TTL・ピア拒否・残骸復旧を正しく処理する")
    func verifiesLocalUnixDomainSocketIPC() throws {
        // sun_path (104 バイト上限) に確実に収まる短い一時ディレクトリを使用する。
        let shortID = String(UUID().uuidString.prefix(8))
        let ipcDir = URL(fileURLWithPath: "/tmp/sf-ipc-\(shortID)", isDirectory: true)
        let socketURL = ipcDir.appendingPathComponent("s.sock", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: ipcDir) }

        let server = SettingsLaunchIPCServer(
            socketURL: socketURL,
            ttlSeconds: 1.0,
            peerValidator: SettingsLaunchIPCServer.defaultUIDValidator
        )
        defer { server.stop() }

        #expect(server.start() == true)

        // ディレクトリ 0700・ソケットファイル 0600 を検証
        var dirStat = stat()
        #expect(ipcDir.path.withCString { lstat($0, &dirStat) } == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)

        var sockStat = stat()
        #expect(socketURL.path.withCString { lstat($0, &sockStat) } == 0)
        #expect((sockStat.st_mode & S_IFMT) == S_IFSOCK)
        #expect((sockStat.st_mode & 0o777) == 0o600)

        // 1. 正常往復＋ワンショット消費（2 回目は nil）
        server.setPendingIntent(.openUserDictionary(prefillWord: "  サンプル単語　"))
        let fetched = SettingsLaunchIPCClient.fetchLaunchIntent(socketURL: socketURL)
        #expect(fetched?.targetCategory == .userDictionary)
        #expect(fetched?.prefillWord == "サンプル単語")
        #expect(fetched?.focusReadingField == true)

        let secondFetch = SettingsLaunchIPCClient.fetchLaunchIntent(socketURL: socketURL)
        #expect(secondFetch == nil)

        // 2. 不適格文字列（改行含む）はサニタイズで nil になりつつタブ・フォーカス指示は維持される
        server.setPendingIntent(.openUserDictionary(prefillWord: "一行目\n二行目"))
        let sanitizedFetch = SettingsLaunchIPCClient.fetchLaunchIntent(socketURL: socketURL)
        #expect(sanitizedFetch?.targetCategory == .userDictionary)
        #expect(sanitizedFetch?.prefillWord == nil)
        #expect(sanitizedFetch?.focusReadingField == true)

        // 3. 通常起動用 clearPendingIntent 後は nil
        server.setPendingIntent(.openUserDictionary(prefillWord: "残骸"))
        server.clearPendingIntent()
        #expect(SettingsLaunchIPCClient.fetchLaunchIntent(socketURL: socketURL) == nil)

        // 4. TTL 失効後は nil
        let shortTTLServer = SettingsLaunchIPCServer(
            socketURL: ipcDir.appendingPathComponent("ttl.sock", isDirectory: false),
            ttlSeconds: 0.12,
            peerValidator: SettingsLaunchIPCServer.defaultUIDValidator
        )
        defer { shortTTLServer.stop() }
        #expect(shortTTLServer.start() == true)
        shortTTLServer.setPendingIntent(.openUserDictionary(prefillWord: "期限付き"))
        usleep(220_000)
        #expect(SettingsLaunchIPCClient.fetchLaunchIntent(socketURL: shortTTLServer.socketURL) == nil)

        // 5. ピア検証で拒否された場合はデータ未返却
        let rejectServer = SettingsLaunchIPCServer(
            socketURL: ipcDir.appendingPathComponent("rej.sock", isDirectory: false),
            ttlSeconds: 5.0,
            peerValidator: { _ in false }
        )
        defer { rejectServer.stop() }
        #expect(rejectServer.start() == true)
        rejectServer.setPendingIntent(.openUserDictionary(prefillWord: "秘密語句"))
        #expect(SettingsLaunchIPCClient.fetchLaunchIntent(socketURL: rejectServer.socketURL) == nil)

        // 6. ソケット残骸（stop せずに残った S_IFSOCK）からの安全な復旧
        let staleURL = ipcDir.appendingPathComponent("stale.sock", isDirectory: false)
        let rawFD = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(rawFD >= 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(staleURL.path.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cPtr in
                for i in 0..<bytes.count {
                    cPtr[i] = CChar(bitPattern: bytes[i])
                }
                cPtr[bytes.count] = 0
            }
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(rawFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        close(rawFD)
        #expect(bound == 0)

        let recoveredServer = SettingsLaunchIPCServer(
            socketURL: staleURL,
            ttlSeconds: 5.0,
            peerValidator: SettingsLaunchIPCServer.defaultUIDValidator
        )
        defer { recoveredServer.stop() }
        #expect(recoveredServer.start() == true)
        recoveredServer.setPendingIntent(.openUserDictionary(prefillWord: "復旧語句"))
        #expect(SettingsLaunchIPCClient.fetchLaunchIntent(socketURL: staleURL)?.prefillWord == "復旧語句")
    }
}
