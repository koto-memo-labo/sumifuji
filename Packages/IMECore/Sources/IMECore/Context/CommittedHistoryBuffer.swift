import Foundation

/// Accessibility 権限が未許可またはテキスト取得不可のアプリ向けフォールバック用確定履歴バッファ。
/// 履歴はメモリ上のみで保持し、最大文字数を超えた古い文字は先頭から切り捨てる。
public struct CommittedHistoryBuffer: Equatable, Sendable {
    /// デフォルトの最大保持文字数。
    public static let defaultMaxCharacterCount = 2_000

    /// 保持する最大文字数。
    public let maxCharacterCount: Int

    private var buffer: String

    public init(maxCharacterCount: Int = CommittedHistoryBuffer.defaultMaxCharacterCount) {
        self.maxCharacterCount = max(0, maxCharacterCount)
        self.buffer = ""
    }

    /// 現在保持している確定履歴文字列。
    public var currentText: String {
        buffer
    }

    /// 履歴が空かどうか。
    public var isEmpty: Bool {
        buffer.isEmpty
    }

    /// 現在保持している文字数。
    public var count: Int {
        buffer.count
    }

    /// 確定文字列を末尾へ追加する。
    /// `isSecureField` が `true` の場合はプライバシー保護のため記録を完全にスキップする。
    public mutating func append(_ committedText: String, isSecureField: Bool = false) {
        guard !isSecureField, !committedText.isEmpty, maxCharacterCount > 0 else {
            return
        }
        buffer.append(committedText)
        let overflow = buffer.count - maxCharacterCount
        if overflow > 0 {
            buffer.removeFirst(overflow)
        }
    }

    /// 直近の指定文字数だけを末尾から取得する。
    public func recentText(maxLength: Int) -> String {
        guard maxLength > 0, !buffer.isEmpty else {
            return ""
        }
        if buffer.count <= maxLength {
            return buffer
        }
        return String(buffer.suffix(maxLength))
    }

    /// 保持している履歴をすべて消去する。
    public mutating func clear() {
        buffer.removeAll()
    }
}
