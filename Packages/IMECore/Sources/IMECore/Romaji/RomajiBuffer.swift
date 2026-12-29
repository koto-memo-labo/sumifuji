import Foundation

/// ローマ字バッファから確定したかな文字列と、その生成に消費した生ローマ字の対応単位。
public struct RomajiOutputUnit: Equatable, Hashable, Sendable {
    /// 変換結果のかな・記号文字列（例: "きょ", "う", "っ", "ん"）。
    public let kana: String
    /// 生成に消費した元のキー入力列（例: "kyo", "u", "t", "n"）。
    public let romaji: String

    public init(kana: String, romaji: String) {
        self.kana = kana
        self.romaji = romaji
    }
}

/// ローマ字入力の未変換バッファを管理し、逐次かな変換を行う。
public struct RomajiBuffer: Equatable, Sendable {
    /// まだかなへ確定していないローマ字文字列。
    public private(set) var pending: String
    /// 参照する不変ローマ字ルールテーブル。
    public let table: RomajiRuleTable

    public init(pending: String = "", table: RomajiRuleTable = .default) {
        self.pending = pending
        self.table = table
    }

    /// バッファが空かどうか。
    public var isEmpty: Bool {
        pending.isEmpty
    }

    /// 1文字を追加し、変換確定したかな文字列を返す（変換待ちのみの場合は空文字）。
    @discardableResult
    public mutating func append(_ character: Character) -> String {
        appendWithUnits(character).map(\.kana).joined()
    }

    /// 1文字を追加し、変換確定したかなと生ローマ字の対応単位リストを返す。
    @discardableResult
    public mutating func appendWithUnits(_ character: Character) -> [RomajiOutputUnit] {
        let normalized = Self.normalize(character)
        pending.append(normalized)
        return processPendingUnits()
    }

    /// 文字列を先頭から1文字ずつ追加し、変換確定したかな文字列を返す。
    @discardableResult
    public mutating func append<S: StringProtocol>(_ text: S) -> String {
        var output = ""
        for character in text {
            output.append(append(character))
        }
        return output
    }

    /// バッファ末尾の未変換文字を1文字削除する。削除できた場合は `true`。
    @discardableResult
    public mutating func deleteLast() -> Bool {
        guard !pending.isEmpty else {
            return false
        }
        pending.removeLast()
        return true
    }

    /// バッファをフラッシュして確定文字列を返す。
    /// 末尾が単独の `n` の場合は撥音 `ん` として確定し、
    /// それ以外の未変換子音は文字を消さずにそのまま返す。
    @discardableResult
    public mutating func flush() -> String {
        flushUnit()?.kana ?? ""
    }

    /// バッファをフラッシュしてかなと生ローマ字の対応単位を返す。
    /// プレフィックス待機中（例: `"-"`＋`"--"` や `"ca"`＋`"can"`）の完全一致キーはテーブルから確定し、
    /// 未登録の単独 `n` は撥音 `ん` として確定する。
    @discardableResult
    public mutating func flushUnit() -> RomajiOutputUnit? {
        let units = flushUnits()
        guard !units.isEmpty else {
            return nil
        }
        if units.count == 1 {
            return units[0]
        }
        return RomajiOutputUnit(
            kana: units.map(\.kana).joined(),
            romaji: units.map(\.romaji).joined()
        )
    }

    /// バッファをフラッシュして確定したすべての対応単位リストを返す。
    @discardableResult
    public mutating func flushUnits() -> [RomajiOutputUnit] {
        guard !pending.isEmpty else {
            return []
        }
        var remaining = pending
        pending.removeAll()

        var units: [RomajiOutputUnit] = []
        while !remaining.isEmpty {
            // 1. 残余全体がテーブルに完全一致する場合は即確定する（プレフィックス待機中のキーも含む）。
            if let kana = table.entries[remaining] {
                units.append(RomajiOutputUnit(kana: kana, romaji: remaining))
                break
            }

            // 2. 残余の先頭に一致する最長キーがあれば確定し、残りを再評価する。
            if let matchLength = longestMatchingPrefixLength(in: remaining) {
                let splitIndex = remaining.index(remaining.startIndex, offsetBy: matchLength)
                let consumed = String(remaining[..<splitIndex])
                if let kana = table.entries[consumed] {
                    remaining.removeSubrange(..<splitIndex)
                    units.append(RomajiOutputUnit(kana: kana, romaji: consumed))
                    continue
                }
            }

            // 3. 単独の "n" は撥音「ん」として確定する。
            if remaining == "n" {
                units.append(RomajiOutputUnit(kana: "ん", romaji: remaining))
                break
            }

            // 4. それ以外の未変換子音等は文字を消さずにそのまま返す。
            units.append(RomajiOutputUnit(kana: remaining, romaji: remaining))
            break
        }
        return units
    }

    /// バッファを空にする。
    public mutating func clear() {
        pending.removeAll()
    }

    // MARK: - 内部処理

    private mutating func processPendingUnits() -> [RomajiOutputUnit] {
        var units: [RomajiOutputUnit] = []

        while !pending.isEmpty {
            // 1. 排他的完全一致: テーブルに一致し、かつより長いキーのプレフィックスでない場合は即確定する。
            if let kana = table.entries[pending], !table.validPrefixes.contains(pending) {
                let consumed = pending
                pending.removeAll()
                units.append(RomajiOutputUnit(kana: kana, romaji: consumed))
                break
            }

            // 2. プレフィックス待機: 今後の入力でより長いキーに一致する可能性があるなら待機する。
            if table.validPrefixes.contains(pending) {
                break
            }

            // 3. 最長一致プレフィックス確定: 現在の pending は不一致だが先頭に一致済みキーがある場合
            //    （例: "-"＋"--" の "-a"、"ca"＋"can" の "cak"、単一子音カスタム等）、最長一致接頭辞を確定して残りを再評価する。
            if let matchLength = longestMatchingPrefixLength(in: pending) {
                let splitIndex = pending.index(pending.startIndex, offsetBy: matchLength)
                let consumed = String(pending[..<splitIndex])
                if let kana = table.entries[consumed] {
                    pending.removeSubrange(..<splitIndex)
                    units.append(RomajiOutputUnit(kana: kana, romaji: consumed))
                    continue
                }
            }

            // 4. 撥音判定: 先頭が "n" で2文字目以降があるがテーブルにもプレフィックスにも一致しない場合
            //    （例: "nt", "nk", "n.", "nyk" 等）、先頭の "n" を "ん" として確定し残りを再評価する。
            if pending.first == "n", pending.count >= 2 {
                let consumed = String(pending.removeFirst())
                units.append(RomajiOutputUnit(kana: "ん", romaji: consumed))
                continue
            }

            // 5. 促音判定: 先頭2文字が同一子音（a, i, u, e, o, n 以外のASCII英字）なら "っ" を確定する。
            if pending.count >= 2 {
                let firstIndex = pending.startIndex
                let secondIndex = pending.index(after: firstIndex)
                let firstChar = pending[firstIndex]
                let secondChar = pending[secondIndex]
                if firstChar == secondChar, Self.isSokuonConsonant(firstChar) {
                    let consumed = String(pending.removeFirst())
                    units.append(RomajiOutputUnit(kana: "っ", romaji: consumed))
                    continue
                }
            }

            // 6. 定義外シーケンスの安全フォールバック: 先頭1文字をそのまま出力し、残りを再評価する。
            let first = String(pending.removeFirst())
            units.append(RomajiOutputUnit(kana: first, romaji: first))
        }

        return units
    }

    /// `text` の真接頭辞（1 ..< text.count）のうち `table.entries` に存在する最長文字数を返す。
    private func longestMatchingPrefixLength(in text: String) -> Int? {
        let maxCheck = min(text.count - 1, table.maxKeyLength)
        guard maxCheck >= 1 else {
            return nil
        }
        for length in stride(from: maxCheck, through: 1, by: -1) {
            let endIndex = text.index(text.startIndex, offsetBy: length)
            if table.entries[String(text[..<endIndex])] != nil {
                return length
            }
        }
        return nil
    }

    private static func normalize(_ character: Character) -> String {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1,
              scalar.isASCII,
              character.isLetter else {
            return String(character)
        }
        return String(character).lowercased()
    }

    private static func isSokuonConsonant(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1,
              scalar.isASCII else {
            return false
        }
        let value = scalar.value
        let isLowercaseAsciiLetter = (value >= 0x61 && value <= 0x7A)
        guard isLowercaseAsciiLetter else {
            return false
        }
        switch character {
        case "a", "i", "u", "e", "o", "n":
            return false
        default:
            return true
        }
    }
}
