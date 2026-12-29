import Foundation

/// 変換エンジンへ渡すスコープ絞込済みのユーザー辞書マッチ結果。
public struct UserDictionaryMatch: Equatable, Hashable, Sendable {
    /// 一致したユーザー辞書エントリ。
    public let entry: UserDictionaryEntry
    /// 同一読み（`katakanaReading`）内での 0 始まり出現順インデックス（コスト段階差に使用）。
    public let sameReadingIndex: Int
    /// 入力読み全体との完全一致かどうか。
    public let isExactMatch: Bool

    public init(
        entry: UserDictionaryEntry,
        sameReadingIndex: Int,
        isExactMatch: Bool
    ) {
        self.entry = entry
        self.sameReadingIndex = max(0, sameReadingIndex)
        self.isExactMatch = isExactMatch
    }
}

/// 変換ホットパスから高速・スレッドセーフに参照できる不変ユーザー辞書インデックス。
/// 読み長ビットマスクと先頭文字集合により、最大 10,000 件登録時でも
/// 入力読み（最大数十文字）に対する部分一致抽出を O(L²) ハッシュ参照のみで完了する。
public struct UserDictionaryIndex: Equatable, Sendable {
    /// 空のインデックス。
    public static let empty = UserDictionaryIndex(entries: [])

    /// 登録済みエントリ一覧（ファイル出現順）。
    public let entries: [UserDictionaryEntry]
    /// `katakanaReading` ごとのエントリ配列（同一読み内の順序を保持）。
    private let entriesByKatakanaReading: [String: [UserDictionaryEntry]]
    /// 登録されている読み長（1〜20）のビットマスク。
    private let readingLengthMask: UInt32
    /// 登録されている読みの先頭文字集合。
    private let firstCharacters: Set<Character>
    /// 登録されている読みの最大文字数。
    private let maxStoredReadingLength: Int

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    public init(entries: [UserDictionaryEntry]) {
        self.entries = entries
        var grouped: [String: [UserDictionaryEntry]] = [:]
        grouped.reserveCapacity(entries.count)
        var mask: UInt32 = 0
        var starts = Set<Character>()
        var maxLen = 0

        for entry in entries {
            grouped[entry.katakanaReading, default: []].append(entry)
            let len = entry.katakanaReading.count
            if len >= 1 && len <= UserDictionaryEntry.maxReadingLength {
                mask |= (UInt32(1) << UInt32(len))
                if len > maxLen {
                    maxLen = len
                }
            }
            if let first = entry.katakanaReading.first {
                starts.insert(first)
            }
        }

        self.entriesByKatakanaReading = grouped
        self.readingLengthMask = mask
        self.firstCharacters = starts
        self.maxStoredReadingLength = maxLen
    }

    /// 全角カタカナ化済み入力読みに完全一致するエントリ列を登録順で返す。
    public func exactMatches(forKatakanaReading katakanaReading: String) -> [UserDictionaryEntry] {
        guard !entries.isEmpty, !katakanaReading.isEmpty else {
            return []
        }
        return entriesByKatakanaReading[katakanaReading] ?? []
    }

    /// 全角カタカナ化済み入力読みに部分一致（完全一致を含む）するエントリを
    /// スコープ絞込して返す（完全一致優先 → 読み長降順 → 同一読み内登録順、最大 `maxCount` 件）。
    /// 一致が 0 件なら空配列を返す。
    public func matchingEntries(
        forKatakanaReading katakanaInput: String,
        maxCount: Int = 32
    ) -> [UserDictionaryMatch] {
        guard !entries.isEmpty, !katakanaInput.isEmpty, maxCount > 0 else {
            return []
        }

        let chars = Array(katakanaInput)
        let inputLength = chars.count
        let maxLen = min(inputLength, maxStoredReadingLength)
        guard maxLen >= 1 else {
            return []
        }

        var matchedKeys = Set<String>()
        var matchedGroups: [(reading: String, isExact: Bool, entries: [UserDictionaryEntry])] = []

        // 1. 入力読みの部分文字列をビットマスクと先頭文字で高速照合する。
        for start in 0..<inputLength {
            guard firstCharacters.contains(chars[start]) else {
                continue
            }
            let remaining = inputLength - start
            let upperLen = min(remaining, maxLen)
            for length in 1...upperLen {
                guard (readingLengthMask & (UInt32(1) << UInt32(length))) != 0 else {
                    continue
                }
                let slice = String(chars[start..<(start + length)])
                guard let group = entriesByKatakanaReading[slice],
                      matchedKeys.insert(slice).inserted else {
                    continue
                }
                let isExact = (start == 0 && length == inputLength)
                matchedGroups.append((reading: slice, isExact: isExact, entries: group))
            }
        }

        guard !matchedGroups.isEmpty else {
            return []
        }

        // 2. 完全一致を最優先し、次に読み長降順、同一長なら出現順（先勝ち）で並べる。
        matchedGroups.sort { lhs, rhs in
            if lhs.isExact != rhs.isExact {
                return lhs.isExact && !rhs.isExact
            }
            if lhs.reading.count != rhs.reading.count {
                return lhs.reading.count > rhs.reading.count
            }
            return false
        }

        var results: [UserDictionaryMatch] = []
        results.reserveCapacity(min(maxCount, 16))
        for group in matchedGroups {
            for (sameReadingIndex, entry) in group.entries.enumerated() {
                results.append(
                    UserDictionaryMatch(
                        entry: entry,
                        sameReadingIndex: sameReadingIndex,
                        isExactMatch: group.isExact
                    )
                )
                if results.count >= maxCount {
                    return results
                }
            }
        }
        return results
    }
}

/// 変換エンジンへスレッドセーフに最新の不変ユーザー辞書インデックスを供給するプロトコル。
public protocol UserDictionaryProviding: Sendable {
    func currentIndex() -> UserDictionaryIndex
}

/// 単体テスト・インメモリ構成用の固定ユーザー辞書プロバイダ。
public final class StaticUserDictionaryProvider: UserDictionaryProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var index: UserDictionaryIndex

    public init(entries: [UserDictionaryEntry]) {
        self.index = UserDictionaryIndex(entries: entries)
    }

    public init(index: UserDictionaryIndex = .empty) {
        self.index = index
    }

    public func currentIndex() -> UserDictionaryIndex {
        lock.lock()
        defer { lock.unlock() }
        return index
    }

    public func replace(entries: [UserDictionaryEntry]) {
        let nextIndex = UserDictionaryIndex(entries: entries)
        lock.lock()
        index = nextIndex
        lock.unlock()
    }
}
