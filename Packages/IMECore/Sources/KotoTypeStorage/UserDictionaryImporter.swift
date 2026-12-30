import CoreFoundation
import Foundation

/// インポート元辞書から自動判別されたフォーマット種別。
public enum UserDictionaryImportFormat: Equatable, Hashable, Sendable {
    case googleJapaneseInput
    case microsoftIME
    case kotoTypeOrMacOSText
    case genericTSV
    case macOSUserDictionaryPlist

    /// プレビュー UI 表示用の日本語名称。
    public var displayName: String {
        switch self {
        case .googleJapaneseInput:
            return "Google 日本語入力 / Mozc 辞書 (TSV)"
        case .microsoftIME:
            return "Microsoft IME 辞書 (TSV)"
        case .kotoTypeOrMacOSText:
            return "KotoType / macOS テキスト辞書 (TSV)"
        case .genericTSV:
            return "TSV テキスト辞書"
        case .macOSUserDictionaryPlist:
            return "macOS ユーザ辞書 (.plist)"
        }
    }

    /// テキスト辞書形式か（文字コード表示の判定に使用）。
    public var isTextFormat: Bool {
        switch self {
        case .macOSUserDictionaryPlist:
            return false
        case .googleJapaneseInput, .microsoftIME, .kotoTypeOrMacOSText, .genericTSV:
            return true
        }
    }
}

/// インポート元ファイルから検出された文字コード／シリアライズ形式。
public enum UserDictionaryImportEncoding: Equatable, Hashable, Sendable {
    case utf8
    case utf8WithBOM
    case utf16LE
    case utf16BE
    case shiftJIS
    case plistXML
    case plistBinary

    /// プレビュー UI 表示用名称。
    public var displayName: String {
        switch self {
        case .utf8:
            return "UTF-8"
        case .utf8WithBOM:
            return "UTF-8 (BOM 付き)"
        case .utf16LE:
            return "UTF-16LE"
        case .utf16BE:
            return "UTF-16BE"
        case .shiftJIS:
            return "Shift_JIS (CP932)"
        case .plistXML:
            return "XML Property List"
        case .plistBinary:
            return "Binary Property List"
        }
    }
}

/// 他 IME 辞書インポート時の読み込み・解析エラー。
public enum UserDictionaryImportError: Error, Equatable, Sendable, LocalizedError {
    case fileNotFoundOrNotRegularFile
    case sourceFileSizeLimitExceeded(maxBytes: UInt64)
    case unreadableSourceFile
    case unsupportedEncodingOrBinary
    case corruptedPlist
    case unsupportedPlistStructure
    case existingDictionarySizeLimitExceeded(maxBytes: UInt64)
    case unreadableExistingDictionary

    public var errorDescription: String? {
        switch self {
        case .fileNotFoundOrNotRegularFile:
            return "選択されたファイルが見つからないか、通常のファイルではないため読み込めません。"
        case .sourceFileSizeLimitExceeded(let maxBytes):
            let megabytes = maxBytes / (1024 * 1024)
            return "インポート元ファイルがサイズ上限（\(megabytes) MB）を超えているため読み込めません。"
        case .unreadableSourceFile:
            return "選択されたファイルを読み込めませんでした。アクセス権限を確認してください。"
        case .unsupportedEncodingOrBinary:
            return "テキスト辞書として読み込めませんでした（非対応の文字コードまたはバイナリファイルの可能性があります）。"
        case .corruptedPlist:
            return "plist ファイルが破損しているか、正しい Property List 形式ではありません。"
        case .unsupportedPlistStructure:
            return "macOS 標準ユーザ辞書（shortcut / phrase 配列）形式の plist ではありません。"
        case .existingDictionarySizeLimitExceeded(let maxBytes):
            let megabytes = maxBytes / (1024 * 1024)
            return "現在の user_dictionary.tsv がサイズ上限（\(megabytes) MB）を超えているためインポートできません。"
        case .unreadableExistingDictionary:
            return "現在の user_dictionary.tsv を UTF-8 として読み込めないため、安全のためインポートを中止しました。"
        }
    }
}

/// 他 IME 品詞名の解決結果。
public enum UserDictionaryImportPartOfSpeechResolution: Equatable, Sendable {
    /// 既知の対応品詞へ明示マッピングされた。
    case mapped(UserDictionaryPartOfSpeech)
    /// 品詞列が省略または空文字だったため既定品詞を適用した。
    case omittedDefault(UserDictionaryPartOfSpeech)
    /// 未知の品詞名だったため既定品詞へフォールバックした。
    case unknownFallback(UserDictionaryPartOfSpeech)
    /// 変換抑止用途（例: Mozc `抑制単語`）のため取り込み対象外とする。
    case excluded
}

/// Google 日本語入力 (Mozc)・Microsoft IME・macOS テキスト辞書・KotoType の品詞名を
/// `UserDictionaryPartOfSpeech` へマッピングする純粋マッパー。
public enum UserDictionaryImportPartOfSpeechMapper {
    private static let mappingTable: [String: UserDictionaryPartOfSpeech] = [
        // 固有名詞・短縮よみ
        "固有名詞": .properNoun,
        "短縮よみ": .properNoun,

        // 名詞系
        "名詞": .noun,
        "普通名詞": .noun,
        "名詞形動": .noun,
        "形動名詞": .noun,
        "副詞的名詞": .noun,
        "単漢字": .noun,

        // サ変名詞系
        "サ変名詞": .sahenNoun,
        "さ変名詞": .sahenNoun,
        "名詞サ変": .sahenNoun,
        "ざ変名詞": .sahenNoun,
        "ザ変名詞": .sahenNoun,

        // 人名系
        "人名": .personName,
        "姓": .familyName,
        "人名姓": .familyName,
        "名": .givenName,
        "人名名": .givenName,

        // 組織・地名系
        "組織": .organization,
        "団体": .organization,
        "会社": .organization,
        "地名": .placeName,
        "地名その他": .placeName,

        // 記号・顔文字系
        "記号": .symbol,
        "顔文字": .symbol,
        "句読点": .symbol,
        "括弧開": .symbol,
        "括弧閉": .symbol,
    ]

    /// 入力された品詞文字列を解決する。
    public static func resolve(_ rawValue: String?) -> UserDictionaryImportPartOfSpeechResolution {
        guard let rawValue else {
            return .omittedDefault(.defaultValue)
        }
        let normalized = rawValue
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return .omittedDefault(.defaultValue)
        }
        if normalized == "抑制単語" {
            return .excluded
        }
        if let mapped = mappingTable[normalized] {
            return .mapped(mapped)
        }
        return .unknownFallback(.defaultValue)
    }
}

/// インポート元からバリデーション通過済みで抽出された 1 エントリと付帯メタ情報。
public struct UserDictionaryImportParsedEntry: Equatable, Sendable {
    public let entry: UserDictionaryEntry
    public let usedUnknownPartOfSpeechFallback: Bool

    public init(
        entry: UserDictionaryEntry,
        usedUnknownPartOfSpeechFallback: Bool
    ) {
        self.entry = entry
        self.usedUnknownPartOfSpeechFallback = usedUnknownPartOfSpeechFallback
    }
}

/// インポート元データの純粋パース結果（重複排除・上限適用前）。
public struct UserDictionaryImportParseResult: Equatable, Sendable {
    public let format: UserDictionaryImportFormat
    public let encoding: UserDictionaryImportEncoding
    public let parsedEntries: [UserDictionaryImportParsedEntry]
    /// 書式不正・読み/単語規約外・`抑制単語`・plist キー不備等によりスキップされた件数。
    public let invalidCount: Int
    /// Mozc `抑制単語` により除外された件数（`invalidCount` の内数）。
    public let suppressedWordCount: Int

    public var totalScannedRecordCount: Int {
        parsedEntries.count + invalidCount
    }

    public init(
        format: UserDictionaryImportFormat,
        encoding: UserDictionaryImportEncoding,
        parsedEntries: [UserDictionaryImportParsedEntry],
        invalidCount: Int = 0,
        suppressedWordCount: Int = 0
    ) {
        self.format = format
        self.encoding = encoding
        self.parsedEntries = parsedEntries
        self.invalidCount = invalidCount
        self.suppressedWordCount = suppressedWordCount
    }
}

/// 既存辞書との差分・上限適用まで完了した書き込み前のインポート計画（プレビュー確認用）。
public struct UserDictionaryImportPlan: Equatable, Sendable {
    /// プレビューに表示する先頭サンプルの上限件数。
    public static let samplePreviewLimit = 8

    public let sourceFileName: String
    public let format: UserDictionaryImportFormat
    public let encoding: UserDictionaryImportEncoding
    public let entriesToAdd: [UserDictionaryEntry]
    public let existingDuplicateCount: Int
    public let inFileDuplicateCount: Int
    public let invalidCount: Int
    public let suppressedWordCount: Int
    public let truncatedByEntryLimitCount: Int
    public let truncatedByFileSizeLimitCount: Int
    /// `entriesToAdd` のうち、未知の品詞名から既定品詞（`固有名詞`）へフォールバックした件数。
    public let fallbackPartOfSpeechCount: Int
    public let sampleEntries: [UserDictionaryEntry]
    public let totalScannedRecordCount: Int

    public var duplicateCount: Int {
        existingDuplicateCount + inFileDuplicateCount
    }

    public var truncatedByLimitCount: Int {
        truncatedByEntryLimitCount + truncatedByFileSizeLimitCount
    }

    public var canImport: Bool {
        !entriesToAdd.isEmpty
    }

    /// 取り込み予定が 0 件のときにユーザーへ提示する理由文。1 件以上ある場合は `nil`。
    public var zeroImportReason: String? {
        guard entriesToAdd.isEmpty else {
            return nil
        }
        if totalScannedRecordCount == 0 {
            return "ファイル内に取り込み対象のエントリが見つかりませんでした。"
        }
        if truncatedByLimitCount > 0 {
            if truncatedByFileSizeLimitCount > 0 && truncatedByEntryLimitCount == 0 {
                return "ユーザー辞書がサイズ上限（2 MB）に達しているため、これ以上追加できません。"
            }
            return "ユーザー辞書が上限（10,000 件 / 2 MB）に達しているため、これ以上追加できません。"
        }
        if duplicateCount > 0 && invalidCount == 0 {
            return "ファイル内の有効なエントリ（\(duplicateCount) 件）はすべてすでに登録済みです。"
        }
        if invalidCount > 0 && duplicateCount == 0 {
            if format == .macOSUserDictionaryPlist {
                return "読みの条件（ひらがな・全角カタカナ・「ー」「・」のみ 1〜20 文字）を満たすエントリがありませんでした（英字ショートカット等は対象外です）。"
            }
            return "読み・単語の書式条件（ひらがな・全角カタカナ 1〜20 文字など）を満たすエントリがありませんでした。"
        }
        return "新規に追加できるエントリがありませんでした（重複 \(duplicateCount) 件・書式対象外 \(invalidCount) 件）。"
    }

    public init(
        sourceFileName: String,
        format: UserDictionaryImportFormat,
        encoding: UserDictionaryImportEncoding,
        entriesToAdd: [UserDictionaryEntry],
        existingDuplicateCount: Int,
        inFileDuplicateCount: Int,
        invalidCount: Int,
        suppressedWordCount: Int,
        truncatedByEntryLimitCount: Int,
        truncatedByFileSizeLimitCount: Int,
        fallbackPartOfSpeechCount: Int,
        sampleEntries: [UserDictionaryEntry],
        totalScannedRecordCount: Int
    ) {
        self.sourceFileName = sourceFileName
        self.format = format
        self.encoding = encoding
        self.entriesToAdd = entriesToAdd
        self.existingDuplicateCount = existingDuplicateCount
        self.inFileDuplicateCount = inFileDuplicateCount
        self.invalidCount = invalidCount
        self.suppressedWordCount = suppressedWordCount
        self.truncatedByEntryLimitCount = truncatedByEntryLimitCount
        self.truncatedByFileSizeLimitCount = truncatedByFileSizeLimitCount
        self.fallbackPartOfSpeechCount = fallbackPartOfSpeechCount
        self.sampleEntries = sampleEntries
        self.totalScannedRecordCount = totalScannedRecordCount
    }
}

/// 他 IME 辞書（Google 日本語入力 / Microsoft IME / macOS テキスト辞書 / KotoType TSV / macOS `.plist`）の
/// 読み取り専用自動判別パーサおよび非破壊マージ計画ビルダー。
public enum UserDictionaryImporter {
    /// インポート元ファイルの最大サイズ上限（8 MB）。
    /// UTF-16 の MS-IME 辞書や対象外行を含む辞書を許容しつつ、巨大ファイルによるメモリ圧迫を防ぐ。
    public static let maxSourceFileSizeBytes: UInt64 = 8 * 1024 * 1024

    private static let binaryPlistMagic: [UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30, 0x30]
    private static let msIMEPOSNames: Set<String> = ["普通名詞", "さ変名詞", "地名その他", "単漢字"]
    private static let mozcPOSNames: Set<String> = [
        "短縮よみ", "顔文字", "抑制単語", "感動詞", "副詞", "形容詞", "名詞形動", "句読点", "括弧開", "括弧閉",
    ]

    /// ディスク上のインポート元ファイルを読み取り専用で解析し、
    /// 指定された既存 `user_dictionary.tsv` に対する取り込み計画（プレビュー）を生成する。
    public static func analyzeFile(
        at sourceURL: URL,
        existingDictionaryURL: URL
    ) throws -> UserDictionaryImportPlan {
        guard let sourceFingerprint = FileFingerprint.capture(at: sourceURL) else {
            throw UserDictionaryImportError.fileNotFoundOrNotRegularFile
        }
        guard sourceFingerprint.fileSize <= maxSourceFileSizeBytes else {
            throw UserDictionaryImportError.sourceFileSizeLimitExceeded(
                maxBytes: maxSourceFileSizeBytes
            )
        }

        let sourceData: Data
        do {
            sourceData = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
        } catch {
            throw UserDictionaryImportError.unreadableSourceFile
        }

        let existingText = try readExistingDictionaryText(at: existingDictionaryURL)
        let parseResult = try parse(data: sourceData, fileName: sourceURL.lastPathComponent)
        return makePlan(
            from: parseResult,
            sourceFileName: sourceURL.lastPathComponent,
            existingText: existingText
        )
    }

    /// バイト列からフォーマット・文字コードを自動判別してパースする。
    public static func parse(
        data: Data,
        fileName: String = ""
    ) throws -> UserDictionaryImportParseResult {
        guard UInt64(data.count) <= maxSourceFileSizeBytes else {
            throw UserDictionaryImportError.sourceFileSizeLimitExceeded(
                maxBytes: maxSourceFileSizeBytes
            )
        }

        if shouldTreatAsPlist(data: data, fileName: fileName) {
            return try parsePlist(data: data)
        }
        return try parseTextDictionary(data: data)
    }

    /// パース結果と既存 `user_dictionary.tsv` テキストから、重複排除・10,000 件上限・2 MB 上限を適用した
    /// 取り込み計画を生成する。
    public static func makePlan(
        from parseResult: UserDictionaryImportParseResult,
        sourceFileName: String,
        existingText: String?
    ) -> UserDictionaryImportPlan {
        let existingParsed = existingText.map { UserDictionaryTSVCodec.parse(text: $0) } ?? .empty
        let existingKeys = Set(existingParsed.entries.map(\.identityKey))
        var seenInFile = Set<UserDictionaryEntry.IdentityKey>()
        seenInFile.reserveCapacity(parseResult.parsedEntries.count)

        var entriesToAdd: [UserDictionaryEntry] = []
        entriesToAdd.reserveCapacity(min(parseResult.parsedEntries.count, UserDictionaryTSVCodec.maxEntryCount))

        var existingDuplicateCount = 0
        var inFileDuplicateCount = 0
        var truncatedByEntryLimitCount = 0
        var truncatedByFileSizeLimitCount = 0
        var fallbackPartOfSpeechCount = 0

        var currentEntryCount = existingParsed.entries.count
        var currentByteCount = UInt64(
            UserDictionaryTSVCodec.normalizedAppendBase(for: existingText).utf8.count
        )

        for item in parseResult.parsedEntries {
            let entry = item.entry
            if existingKeys.contains(entry.identityKey) {
                existingDuplicateCount += 1
                continue
            }
            guard seenInFile.insert(entry.identityKey).inserted else {
                inFileDuplicateCount += 1
                continue
            }
            if currentEntryCount >= UserDictionaryTSVCodec.maxEntryCount {
                truncatedByEntryLimitCount += 1
                continue
            }

            let lineBytes = UInt64(UserDictionaryTSVCodec.encodeLine(entry).utf8.count) + 1
            if currentByteCount + lineBytes > UserDictionaryTSVCodec.maxFileSizeBytes {
                truncatedByFileSizeLimitCount += 1
                continue
            }

            entriesToAdd.append(entry)
            if item.usedUnknownPartOfSpeechFallback {
                fallbackPartOfSpeechCount += 1
            }
            currentEntryCount += 1
            currentByteCount += lineBytes
        }

        return UserDictionaryImportPlan(
            sourceFileName: sourceFileName,
            format: parseResult.format,
            encoding: parseResult.encoding,
            entriesToAdd: entriesToAdd,
            existingDuplicateCount: existingDuplicateCount,
            inFileDuplicateCount: inFileDuplicateCount,
            invalidCount: parseResult.invalidCount,
            suppressedWordCount: parseResult.suppressedWordCount,
            truncatedByEntryLimitCount: truncatedByEntryLimitCount,
            truncatedByFileSizeLimitCount: truncatedByFileSizeLimitCount,
            fallbackPartOfSpeechCount: fallbackPartOfSpeechCount,
            sampleEntries: Array(entriesToAdd.prefix(UserDictionaryImportPlan.samplePreviewLimit)),
            totalScannedRecordCount: parseResult.totalScannedRecordCount
        )
    }

    // MARK: - 既存辞書読み込み

    private static func readExistingDictionaryText(at existingURL: URL) throws -> String? {
        guard let fingerprint = FileFingerprint.capture(at: existingURL) else {
            return nil
        }
        guard fingerprint.fileSize <= UserDictionaryTSVCodec.maxFileSizeBytes else {
            throw UserDictionaryImportError.existingDictionarySizeLimitExceeded(
                maxBytes: UserDictionaryTSVCodec.maxFileSizeBytes
            )
        }
        guard let data = try? Data(contentsOf: existingURL),
              let text = String(data: data, encoding: .utf8) else {
            throw UserDictionaryImportError.unreadableExistingDictionary
        }
        return text
    }

    // MARK: - Property List (.plist) 判別・パース

    private static func shouldTreatAsPlist(data: Data, fileName: String) -> Bool {
        if fileName.lowercased().hasSuffix(".plist") {
            return true
        }
        if data.count >= binaryPlistMagic.count,
           data.prefix(binaryPlistMagic.count).elementsEqual(binaryPlistMagic) {
            return true
        }
        let headerBytes = data.prefix(512)
        if !headerBytes.contains(0x00),
           let headerText = String(data: headerBytes, encoding: .utf8) {
            let trimmed = headerText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("<?xml")
                && (trimmed.contains("<!DOCTYPE plist") || trimmed.contains("<plist")) {
                return true
            }
            if trimmed.hasPrefix("<!DOCTYPE plist") || trimmed.hasPrefix("<plist") {
                return true
            }
        }
        return false
    }

    private static func parsePlist(data: Data) throws -> UserDictionaryImportParseResult {
        var format = PropertyListSerialization.PropertyListFormat.xml
        let propertyList: Any
        do {
            propertyList = try PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: &format
            )
        } catch {
            throw UserDictionaryImportError.corruptedPlist
        }

        let encoding: UserDictionaryImportEncoding = (format == .binary) ? .plistBinary : .plistXML

        guard let items = propertyList as? [Any] else {
            throw UserDictionaryImportError.unsupportedPlistStructure
        }

        if items.isEmpty {
            return UserDictionaryImportParseResult(
                format: .macOSUserDictionaryPlist,
                encoding: encoding,
                parsedEntries: [],
                invalidCount: 0,
                suppressedWordCount: 0
            )
        }

        var hasRecognizedDictionaryKey = false
        for item in items {
            if let dict = item as? [String: Any],
               dict["shortcut"] != nil || dict["phrase"] != nil {
                hasRecognizedDictionaryKey = true
                break
            }
        }
        guard hasRecognizedDictionaryKey else {
            throw UserDictionaryImportError.unsupportedPlistStructure
        }

        var parsedEntries: [UserDictionaryImportParsedEntry] = []
        parsedEntries.reserveCapacity(items.count)
        var invalidCount = 0

        for item in items {
            guard let dict = item as? [String: Any],
                  let shortcut = dict["shortcut"] as? String,
                  let phrase = dict["phrase"] as? String else {
                invalidCount += 1
                continue
            }

            switch UserDictionaryEntry.validated(
                reading: shortcut,
                word: phrase,
                partOfSpeech: .defaultValue,
                comment: ""
            ) {
            case .success(let entry):
                parsedEntries.append(
                    UserDictionaryImportParsedEntry(
                        entry: entry,
                        usedUnknownPartOfSpeechFallback: false
                    )
                )
            case .failure:
                invalidCount += 1
            }
        }

        return UserDictionaryImportParseResult(
            format: .macOSUserDictionaryPlist,
            encoding: encoding,
            parsedEntries: parsedEntries,
            invalidCount: invalidCount,
            suppressedWordCount: 0
        )
    }

    // MARK: - テキスト辞書 (TSV) エンコーディング判別・パース

    private struct DecodedTSVMetadata {
        let result: UserDictionaryImportParseResult
        let hasMicrosoftIMESignature: Bool
    }

    private static func parseTextDictionary(data: Data) throws -> UserDictionaryImportParseResult {
        if data.isEmpty {
            return UserDictionaryImportParseResult(
                format: .genericTSV,
                encoding: .utf8,
                parsedEntries: [],
                invalidCount: 0,
                suppressedWordCount: 0
            )
        }

        // UTF-32 BOM を先に除外（UTF-16LE BOM の FF FE との誤判別を防止）。
        if data.count >= 4 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(data.startIndex, offsetBy: 1)]
            let b2 = data[data.index(data.startIndex, offsetBy: 2)]
            let b3 = data[data.index(data.startIndex, offsetBy: 3)]
            if (b0 == 0xFF && b1 == 0xFE && b2 == 0x00 && b3 == 0x00)
                || (b0 == 0x00 && b1 == 0x00 && b2 == 0xFE && b3 == 0xFF) {
                throw UserDictionaryImportError.unsupportedEncodingOrBinary
            }
        }

        // UTF-16 BOM (LE / BE)
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(data.startIndex, offsetBy: 1)]
            if b0 == 0xFF && b1 == 0xFE {
                let body = data.dropFirst(2)
                guard body.count % 2 == 0,
                      let text = String(data: body, encoding: .utf16LittleEndian),
                      !text.unicodeScalars.contains("\u{0000}") else {
                    throw UserDictionaryImportError.unsupportedEncodingOrBinary
                }
                return parseTSVText(text, encoding: .utf16LE).result
            }
            if b0 == 0xFE && b1 == 0xFF {
                let body = data.dropFirst(2)
                guard body.count % 2 == 0,
                      let text = String(data: body, encoding: .utf16BigEndian),
                      !text.unicodeScalars.contains("\u{0000}") else {
                    throw UserDictionaryImportError.unsupportedEncodingOrBinary
                }
                return parseTSVText(text, encoding: .utf16BE).result
            }
        }

        // UTF-8 BOM
        if data.count >= 3 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(data.startIndex, offsetBy: 1)]
            let b2 = data[data.index(data.startIndex, offsetBy: 2)]
            if b0 == 0xEF && b1 == 0xBB && b2 == 0xBF {
                let body = data.dropFirst(3)
                guard !body.contains(0x00),
                      let text = String(data: body, encoding: .utf8) else {
                    throw UserDictionaryImportError.unsupportedEncodingOrBinary
                }
                return parseTSVText(text, encoding: .utf8WithBOM).result
            }
        }

        // BOM なしテキスト：NUL バイトを含む場合はバイナリまたは BOM なし UTF-16 として拒否。
        guard !data.contains(0x00) else {
            throw UserDictionaryImportError.unsupportedEncodingOrBinary
        }

        // 厳密 UTF-8
        if let utf8Text = String(data: data, encoding: .utf8) {
            return parseTSVText(utf8Text, encoding: .utf8).result
        }

        // 条件付き Shift_JIS (CP932 / Windows-31J) フォールバック：
        // MS-IME ヘッダまたは有効な日本語辞書エントリが 1 件以上抽出できる場合のみ受理する。
        let cp932RawEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
        )
        let cp932Encoding = String.Encoding(rawValue: cp932RawEncoding)
        guard let shiftJISText = String(data: data, encoding: cp932Encoding) else {
            throw UserDictionaryImportError.unsupportedEncodingOrBinary
        }

        let decoded = parseTSVText(shiftJISText, encoding: .shiftJIS)
        guard decoded.hasMicrosoftIMESignature || !decoded.result.parsedEntries.isEmpty else {
            throw UserDictionaryImportError.unsupportedEncodingOrBinary
        }
        return decoded.result
    }

    private static func parseTSVText(
        _ text: String,
        encoding: UserDictionaryImportEncoding
    ) -> DecodedTSVMetadata {
        let lines = splitNormalizedLines(text)
        var parsedEntries: [UserDictionaryImportParsedEntry] = []
        parsedEntries.reserveCapacity(min(lines.count, 1_024))

        var invalidCount = 0
        var suppressedWordCount = 0
        var hasBangComment = false
        var hasMicrosoftIMESignature = false
        var hasHashComment = false
        var hasMSIMEPOS = false
        var hasMozcPOS = false
        var hasExplicitPOSColumn = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                continue
            }
            if trimmed.hasPrefix("#") {
                hasHashComment = true
                continue
            }
            if trimmed.hasPrefix("!") {
                hasBangComment = true
                if trimmed.contains("Microsoft IME")
                    || trimmed.hasPrefix("!Format:")
                    || trimmed.hasPrefix("!Output File Name:") {
                    hasMicrosoftIMESignature = true
                }
                continue
            }

            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count >= 2 else {
                invalidCount += 1
                continue
            }

            let rawReading = columns[0]
            let rawWord = columns[1]
            let rawPOS: String? = columns.count >= 3 ? columns[2] : nil
            let rawComment: String
            if columns.count == 4 {
                rawComment = columns[3]
            } else if columns.count > 4 {
                rawComment = columns[3...].joined(separator: " ")
            } else {
                rawComment = ""
            }

            if let rawPOS {
                let normalizedPOS = rawPOS
                    .precomposedStringWithCanonicalMapping
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !normalizedPOS.isEmpty {
                    hasExplicitPOSColumn = true
                    if msIMEPOSNames.contains(normalizedPOS) {
                        hasMSIMEPOS = true
                    }
                    if mozcPOSNames.contains(normalizedPOS) {
                        hasMozcPOS = true
                    }
                }
            }

            let resolvedPOS: UserDictionaryPartOfSpeech
            let usedUnknownFallback: Bool
            switch UserDictionaryImportPartOfSpeechMapper.resolve(rawPOS) {
            case .mapped(let pos):
                resolvedPOS = pos
                usedUnknownFallback = false
            case .omittedDefault(let pos):
                resolvedPOS = pos
                usedUnknownFallback = false
            case .unknownFallback(let pos):
                resolvedPOS = pos
                usedUnknownFallback = true
            case .excluded:
                invalidCount += 1
                suppressedWordCount += 1
                continue
            }

            switch UserDictionaryEntry.validated(
                reading: rawReading,
                word: rawWord,
                partOfSpeech: resolvedPOS,
                comment: rawComment
            ) {
            case .success(let entry):
                parsedEntries.append(
                    UserDictionaryImportParsedEntry(
                        entry: entry,
                        usedUnknownPartOfSpeechFallback: usedUnknownFallback
                    )
                )
            case .failure:
                invalidCount += 1
            }
        }

        let detectedFormat: UserDictionaryImportFormat
        if hasMicrosoftIMESignature
            || hasBangComment
            || encoding == .utf16LE
            || encoding == .utf16BE
            || encoding == .shiftJIS {
            detectedFormat = .microsoftIME
        } else if hasHashComment {
            detectedFormat = .kotoTypeOrMacOSText
        } else if hasMSIMEPOS {
            detectedFormat = .microsoftIME
        } else if hasMozcPOS || hasExplicitPOSColumn {
            detectedFormat = .googleJapaneseInput
        } else {
            detectedFormat = .genericTSV
        }

        let parseResult = UserDictionaryImportParseResult(
            format: detectedFormat,
            encoding: encoding,
            parsedEntries: parsedEntries,
            invalidCount: invalidCount,
            suppressedWordCount: suppressedWordCount
        )
        return DecodedTSVMetadata(
            result: parseResult,
            hasMicrosoftIMESignature: hasMicrosoftIMESignature
        )
    }

    private static func splitNormalizedLines(_ text: String) -> [String] {
        var scalars = Substring.UnicodeScalarView(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" {
            scalars = scalars.dropFirst()
        }
        var normalized: [UnicodeScalar] = []
        normalized.reserveCapacity(scalars.count)
        var iterator = scalars.makeIterator()
        var pending: UnicodeScalar? = iterator.next()

        while let current = pending {
            let next = iterator.next()
            if current == "\r" {
                normalized.append("\n")
                if next == "\n" {
                    pending = iterator.next()
                } else {
                    pending = next
                }
            } else {
                normalized.append(current)
                pending = next
            }
        }

        let resultString = String(String.UnicodeScalarView(normalized))
        guard !resultString.isEmpty else {
            return []
        }
        return resultString
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }
}
