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

    public init(pending: String = "") {
        self.pending = pending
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
    @discardableResult
    public mutating func flushUnit() -> RomajiOutputUnit? {
        guard !pending.isEmpty else {
            return nil
        }
        let raw = pending
        pending.removeAll()
        let kana = (raw == "n") ? "ん" : raw
        return RomajiOutputUnit(kana: kana, romaji: raw)
    }

    /// バッファを空にする。
    public mutating func clear() {
        pending.removeAll()
    }

    // MARK: - 内部処理

    private mutating func processPendingUnits() -> [RomajiOutputUnit] {
        var units: [RomajiOutputUnit] = []

        while !pending.isEmpty {
            // 1. ローマ字テーブルに完全一致した場合は即座に確定する。
            if let kana = RomajiTable.entries[pending] {
                let consumed = pending
                pending.removeAll()
                units.append(RomajiOutputUnit(kana: kana, romaji: consumed))
                break
            }

            // 2. 今後の入力で一致する可能性があるプレフィックスなら待機する。
            if RomajiTable.validPrefixes.contains(pending) {
                break
            }

            // 3. 撥音判定: 先頭が "n" で2文字目以降があるがテーブルにもプレフィックスにも一致しない場合
            //    （例: "nt", "nk", "n.", "nyk" 等）、先頭の "n" を "ん" として確定し残りを再評価する。
            if pending.first == "n", pending.count >= 2 {
                let consumed = String(pending.removeFirst())
                units.append(RomajiOutputUnit(kana: "ん", romaji: consumed))
                continue
            }

            // 4. 促音判定: 先頭2文字が同一子音（a, i, u, e, o, n 以外のASCII英字）なら "っ" を確定する。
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

            // 5. 定義外シーケンスの安全フォールバック: 先頭1文字をそのまま出力し、残りを再評価する。
            let first = String(pending.removeFirst())
            units.append(RomajiOutputUnit(kana: first, romaji: first))
        }

        return units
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
