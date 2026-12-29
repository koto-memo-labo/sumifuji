import Foundation

/// ローマ字カスタムエントリのバリデーションおよび登録時エラー。
public enum RomajiCustomValidationError: Error, Equatable, Sendable, LocalizedError {
    case emptyInput
    case inputTooLong(maxLength: Int)
    case invalidInputCharacter
    case leadingHashNotAllowed
    case emptyOutput
    case outputTooLong(maxLength: Int)
    case invalidOutputControlCharacter
    case duplicateInput
    case entryLimitExceeded(maxCount: Int)
    case fileSizeLimitExceeded(maxBytes: UInt64)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "打鍵を入力してください。"
        case .inputTooLong(let maxLength):
            return "打鍵は \(maxLength) 文字以内で入力してください。"
        case .invalidInputCharacter:
            return "打鍵には空白を除く ASCII 印字文字（英数字・記号）のみ使用できます。"
        case .leadingHashNotAllowed:
            return "打鍵の先頭に「#」は使用できません（コメント行と競合します）。"
        case .emptyOutput:
            return "出力を入力してください。"
        case .outputTooLong(let maxLength):
            return "出力は \(maxLength) 文字以内で入力してください。"
        case .invalidOutputControlCharacter:
            return "出力にタブ・改行・制御文字は使用できません。"
        case .duplicateInput:
            return "同じ打鍵のルールはすでに登録されています。"
        case .entryLimitExceeded(let maxCount):
            return "登録上限（\(maxCount) 件）に達しているため追加できません。"
        case .fileSizeLimitExceeded(let maxBytes):
            let kilobytes = maxBytes / 1024
            return "ローマ字カスタムファイルのサイズ上限（\(kilobytes) KB）を超えています。"
        }
    }
}

/// ローマ字カスタムテーブルの 1 エントリを表す純粋データモデル。
public struct RomajiCustomEntry: Equatable, Hashable, Sendable, Identifiable {
    /// 打鍵の最大文字数（ASCII 印字文字 1〜6 文字）。
    public static let maxInputLength = 6
    /// 出力の最大文字数（NFC 正規化後 1〜16 文字）。
    public static let maxOutputLength = 16

    /// 正規化済み打鍵列（小文字 ASCII・空白除く印字文字 1〜6 文字・先頭 `#` 不可）。
    public let input: String
    /// NFC 正規化済み出力文字列（1〜16 文字・空白のみおよび制御文字不可）。
    public let output: String
    /// 任意コメント（1 行正規化済み）。
    public let comment: String

    public var id: String { input }

    /// 検証・正規化済み入力からエントリを生成する。
    public static func validated(
        input: String,
        output: String,
        comment: String = ""
    ) -> Result<RomajiCustomEntry, RomajiCustomValidationError> {
        guard !input.isEmpty else {
            return .failure(.emptyInput)
        }

        var normalizedInputScalars: [UnicodeScalar] = []
        normalizedInputScalars.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            let value = scalar.value
            // 空白 (0x20)・制御文字・非 ASCII をすべて除外し、0x21...0x7E のみ許可する。
            guard (0x21...0x7E).contains(value) else {
                return .failure(.invalidInputCharacter)
            }
            if (0x41...0x5A).contains(value), let lower = UnicodeScalar(value + 0x20) {
                normalizedInputScalars.append(lower)
            } else {
                normalizedInputScalars.append(scalar)
            }
        }

        let normalizedInput = String(String.UnicodeScalarView(normalizedInputScalars))
        if normalizedInput.hasPrefix("#") {
            return .failure(.leadingHashNotAllowed)
        }
        guard normalizedInput.count <= maxInputLength else {
            return .failure(.inputTooLong(maxLength: maxInputLength))
        }

        let normalizedOutput = output.precomposedStringWithCanonicalMapping
        guard !normalizedOutput.isEmpty else {
            return .failure(.emptyOutput)
        }
        for scalar in normalizedOutput.unicodeScalars {
            if isDisallowedOutputScalar(scalar) {
                return .failure(.invalidOutputControlCharacter)
            }
        }
        guard !normalizedOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyOutput)
        }
        guard normalizedOutput.count <= maxOutputLength else {
            return .failure(.outputTooLong(maxLength: maxOutputLength))
        }

        let sanitizedComment = sanitizeComment(comment)

        return .success(
            RomajiCustomEntry(
                input: normalizedInput,
                output: normalizedOutput,
                comment: sanitizedComment
            )
        )
    }

    internal init(
        input: String,
        output: String,
        comment: String
    ) {
        self.input = input
        self.output = output
        self.comment = comment
    }

    /// 打鍵文字列を照合用の小文字 ASCII へ正規化する（検証は行わない）。
    public static func normalizeInputKey(_ rawInput: String) -> String {
        var result: [UnicodeScalar] = []
        result.reserveCapacity(rawInput.unicodeScalars.count)
        for scalar in rawInput.unicodeScalars {
            let value = scalar.value
            if (0x41...0x5A).contains(value), let lower = UnicodeScalar(value + 0x20) {
                result.append(lower)
            } else {
                result.append(scalar)
            }
        }
        return String(String.UnicodeScalarView(result))
    }

    /// 制御文字・タブ・改行・行区切り（`U+2028` / `U+2029`）を禁止する。
    public static func isDisallowedOutputScalar(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        if value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value) {
            return true
        }
        if value == 0x2028 || value == 0x2029 {
            return true
        }
        return false
    }

    /// コメント欄からタブ・改行・制御文字を除去して安全な 1 行文字列へ整形する。
    public static func sanitizeComment(_ rawComment: String) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(rawComment.unicodeScalars.count)
        for scalar in rawComment.unicodeScalars {
            if scalar == "\t" || scalar == "\n" || scalar == "\r" {
                scalars.append(" ")
            } else if !isDisallowedOutputScalar(scalar) {
                scalars.append(scalar)
            }
        }
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespaces)
    }
}
