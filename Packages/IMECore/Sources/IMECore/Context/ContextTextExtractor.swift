import Foundation

/// Accessibility API の `CFRange` / `NSRange` に相当する UTF-16 コード単位の範囲。
public struct UTF16Range: Equatable, Hashable, Sendable {
    public let location: Int
    public let length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

/// カーソル位置から切り出した前後テキスト。
public struct ContextTextSlice: Equatable, Hashable, Sendable {
    /// カーソル直前のテキスト（空の場合は `nil`）。
    public let precedingText: String?
    /// カーソル直後のテキスト（空の場合は `nil`）。
    public let followingText: String?

    public static let empty = ContextTextSlice(precedingText: nil, followingText: nil)

    public init(precedingText: String?, followingText: String?) {
        self.precedingText = precedingText
        self.followingText = followingText
    }

    /// 前後いずれかのテキストが存在するかどうか。
    public var hasAnyText: Bool {
        (precedingText?.isEmpty == false) || (followingText?.isEmpty == false)
    }
}

/// 長文入力欄に対する `AXStringForRange` 部分取得の計算結果。
public struct PartialFetchWindow: Equatable, Hashable, Sendable {
    /// 入力欄全体から取得する UTF-16 範囲。
    public let fetchRange: UTF16Range
    /// 取得した部分文字列内での相対的な選択範囲（UTF-16）。
    public let relativeSelectedRange: UTF16Range

    public init(fetchRange: UTF16Range, relativeSelectedRange: UTF16Range) {
        self.fetchRange = fetchRange
        self.relativeSelectedRange = relativeSelectedRange
    }
}

/// 入力欄のテキストおよびウィンドウタイトルから、カーソル前後テキストを安全に切り出す純粋ロジック。
/// サロゲートペア・結合文字境界や範囲外オフセットでもクラッシュせず安全に丸める。
public enum ContextTextExtractor {
    /// カーソル直前テキストのデフォルト最大文字数。
    public static let defaultMaxPrecedingLength = 2_000
    /// カーソル直後テキストのデフォルト最大文字数。
    public static let defaultMaxFollowingLength = 200
    /// ウィンドウタイトルのデフォルト最大文字数。
    public static let defaultMaxWindowTitleLength = 200
    /// 部分取得（`AXStringForRange`）へ切り替える文字数しきい値。
    public static let defaultPartialFetchThreshold = 3_000
    /// 部分取得時の 1 文字あたり UTF-16 コード単位の見積り倍率（サロゲートペア・結合文字の余裕分）。
    public static let defaultPartialFetchUTF16MarginMultiplier = 2

    /// 文字数上限から `AXStringForRange` 用の UTF-16 取得バジェットを算出する。
    public static func utf16FetchBudget(
        forCharacterLimit characterLimit: Int,
        marginMultiplier: Int = defaultPartialFetchUTF16MarginMultiplier
    ) -> Int {
        let clampedLimit = max(0, characterLimit)
        let clampedMultiplier = max(1, marginMultiplier)
        let (product, overflow) = clampedLimit.multipliedReportingOverflow(by: clampedMultiplier)
        return overflow ? Int.max : product
    }

    /// 文字列全体と UTF-16 ベースの選択範囲からカーソル前後テキストを抽出・トリミングする。
    /// - Parameters:
    ///   - text: 入力欄から取得したテキスト。
    ///   - selectedUTF16Range: `AXSelectedTextRange` から得た UTF-16 範囲。`nil` の場合は末尾カーソル扱いとする。
    ///   - excludingMarkedText: 入力欄に混入している現在の未確定文字列（指定時はカーソル境界から最大 1 回だけ安全に剥離する）。
    ///   - maxPrecedingLength: 直前テキストの最大文字数。
    ///   - maxFollowingLength: 直後テキストの最大文字数。
    public static func extract(
        from text: String,
        selectedUTF16Range: UTF16Range?,
        excludingMarkedText: String? = nil,
        maxPrecedingLength: Int = defaultMaxPrecedingLength,
        maxFollowingLength: Int = defaultMaxFollowingLength
    ) -> ContextTextSlice {
        guard !text.isEmpty else {
            return .empty
        }

        let precedingLimit = max(0, maxPrecedingLength)
        let followingLimit = max(0, maxFollowingLength)

        guard let range = selectedUTF16Range else {
            let markedMargin = (excludingMarkedText?.isEmpty == false)
                ? ((excludingMarkedText?.count ?? 0) + 1)
                : 0
            let precedingSliceStart = text.index(
                text.endIndex,
                offsetBy: -(precedingLimit + markedMargin),
                limitedBy: text.startIndex
            ) ?? text.startIndex
            var rawPreceding = String(text[precedingSliceStart...])
            if let marked = excludingMarkedText,
               !marked.isEmpty,
               let suffixRange = rawPreceding.range(of: marked, options: [.literal, .backwards, .anchored]) {
                rawPreceding.removeSubrange(suffixRange)
            }
            return ContextTextSlice(
                precedingText: trimPreceding(rawPreceding, maxLength: precedingLimit),
                followingText: nil
            )
        }

        let utf16View = text.utf16
        let utf16Count = utf16View.count
        let clampedLocation = min(max(0, range.location), utf16Count)
        let clampedLength = min(max(0, range.length), utf16Count - clampedLocation)

        let rawStartUTF16 = utf16View.index(utf16View.startIndex, offsetBy: clampedLocation)
        let rawEndUTF16 = utf16View.index(rawStartUTF16, offsetBy: clampedLength)

        let startIndex = alignBackwardToCharacterBoundary(rawStartUTF16, in: text)
        var endIndex = alignForwardToCharacterBoundary(rawEndUTF16, in: text)
        if endIndex < startIndex {
            endIndex = startIndex
        }

        let markedMargin = (clampedLength == 0 && excludingMarkedText?.isEmpty == false)
            ? ((excludingMarkedText?.count ?? 0) + 1)
            : 0
        let precedingSliceStart = text.index(
            startIndex,
            offsetBy: -(precedingLimit + markedMargin),
            limitedBy: text.startIndex
        ) ?? text.startIndex
        let followingSliceEnd = text.index(
            endIndex,
            offsetBy: followingLimit + markedMargin,
            limitedBy: text.endIndex
        ) ?? text.endIndex

        var rawPreceding = String(text[precedingSliceStart..<startIndex])
        var rawFollowing = String(text[endIndex..<followingSliceEnd])

        if clampedLength == 0, let marked = excludingMarkedText, !marked.isEmpty {
            if let suffixRange = rawPreceding.range(of: marked, options: [.literal, .backwards, .anchored]) {
                rawPreceding.removeSubrange(suffixRange)
            } else if let prefixRange = rawFollowing.range(of: marked, options: [.literal, .anchored]) {
                rawFollowing.removeSubrange(prefixRange)
            }
        }

        return ContextTextSlice(
            precedingText: trimPreceding(rawPreceding, maxLength: precedingLimit),
            followingText: trimFollowing(rawFollowing, maxLength: followingLimit)
        )
    }

    /// 文境界・読点境界トリミング時に最低限確保する残余文字数のデフォルト値。
    public static let defaultMinimumBoundaryRemainingLength = 4
    /// 読点境界（`、`/`，`）トリミング時に先頭から切り捨てを許容する最大文字数のデフォルト値。
    public static let defaultMaxClauseBoundaryDropLength = 10

    private static let sentenceBoundaryClosingBrackets: Set<Character> = [
        "」", "』", "）", "】", "〉", "》", "〕", ")", "]", "”", "’",
    ]

    private static let clauseBoundaryDelimiters: Set<Character> = [
        "、", "，",
    ]

    private static func isSentenceTerminator(_ character: Character) -> Bool {
        character == "。" || character == "！" || character == "？" || character.isNewline
    }

    private static func hasPrecedingSentenceTerminator(
        before index: String.Index,
        in text: String
    ) -> Bool {
        var cursor = index
        while cursor > text.startIndex {
            cursor = text.index(before: cursor)
            let ch = text[cursor]
            if isSentenceTerminator(ch) {
                return true
            }
            if sentenceBoundaryClosingBrackets.contains(ch) || ch.isWhitespace {
                continue
            }
            return false
        }
        return false
    }

    /// カーソル直前テキストを末尾側から最大文字数へトリミングする（空文字は `nil`）。
    /// - Parameters:
    ///   - text: カーソル直前テキスト。
    ///   - maxLength: 最大文字数。
    ///   - alignToSentenceBoundary: `true` のとき、`text.count > maxLength` で切り詰めが発生する場合に
    ///     単語や文の途中からのブツ切りを避け、文境界（`。`/`！`/`？`/改行、直後の閉じ括弧を含む）→
    ///     短い先頭断片に限定した読点境界（`、`/`，`）の優先順で開始位置を補正する。
    ///     適切な境界がない場合や末尾句点等で残余が極短になる場合は末尾 `maxLength` 文字へフォールバックする。
    ///   - minimumRemainingLength: 境界補正後に最低限確保する残余文字数（末尾句点等による空・極短化防止）。
    ///   - maxClauseBoundaryDropLength: 読点境界トリミング時に先頭から切り捨てを許容する最大文字数。
    public static func trimPreceding(
        _ text: String?,
        maxLength: Int = defaultMaxPrecedingLength,
        alignToSentenceBoundary: Bool = false,
        minimumRemainingLength: Int = defaultMinimumBoundaryRemainingLength,
        maxClauseBoundaryDropLength: Int = defaultMaxClauseBoundaryDropLength
    ) -> String? {
        guard let text, !text.isEmpty, maxLength > 0 else {
            return nil
        }
        guard let windowStart = text.index(
            text.endIndex,
            offsetBy: -maxLength,
            limitedBy: text.startIndex
        ), windowStart > text.startIndex else {
            return text
        }
        let window = text[windowStart...]

        guard alignToSentenceBoundary else {
            return String(window)
        }

        let minRemaining = max(1, minimumRemainingLength)
        let maxClauseDrop = max(0, maxClauseBoundaryDropLength)

        // Step 0: 切り出し位置の直前がすでに文境界（閉じ括弧・空白を挟む場合を含む）なら、
        // 先頭に残った前文の終端記号・閉じ括弧・空白のみを取り除いて文頭として保持する。
        if hasPrecedingSentenceTerminator(before: windowStart, in: text) {
            var start = window.startIndex
            while start < window.endIndex {
                let ch = window[start]
                if isSentenceTerminator(ch)
                    || sentenceBoundaryClosingBrackets.contains(ch)
                    || ch.isWhitespace {
                    start = window.index(after: start)
                } else {
                    break
                }
            }
            let remaining = window[start...]
            if remaining.count >= minRemaining {
                return String(remaining)
            }
        }

        // Step 1: ウィンドウ内で最初に見つかる文境界（。！？改行＋直後の閉じ括弧・空白）の直後から開始する。
        var cursor = window.startIndex
        while cursor < window.endIndex {
            if isSentenceTerminator(window[cursor]) {
                var candidateStart = window.index(after: cursor)
                while candidateStart < window.endIndex {
                    let ch = window[candidateStart]
                    if isSentenceTerminator(ch)
                        || sentenceBoundaryClosingBrackets.contains(ch)
                        || ch.isWhitespace {
                        candidateStart = window.index(after: candidateStart)
                    } else {
                        break
                    }
                }
                let remaining = window[candidateStart...]
                if remaining.count >= minRemaining {
                    return String(remaining)
                }
                cursor = candidateStart
            } else {
                cursor = window.index(after: cursor)
            }
        }

        // Step 2a: 文境界がない場合、切り出し位置の直前が読点ならそのまま節頭として採用する。
        if windowStart > text.startIndex {
            let prevIndex = text.index(before: windowStart)
            if clauseBoundaryDelimiters.contains(text[prevIndex]) {
                var start = window.startIndex
                while start < window.endIndex && window[start].isWhitespace {
                    start = window.index(after: start)
                }
                let remaining = window[start...]
                if remaining.count >= minRemaining {
                    return String(remaining)
                }
            }
        }

        // Step 2b: 読点境界（、，）は先頭の短い途切れ断片（切り捨て文字数 <= maxClauseDrop）のみ除去する。
        if maxClauseDrop > 0 {
            cursor = window.startIndex
            while cursor < window.endIndex {
                if clauseBoundaryDelimiters.contains(window[cursor]) {
                    var candidateStart = window.index(after: cursor)
                    while candidateStart < window.endIndex && window[candidateStart].isWhitespace {
                        candidateStart = window.index(after: candidateStart)
                    }
                    let droppedCount = window.distance(from: window.startIndex, to: candidateStart)
                    if droppedCount > maxClauseDrop {
                        break
                    }
                    let remaining = window[candidateStart...]
                    if remaining.count >= minRemaining {
                        return String(remaining)
                    }
                    cursor = candidateStart
                } else {
                    cursor = window.index(after: cursor)
                }
            }
        }

        // Step 3: 適切な境界がない場合（単一長節・URL・チャット等）は末尾 maxLength 文字をそのまま保持する。
        return String(window)
    }

    /// カーソル直後テキストを先頭側から最大文字数へトリミングする（空文字は `nil`）。
    public static func trimFollowing(
        _ text: String?,
        maxLength: Int = defaultMaxFollowingLength
    ) -> String? {
        guard let text, !text.isEmpty, maxLength > 0 else {
            return nil
        }
        guard let windowEnd = text.index(
            text.startIndex,
            offsetBy: maxLength,
            limitedBy: text.endIndex
        ), windowEnd < text.endIndex else {
            return text
        }
        return String(text[..<windowEnd])
    }

    /// ウィンドウタイトルを正規化（前後空白除去・改行の単一スペース化・上限トリミング）する。
    public static func trimWindowTitle(
        _ title: String?,
        maxLength: Int = defaultMaxWindowTitleLength
    ) -> String? {
        guard let title, maxLength > 0 else {
            return nil
        }
        let flattened = title
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !flattened.isEmpty else {
            return nil
        }
        if flattened.count <= maxLength {
            return flattened
        }
        return String(flattened.prefix(maxLength))
    }

    /// 長文入力欄で `AXStringForRange` 部分取得を行うための UTF-16 取得ウィンドウを計算する。
    public static func partialFetchWindow(
        totalUTF16Length: Int,
        selectedUTF16Range: UTF16Range,
        maxPrecedingLength: Int = defaultMaxPrecedingLength,
        maxFollowingLength: Int = defaultMaxFollowingLength,
        utf16MarginMultiplier: Int = defaultPartialFetchUTF16MarginMultiplier
    ) -> PartialFetchWindow? {
        guard totalUTF16Length > 0 else {
            return nil
        }

        let clampedLocation = min(max(0, selectedUTF16Range.location), totalUTF16Length)
        let clampedLength = min(max(0, selectedUTF16Range.length), totalUTF16Length - clampedLocation)
        let selectionEnd = clampedLocation + clampedLength

        let precedingUTF16Budget = utf16FetchBudget(
            forCharacterLimit: maxPrecedingLength,
            marginMultiplier: utf16MarginMultiplier
        )
        let followingUTF16Budget = utf16FetchBudget(
            forCharacterLimit: maxFollowingLength,
            marginMultiplier: utf16MarginMultiplier
        )

        let fetchStart = max(0, clampedLocation - precedingUTF16Budget)
        let fetchEnd = min(totalUTF16Length, selectionEnd + followingUTF16Budget)
        let fetchLength = max(0, fetchEnd - fetchStart)

        return PartialFetchWindow(
            fetchRange: UTF16Range(location: fetchStart, length: fetchLength),
            relativeSelectedRange: UTF16Range(
                location: clampedLocation - fetchStart,
                length: clampedLength
            )
        )
    }

    // MARK: - 内部境界補正

    private static func alignBackwardToCharacterBoundary(
        _ utf16Index: String.UTF16View.Index,
        in text: String
    ) -> String.Index {
        let utf16View = text.utf16
        var cursor = utf16Index
        while true {
            if let aligned = String.Index(cursor, within: text) {
                return aligned
            }
            if cursor == utf16View.startIndex {
                return text.startIndex
            }
            cursor = utf16View.index(before: cursor)
        }
    }

    private static func alignForwardToCharacterBoundary(
        _ utf16Index: String.UTF16View.Index,
        in text: String
    ) -> String.Index {
        let utf16View = text.utf16
        var cursor = utf16Index
        while true {
            if let aligned = String.Index(cursor, within: text) {
                return aligned
            }
            if cursor == utf16View.endIndex {
                return text.endIndex
            }
            cursor = utf16View.index(after: cursor)
        }
    }
}
