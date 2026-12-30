import Foundation

/// `romaji_custom.tsv` のパース結果。
public struct RomajiCustomParseResult: Equatable, Sendable {
    /// 有効かつ重複排除済みのエントリ列（ファイル出現順・先勝ち）。
    public let entries: [RomajiCustomEntry]
    /// フォーマット不正・バリデーション不合格により無視された行数。
    public let invalidLineCount: Int
    /// 同一打鍵キーにより先勝ち排除された重複行数。
    public let duplicateCount: Int
    /// 登録上限（1,000 件）により切り詰められたか。
    public let truncatedByLimit: Bool

    public static let empty = RomajiCustomParseResult(
        entries: [],
        invalidLineCount: 0,
        duplicateCount: 0,
        truncatedByLimit: false
    )

    public init(
        entries: [RomajiCustomEntry],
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

/// `romaji_custom.tsv`（`打鍵\t出力\tコメント(任意)`）の読み書き・コメント保持編集コーデック。
/// - 書き出し: UTF-8・BOM なし・LF（`\n`）固定。
/// - 読み込み: UTF-8 BOM および CRLF / CR / LF を許容し、`#` コメント行・空行を無視する。
/// - 追加・削除・全クリア時は既存の `#` コメント行や空行をそのまま保持する。
public enum RomajiCustomTSVCodec {
    /// ローマ字カスタムルールの最大登録件数上限。
    public static let maxEntryCount = 1_000
    /// ローマ字カスタム TSV ファイルの最大サイズ上限（256 KB）。
    public static let maxFileSizeBytes: UInt64 = 256 * 1024

    /// 初回生成時に書き出すテンプレート内容（BOM なし UTF-8・LF）。
    public static let templateContent: String = [
        "# SumiFuji ローマ字カスタムテーブル (UTF-8 / タブ区切り)",
        "# 形式: 打鍵<TAB>出力<TAB>コメント(任意)",
        "# ・「#」で始まる行と空行は無視されます。",
        "# ・打鍵は空白を除く ASCII 印字文字 1〜6 文字で指定してください（英字は小文字化、先頭「#」不可）。",
        "# ・出力は 1〜16 文字で指定してください（空文字・空白のみ・タブ・改行・制御文字不可）。",
        "# ・同じ打鍵が重複した場合は先頭行が優先されます（上限 1,000 件 / 256 KB）。",
        "# 例: zh\t←\t左矢印",
        "",
    ].joined(separator: "\n")

    /// UTF-8 データをデコードしてパースする（先頭 BOM・CRLF / CR 許容）。
    /// サイズ上限超過または不正な UTF-8 バイト列の場合は空結果を返す。
    public static func parse(data: Data) -> RomajiCustomParseResult {
        guard UInt64(data.count) <= maxFileSizeBytes else {
            return .empty
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .empty
        }
        return parse(text: text)
    }

    /// テキスト全体をパースし、検証・先勝ち重複排除・上限適用済みの結果を返す。
    public static func parse(text: String) -> RomajiCustomParseResult {
        let lines = splitNormalizedLines(text)
        var entries: [RomajiCustomEntry] = []
        var seenInputs = Set<String>()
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
                guard seenInputs.insert(entry.input).inserted else {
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

        return RomajiCustomParseResult(
            entries: entries,
            invalidLineCount: invalidLineCount,
            duplicateCount: duplicateCount,
            truncatedByLimit: truncatedByLimit
        )
    }

    /// 1 エントリを 1 行の TSV 文字列へシリアライズする。
    public static func encodeLine(_ entry: RomajiCustomEntry) -> String {
        let sanitizedComment = RomajiCustomEntry.sanitizeComment(entry.comment)
        if sanitizedComment.isEmpty {
            return "\(entry.input)\t\(entry.output)"
        }
        return "\(entry.input)\t\(entry.output)\t\(sanitizedComment)"
    }

    /// 既存 TSV テキストのコメント行・空行を保持したまま末尾へ 1 エントリを追記した UTF-8 LF 文字列を生成する。
    public static func appendingEntry(
        _ entry: RomajiCustomEntry,
        to existingText: String?
    ) -> String {
        let encoded = encodeLine(entry)
        guard let existingText, !existingText.isEmpty else {
            return templateContent + encoded + "\n"
        }

        let normalized = normalizeLineEndingsAndStripBOM(existingText)
        if normalized.hasSuffix("\n") {
            return normalized + encoded + "\n"
        }
        return normalized + "\n" + encoded + "\n"
    }

    /// 既存 TSV テキストのコメント行・空行を保持したまま、指定打鍵に一致するエントリ行を削除した UTF-8 LF 文字列を生成する。
    public static func removingEntry(
        input: String,
        from existingText: String
    ) -> (updatedText: String, removed: Bool) {
        let normalizedTarget = RomajiCustomEntry.normalizeInputKey(input)
        let lines = splitLinesPreservingStructure(existingText)

        var removed = false
        var keptLines: [String] = []
        keptLines.reserveCapacity(lines.count)

        for line in lines {
            if isCommentOrBlankLine(line) {
                keptLines.append(line)
                continue
            }
            if case .success(let entry) = parseDataLine(line),
               entry.input == normalizedTarget {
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

    /// 既存 TSV テキストの `#` コメント行・空行を保持したまま、すべてのデータ行を削除した UTF-8 LF 文字列を生成する。
    public static func clearingAllEntries(
        from existingText: String
    ) -> (updatedText: String, removedCount: Int) {
        let lines = splitLinesPreservingStructure(existingText)
        var removedCount = 0
        var keptLines: [String] = []
        keptLines.reserveCapacity(lines.count)

        for line in lines {
            if isCommentOrBlankLine(line) {
                keptLines.append(line)
            } else {
                removedCount += 1
            }
        }

        if keptLines.isEmpty {
            return ("", removedCount)
        }
        return (keptLines.joined(separator: "\n") + "\n", removedCount)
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

    private static func splitLinesPreservingStructure(_ text: String) -> [String] {
        let normalized = normalizeLineEndingsAndStripBOM(text)
        guard !normalized.isEmpty else {
            return []
        }
        var lines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        if normalized.hasSuffix("\n"), lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private static func isCommentOrBlankLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasPrefix("#")
    }

    private static func parseDataLine(
        _ line: String
    ) -> Result<RomajiCustomEntry, RomajiCustomValidationError> {
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard columns.count >= 2 else {
            return .failure(.emptyOutput)
        }

        let rawInput = columns[0]
        let rawOutput = columns[1]
        let rawComment: String
        if columns.count == 3 {
            rawComment = columns[2]
        } else if columns.count > 3 {
            rawComment = columns[2...].joined(separator: " ")
        } else {
            rawComment = ""
        }

        return RomajiCustomEntry.validated(
            input: rawInput,
            output: rawOutput,
            comment: rawComment
        )
    }
}
