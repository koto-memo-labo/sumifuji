import Foundation

/// 範囲選択から取得した文字列をユーザー辞書「単語」欄へプリフィルする前の純粋サニタイザ。
/// `UserDictionaryEntry` の検証規約（最大 128 文字・改行／タブ／制御文字禁止）と完全に整合する。
public enum UserDictionaryPrefillSanitizer {
    /// `IMKTextInput` / AX で生文字列を取得する前に長文選択を弾く UTF-16 安全上限。
    /// 単語上限（128 文字）に対し、前後空白・結合文字・サロゲートペアの余裕を見込んだ値。
    public static let maxRawUTF16SelectionLength = 512

    /// 選択文字列を NFC 正規化・サニタイズし、単語欄へプリフィル可能な文字列のみ返す。
    /// - 改行・タブ・制御文字（`UserDictionaryEntry.isDisallowedWordScalar`）を 1 文字でも含む場合は `nil`
    /// - 非制御の水平空白（半角／全角スペース等）を前後トリム後、空文字または 128 文字超の場合は `nil`
    public static func sanitize(_ rawText: String?) -> String? {
        guard let rawText, !rawText.isEmpty else {
            return nil
        }

        let normalized = rawText.precomposedStringWithCanonicalMapping

        // トリム前に改行・タブ・制御文字を検査し、先頭／末尾の改行やタブも確実に拒否する。
        for scalar in normalized.unicodeScalars {
            if UserDictionaryEntry.isDisallowedWordScalar(scalar) {
                return nil
            }
        }

        let trimmed = trimNonControlWhitespace(normalized)
        guard !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.count <= UserDictionaryEntry.maxWordLength else {
            return nil
        }

        for scalar in trimmed.unicodeScalars {
            if UserDictionaryEntry.isDisallowedWordScalar(scalar) {
                return nil
            }
        }

        return trimmed
    }

    /// 制御文字（タブ・改行等）を含まない空白スカラーのみを文字列の前後から除去する。
    private static func trimNonControlWhitespace(_ text: String) -> String {
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        var end = scalars.endIndex

        while start < end, isTrimmableWhitespace(scalars[start]) {
            start = scalars.index(after: start)
        }
        while end > start {
            let prev = scalars.index(before: end)
            if isTrimmableWhitespace(scalars[prev]) {
                end = prev
            } else {
                break
            }
        }

        return String(scalars[start..<end])
    }

    private static func isTrimmableWhitespace(_ scalar: UnicodeScalar) -> Bool {
        !UserDictionaryEntry.isDisallowedWordScalar(scalar) && scalar.properties.isWhitespace
    }
}
