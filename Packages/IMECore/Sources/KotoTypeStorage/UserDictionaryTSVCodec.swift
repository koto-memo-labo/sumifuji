import Foundation

/// `user_dictionary.tsv` のパース結果。
public struct UserDictionaryParseResult: Equatable, Sendable {
    /// 有効かつ重複排除済みのエントリ列（ファイル出現順・先勝ち）。
    public let entries: [UserDictionaryEntry]
    /// フォーマット不正・バリデーション不合格により無視された行数。
    public let invalidLineCount: Int
    /// 同一 `(katakanaReading, word)` により先勝ち排除された重複行数。
    public let duplicateCount: Int
    /// 登録上限（10,000 件）により切り詰められたか。
    public let truncatedByLimit: Bool

    public static let empty = UserDictionaryParseResult(
        entries: [],
        invalidLineCount: 0,
        duplicateCount: 0,
        truncatedByLimit: false
    )

    public init(
        entries: [UserDictionaryEntry],
        invalidLineCount: Int = 0,
        duplicateCount: Int = 0,
        truncatedByLimit: Bool = false
    ) {
        self.entries = entries
        self.invalidLineCount = invalidLineCount
        self.duplicateCount = duplicateCount
        self.truncatedByLimit = truncatedByLimit
    }
}

/// `user_dictionary.tsv`（`読み\t単語\t品詞(任意)\tコメント(任意)`）の読み書き・コメント保持編集コーデック。
/// - 書き出し: UTF-8・BOM なし・LF（`\n`）固定。
/// - 読み込み: UTF-8 BOM および CRLF / CR / LF を許容し、`#` コメント行・空行を無視する。
/// - 追加・削除時は既存の `#` コメント行や空行をそのまま保持する。
public enum UserDictionaryTSVCodec {
    /// ユーザー辞書の最大登録件数上限。
    public static let maxEntryCount = 10_000
    /// ユーザー辞書 TSV ファイルの最大サイズ上限（2 MB）。
    public static let maxFileSizeBytes: UInt64 = 2 * 1024 * 1024

    /// 初回生成時に書き出すテンプレート内容（BOM なし UTF-8・LF）。
    public static let templateContent: String = [
        "# KotoType ユーザー辞書 (UTF-8 / タブ区切り)",
        "# 形式: 読み<TAB>単語<TAB>品詞(任意)<TAB>コメント(任意)",
        "# ・「#」で始まる行と空行は無視されます。",
        "# ・読みはひらがな・全角カタカナ・「ー」「・」のみ 1〜20 文字で指定してください。",
        "# ・指定できる品詞: 固有名詞 / 名詞 / サ変名詞 / 人名 / 姓 / 名 / 組織 / 地名 / 記号（省略時は固有名詞）",
        "# 例: ことたいぷ\tKotoType\t固有名詞\tアプリ名",
        "",
    ].joined(separator: "\n")

    /// UTF-8 データをデコードしてパースする（先頭 BOM・CRLF 許容）。
    public static func parse(data: Data) -> UserDictionaryParseResult {
        guard UInt64(data.count) <= maxFileSizeBytes else {
            return .empty
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .empty
        }
        return parse(text: text)
    }

    /// テキスト全体をパースし、検証・先勝ち重複排除・上限適用済みの結果を返す。
    public static func parse(text: String) -> UserDictionaryParseResult {
        let lines = splitNormalizedLines(text)
        var entries: [UserDictionaryEntry] = []
        var seenKeys = Set<UserDictionaryEntry.IdentityKey>()
        var invalidLineCount = 0
        var duplicateCount = 0
        var truncatedByLimit = false

        for line in lines {
            if isCommentOrBlankLine(line) {
                continue
            }

            switch parseDataLine(line) {
            case .failure:
                invalidLineCount += 1
            case .success(let entry):
                guard seenKeys.insert(entry.identityKey).inserted else {
                    duplicateCount += 1
                    continue
                }
                if entries.count >= maxEntryCount {
                    truncatedByLimit = true
                    continue
                }
                entries.append(entry)
            }
        }

        return UserDictionaryParseResult(
            entries: entries,
            invalidLineCount: invalidLineCount,
            duplicateCount: duplicateCount,
            truncatedByLimit: truncatedByLimit
        )
    }

    /// 1 エントリを 1 行の TSV 文字列へシリアライズする。
    public static func encodeLine(_ entry: UserDictionaryEntry) -> String {
        let sanitizedComment = UserDictionaryEntry.sanitizeComment(entry.comment)
        if sanitizedComment.isEmpty {
            return "\(entry.reading)\t\(entry.word)\t\(entry.partOfSpeech.rawValue)"
        }
        return "\(entry.reading)\t\(entry.word)\t\(entry.partOfSpeech.rawValue)\t\(sanitizedComment)"
    }

    /// 既存 TSV テキストのコメント行・空行を保持したまま末尾へ 1 エントリを追記した UTF-8 LF 文字列を生成する。
    public static func appendingEntry(
        _ entry: UserDictionaryEntry,
        to existingText: String?
    ) -> String {
        appendingEntries([entry], to: existingText)
    }

    /// 既存 TSV テキストのコメント行・空行を保持したまま末尾へ複数エントリを一括追記した UTF-8 LF 文字列を生成する。
    public static func appendingEntries(
        _ entries: [UserDictionaryEntry],
        to existingText: String?
    ) -> String {
        guard !entries.isEmpty else {
            guard let existingText, !existingText.isEmpty else {
                return templateContent
            }
            return normalizeLineEndingsAndStripBOM(existingText)
        }

        let base = normalizedAppendBase(for: existingText)
        let encodedBlock = entries
            .map { encodeLine($0) }
            .joined(separator: "\n")
        return base + encodedBlock + "\n"
    }

    /// 追記先の先頭ベース文字列（改行正規化・BOM 除去・末尾 LF 保証済み）を返す。
    internal static func normalizedAppendBase(for existingText: String?) -> String {
        guard let existingText, !existingText.isEmpty else {
            return templateContent
        }
        let normalized = normalizeLineEndingsAndStripBOM(existingText)
        if normalized.hasSuffix("\n") {
            return normalized
        }
        return normalized + "\n"
    }

    /// 既存 TSV テキストのコメント行・空行を保持したまま、指定キーに一致するエントリ行を削除した UTF-8 LF 文字列を生成する。
    public static func removingEntry(
        key: UserDictionaryEntry.IdentityKey,
        from existingText: String
    ) -> (updatedText: String, removed: Bool) {
        let normalized = normalizeLineEndingsAndStripBOM(existingText)
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let hadTrailingNewline = normalized.hasSuffix("\n")
        if hadTrailingNewline, lines.last == "" {
            lines.removeLast()
        }

        var removed = false
        var keptLines: [String] = []
        keptLines.reserveCapacity(lines.count)

        for line in lines {
            if isCommentOrBlankLine(line) {
                keptLines.append(line)
                continue
            }
            if case .success(let entry) = parseDataLine(line),
               entry.identityKey == key {
                removed = true
                continue
            }
            keptLines.append(line)
        }

        if keptLines.isEmpty {
            return ("", removed)
        }
        return (keptLines.joined(separator: "\n") + "\n", removed)
    }

    // MARK: - 内部パース処理

    private static func normalizeLineEndingsAndStripBOM(_ text: String) -> String {
        var scalars = Substring.UnicodeScalarView(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" {
            scalars = scalars.dropFirst()
        }
        var result: [UnicodeScalar] = []
        result.reserveCapacity(scalars.count)
        var iterator = scalars.makeIterator()
        var pending: UnicodeScalar? = iterator.next()

        while let current = pending {
            let next = iterator.next()
            if current == "\r" {
                result.append("\n")
                if next == "\n" {
                    pending = iterator.next()
                } else {
                    pending = next
                }
            } else {
                result.append(current)
                pending = next
            }
        }
        return String(String.UnicodeScalarView(result))
    }

    private static func splitNormalizedLines(_ text: String) -> [String] {
        let normalized = normalizeLineEndingsAndStripBOM(text)
        guard !normalized.isEmpty else {
            return []
        }
        return normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private static func isCommentOrBlankLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasPrefix("#")
    }

    private static func parseDataLine(
        _ line: String
    ) -> Result<UserDictionaryEntry, UserDictionaryValidationError> {
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard columns.count >= 2 else {
            return .failure(.emptyWord)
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

        let pos = UserDictionaryPartOfSpeech.parse(rawPOS)
        return UserDictionaryEntry.validated(
            reading: rawReading,
            word: rawWord,
            partOfSpeech: pos,
            comment: rawComment
        )
    }
}
