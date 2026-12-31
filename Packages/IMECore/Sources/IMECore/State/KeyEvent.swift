import Foundation
import SumiFujiStorage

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

    /// 永続設定の修飾キー配列から `KeyModifier` を生成する。
    public init(settingModifiers: [ShortcutModifierKey]) {
        var flags: KeyModifier = []
        for modifier in settingModifiers {
            switch modifier {
            case .control: flags.insert(.control)
            case .option: flags.insert(.option)
            case .shift: flags.insert(.shift)
            case .command: flags.insert(.command)
            }
        }
        self = flags
    }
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
    /// macOS の物理仮想キーコード（`NSEvent.keyCode` / `HIToolbox` `kVK_*` 相当）。
    /// かな入力時の JIS 物理配列解決に使用する。
    public let physicalKeyCode: UInt16?

    public init(
        key: KeyCode,
        modifiers: KeyModifier = [],
        physicalKeyCode: UInt16? = nil
    ) {
        self.key = key
        self.modifiers = modifiers
        self.physicalKeyCode = physicalKeyCode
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

/// ステートマシンで使用する論理ショートカット定義（文字の大小を区別せず判定）。
public struct KeyShortcut: Equatable, Hashable, Sendable {
    public let key: KeyCode
    public let modifiers: KeyModifier

    public init(key: KeyCode, modifiers: KeyModifier) {
        if case .character(let text) = key {
            self.key = .character(text.lowercased())
        } else {
            self.key = key
        }
        self.modifiers = modifiers
    }

    /// `UserDictionaryShortcutSetting` から有効な `KeyShortcut` を構築する。無効時または検証失敗時は `nil`。
    public init?(setting: UserDictionaryShortcutSetting) {
        guard setting.enabled else {
            return nil
        }
        guard case .success(let validated) = UserDictionaryShortcutSetting.validate(
            key: setting.key,
            modifiers: setting.modifiers,
            enabled: true
        ) else {
            return nil
        }
        self.key = .character(validated.key)
        self.modifiers = KeyModifier(settingModifiers: validated.modifiers)
    }

    /// 受信した `KeyEvent` がこのショートカットに一致するか判定する。
    public func matches(_ event: KeyEvent) -> Bool {
        guard event.modifiers == modifiers else {
            return false
        }
        switch (key, event.key) {
        case (.character(let expected), .character(let actual)):
            return expected == actual.lowercased()
        default:
            return key == event.key
        }
    }
}

/// `InputStateMachine` に注入するショートカット設定セット。
public struct ShortcutConfiguration: Equatable, Hashable, Sendable {
    /// `idle` 状態でユーザー辞書を開くショートカット（`nil` で無効化）。
    public var openUserDictionary: KeyShortcut?

    /// 既定ショートカット構成（`Ctrl + Shift + D`）。
    public static let `default` = ShortcutConfiguration(
        openUserDictionary: KeyShortcut(setting: .defaultShortcut)
    )

    public init(openUserDictionary: KeyShortcut? = KeyShortcut(setting: .defaultShortcut)) {
        self.openUserDictionary = openUserDictionary
    }

    public init(settings: SumiFujiSettings) {
        self.openUserDictionary = KeyShortcut(setting: settings.userDictionaryShortcut)
    }
}

/// `InputStateMachine` に注入する入力方式構成。
/// 入力方式・数字の入力幅・ローマ字ルールテーブルを一貫して受け渡す。
public struct InputConfiguration: Equatable, Hashable, Sendable {
    /// 現在の入力方式（ローマ字入力 / かな入力）。
    public var inputMode: InputMode
    /// ローマ字入力時に適用する不変変換ルールテーブル（既定は `.default`）。
    public var romajiTable: RomajiRuleTable
    /// 日本語入力時の数字（`0-9`）の入力幅設定（既定は `.halfWidth`）。
    public var numberWidthMode: NumberWidthMode

    /// 既定の入力構成（ローマ字入力・既定ローマ字テーブル・半角数字）。
    public static let `default` = InputConfiguration(
        inputMode: .romaji,
        romajiTable: .default,
        numberWidthMode: .halfWidth
    )

    /// 入力方式および数字幅設定からベースローマ字テーブル付きで入力構成を構築する。
    public init(
        inputMode: InputMode = .romaji,
        numberWidthMode: NumberWidthMode = .halfWidth
    ) {
        self.inputMode = inputMode
        self.romajiTable = RomajiRuleTable.baseTable(for: numberWidthMode)
        self.numberWidthMode = numberWidthMode
    }

    /// 明示的なローマ字テーブルを指定して入力構成を構築する。
    public init(
        inputMode: InputMode = .romaji,
        romajiTable: RomajiRuleTable,
        numberWidthMode: NumberWidthMode = .halfWidth
    ) {
        self.inputMode = inputMode
        self.romajiTable = romajiTable
        self.numberWidthMode = numberWidthMode
    }

    /// `SumiFujiSettings` から入力構成を構築する（`romajiCustomEnabled == false` の場合も数字幅設定は維持する）。
    public init(
        settings: SumiFujiSettings,
        romajiTable: RomajiRuleTable
    ) {
        self.inputMode = settings.inputMode
        self.numberWidthMode = settings.numberWidthMode
        self.romajiTable = settings.romajiCustomEnabled
            ? romajiTable
            : RomajiRuleTable.baseTable(for: settings.numberWidthMode)
    }

    /// `SumiFujiSettings` からカスタムルールなしの入力構成を構築する。
    public init(settings: SumiFujiSettings) {
        self.inputMode = settings.inputMode
        self.numberWidthMode = settings.numberWidthMode
        self.romajiTable = RomajiRuleTable.baseTable(for: settings.numberWidthMode)
    }
}
