import AppKit
import IMECore

/// `NSEvent` を `IMECore` の純粋な `KeyEvent` へ変換するマッパー。
enum KeyEventMapper {
    // macOS 仮想キーコード定数
    private enum VirtualKeyCode {
        static let returnKey: UInt16 = 36
        static let ansiL: UInt16 = 37
        static let ansiJ: UInt16 = 38
        static let ansiK: UInt16 = 40
        static let tab: UInt16 = 48
        static let space: UInt16 = 49
        static let delete: UInt16 = 51
        static let escape: UInt16 = 53
        static let keypadClear: UInt16 = 71
        static let keypadEnter: UInt16 = 76
        static let f6: UInt16 = 97
        static let f7: UInt16 = 98
        static let f8: UInt16 = 100
        static let f9: UInt16 = 101
        static let jisEisu: UInt16 = 102
        static let jisKana: UInt16 = 104
        static let f10: UInt16 = 109
        static let help: UInt16 = 114
        static let home: UInt16 = 115
        static let pageUp: UInt16 = 116
        static let forwardDelete: UInt16 = 117
        static let end: UInt16 = 119
        static let pageDown: UInt16 = 121
        static let leftArrow: UInt16 = 123
        static let rightArrow: UInt16 = 124
        static let downArrow: UInt16 = 125
        static let upArrow: UInt16 = 126
    }

    /// キーダウンイベントを `KeyEvent` へ変換する。キーダウン以外は `nil` を返す。
    static func map(_ event: NSEvent) -> KeyEvent? {
        guard event.type == .keyDown else {
            return nil
        }

        let modifiers = mapModifiers(event.modifierFlags)
        let keyCode = mapKeyCode(event, modifiers: modifiers)
        return KeyEvent(key: keyCode, modifiers: modifiers)
    }

    private static func mapModifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifier {
        var result: KeyModifier = []
        if flags.contains(.shift) {
            result.insert(.shift)
        }
        if flags.contains(.control) {
            result.insert(.control)
        }
        if flags.contains(.option) {
            result.insert(.option)
        }
        if flags.contains(.command) {
            result.insert(.command)
        }
        return result
    }

    private static func mapKeyCode(_ event: NSEvent, modifiers: KeyModifier) -> KeyCode {
        switch event.keyCode {
        case VirtualKeyCode.space:
            return .space
        case VirtualKeyCode.returnKey, VirtualKeyCode.keypadEnter:
            return .enter
        case VirtualKeyCode.escape:
            return .escape
        case VirtualKeyCode.delete:
            return .backspace
        case VirtualKeyCode.upArrow:
            return .upArrow
        case VirtualKeyCode.downArrow:
            return .downArrow
        case VirtualKeyCode.leftArrow:
            return .leftArrow
        case VirtualKeyCode.rightArrow:
            return .rightArrow
        case VirtualKeyCode.f6:
            return .functionKey(6)
        case VirtualKeyCode.f7:
            return .functionKey(7)
        case VirtualKeyCode.f8:
            return .functionKey(8)
        case VirtualKeyCode.f9:
            return .functionKey(9)
        case VirtualKeyCode.f10:
            return .functionKey(10)
        case VirtualKeyCode.tab,
             VirtualKeyCode.keypadClear,
             VirtualKeyCode.jisEisu,
             VirtualKeyCode.jisKana,
             VirtualKeyCode.help,
             VirtualKeyCode.home,
             VirtualKeyCode.pageUp,
             VirtualKeyCode.forwardDelete,
             VirtualKeyCode.end,
             VirtualKeyCode.pageDown:
            return .other
        default:
            break
        }

        let rawCharacters: String?
        if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
            let candidate = event.charactersIgnoringModifiers
            if let candidate, !candidate.isEmpty, isPrintable(candidate) {
                rawCharacters = candidate
            } else if modifiers == .control, let fallback = controlShortcutFallbackCharacter(for: event.keyCode) {
                rawCharacters = fallback
            } else {
                rawCharacters = event.characters
            }
        } else {
            rawCharacters = event.characters
        }

        guard let characters = rawCharacters, !characters.isEmpty, isPrintable(characters) else {
            return .other
        }
        return .character(characters)
    }

    /// `Ctrl + J / K / L` 押下時に `charactersIgnoringModifiers` が制御文字を返す環境向けのフォールバック。
    private static func controlShortcutFallbackCharacter(for keyCode: UInt16) -> String? {
        switch keyCode {
        case VirtualKeyCode.ansiJ:
            return "j"
        case VirtualKeyCode.ansiK:
            return "k"
        case VirtualKeyCode.ansiL:
            return "l"
        default:
            return nil
        }
    }

    /// 制御文字および macOS ファンクションキー用の私用領域スカラーを除外する。
    private static func isPrintable(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value == 0x7F {
                return false
            }
            if value >= 0xF700 && value <= 0xF8FF {
                return false
            }
        }
        return true
    }
}
