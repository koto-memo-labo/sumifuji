import AppKit
import Carbon
import IMECore

/// `NSEvent` を `IMECore` の純粋な `KeyEvent` へ変換するマッパー。
enum KeyEventMapper {
    // macOS 仮想キーコード定数
    private enum VirtualKeyCode {
        static let returnKey: UInt16 = 36
        static let tab: UInt16 = 48
        static let space: UInt16 = 49
        static let delete: UInt16 = 51
        static let escape: UInt16 = 53
        static let keypadClear: UInt16 = 71
        static let keypadEnter: UInt16 = 76
        static let jisYen: UInt16 = 93
        static let jisUnderscore: UInt16 = 94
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
    /// JIS かな配列（`kVK_JIS_Yen = 93` / `kVK_JIS_Underscore = 94` 含む）で確実に物理キーを解決できるよう、
    /// `event.characters` の有無にかかわらず `physicalKeyCode: event.keyCode` を常に保持する。
    static func map(_ event: NSEvent) -> KeyEvent? {
        guard event.type == .keyDown else {
            return nil
        }

        let modifiers = mapModifiers(event.modifierFlags)
        let keyCode = mapKeyCode(event, modifiers: modifiers)
        return KeyEvent(
            key: keyCode,
            modifiers: modifiers,
            physicalKeyCode: event.keyCode
        )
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
        case VirtualKeyCode.jisYen,
             VirtualKeyCode.jisUnderscore:
            // JIS 固有キーは characters が空または非印字になってもドロップせず .other + physicalKeyCode で渡す。
            if let characters = event.characters, !characters.isEmpty, isPrintable(characters) {
                return .character(characters)
            }
            return .other
        default:
            break
        }

        let rawCharacters: String?
        if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
            let candidate = event.charactersIgnoringModifiers
            if modifiers.contains(.control) || modifiers.contains(.option) {
                if let candidate, isASCIIAlphanumeric(candidate) {
                    rawCharacters = candidate.lowercased()
                } else if let fallback = asciiAlphanumericFallbackCharacter(for: event.keyCode) {
                    rawCharacters = fallback
                } else if let candidate, !candidate.isEmpty, isPrintable(candidate) {
                    rawCharacters = candidate
                } else {
                    rawCharacters = event.characters
                }
            } else if let candidate, !candidate.isEmpty, isPrintable(candidate) {
                rawCharacters = candidate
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

    private static func isASCIIAlphanumeric(_ text: String) -> Bool {
        guard text.count == 1,
              text.unicodeScalars.count == 1,
              let scalar = text.unicodeScalars.first,
              scalar.isASCII else {
            return false
        }
        let value = scalar.value
        return (0x30...0x39).contains(value)
            || (0x41...0x5A).contains(value)
            || (0x61...0x7A).contains(value)
    }

    /// `Ctrl` / `Option`（＋`Shift`）併用時に `charactersIgnoringModifiers` が制御文字や
    /// シフト後記号を返す環境向けの、英数字（A〜Z・0〜9）仮想キーコードフォールバック。
    private static func asciiAlphanumericFallbackCharacter(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "a"
        case kVK_ANSI_B: return "b"
        case kVK_ANSI_C: return "c"
        case kVK_ANSI_D: return "d"
        case kVK_ANSI_E: return "e"
        case kVK_ANSI_F: return "f"
        case kVK_ANSI_G: return "g"
        case kVK_ANSI_H: return "h"
        case kVK_ANSI_I: return "i"
        case kVK_ANSI_J: return "j"
        case kVK_ANSI_K: return "k"
        case kVK_ANSI_L: return "l"
        case kVK_ANSI_M: return "m"
        case kVK_ANSI_N: return "n"
        case kVK_ANSI_O: return "o"
        case kVK_ANSI_P: return "p"
        case kVK_ANSI_Q: return "q"
        case kVK_ANSI_R: return "r"
        case kVK_ANSI_S: return "s"
        case kVK_ANSI_T: return "t"
        case kVK_ANSI_U: return "u"
        case kVK_ANSI_V: return "v"
        case kVK_ANSI_W: return "w"
        case kVK_ANSI_X: return "x"
        case kVK_ANSI_Y: return "y"
        case kVK_ANSI_Z: return "z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        default: return nil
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
