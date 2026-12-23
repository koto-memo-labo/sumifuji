import Foundation

/// AppKit / NSEvent に依存しない修飾キーの表現。
public struct KeyModifier: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let shift = KeyModifier(rawValue: 1 << 0)
    public static let control = KeyModifier(rawValue: 1 << 1)
    public static let option = KeyModifier(rawValue: 1 << 2)
    public static let command = KeyModifier(rawValue: 1 << 3)
}

/// IMECore で扱う論理キー種別。
public enum KeyCode: Equatable, Hashable, Sendable {
    /// 通常の文字キー（英字・数字・記号）。
    case character(String)
    case space
    case enter
    case escape
    case backspace
    case upArrow
    case downArrow
    case leftArrow
    case rightArrow
    /// ファンクションキー（例: F6 は 6）。
    case functionKey(Int)
    /// 上記以外の未対応キー。
    case other
}

/// 入力状態ステートマシンへ渡す純粋なキーイベント。
public struct KeyEvent: Equatable, Hashable, Sendable {
    public let key: KeyCode
    public let modifiers: KeyModifier

    public init(key: KeyCode, modifiers: KeyModifier = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// `Shift + ASCII英字` であるかどうかを判定する。
    /// `Cmd` / `Ctrl` / `Option` を併用している場合や記号・数字は `false` を返す。
    public var isShiftAsciiLetter: Bool {
        guard modifiers == .shift else {
            return false
        }
        guard case .character(let text) = key,
              text.count == 1,
              let scalar = text.unicodeScalars.first,
              text.unicodeScalars.count == 1,
              scalar.isASCII else {
            return false
        }
        let value = scalar.value
        let isUpper = (value >= 0x41 && value <= 0x5A)
        let isLower = (value >= 0x61 && value <= 0x7A)
        return isUpper || isLower
    }
}
