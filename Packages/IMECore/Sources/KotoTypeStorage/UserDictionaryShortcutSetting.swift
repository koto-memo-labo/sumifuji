import Foundation

/// ショートカット設定で永続化・表示する修飾キー種別。
public enum ShortcutModifierKey: String, CaseIterable, Equatable, Hashable, Codable, Sendable {
    case control
    case option
    case shift
    case command

    /// macOS 標準の表記順（⌃ ⌥ ⇧ ⌘）。
    public static let canonicalOrder: [ShortcutModifierKey] = [
        .control,
        .option,
        .shift,
        .command,
    ]

    /// UI 表示用の記号表記。
    public var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    /// 説明文向けのキー名称。
    public var displayName: String {
        switch self {
        case .control: "Ctrl"
        case .option: "Option"
        case .shift: "Shift"
        case .command: "Cmd"
        }
    }
}

/// ユーザー辞書ショートカットのバリデーションエラー。
public enum ShortcutValidationError: Error, Equatable, Sendable, LocalizedError {
    case invalidKey
    case missingRequiredModifier
    case conflictsWithKotoTypeBuiltin

    public var errorDescription: String? {
        switch self {
        case .invalidKey:
            return "英数字（A〜Z、0〜9）のみ設定できます。スペース・Enter・Tab・矢印などの特殊キーは使用できません。"
        case .missingRequiredModifier:
            return "Control（⌃）または Option（⌥）を 1 つ以上含めてください（修飾なし・Shift のみ・Command のみは設定できません）。"
        case .conflictsWithKotoTypeBuiltin:
            return "KotoType の既定ショートカット（Ctrl+J / Ctrl+K / Ctrl+L）と競合するため設定できません。"
        }
    }
}

/// ユーザー辞書を開くショートカットの永続設定モデル（`settings.json` に保存）。
public struct UserDictionaryShortcutSetting: Equatable, Hashable, Codable, Sendable {
    /// 既定ショートカット（有効・`Ctrl + Shift + D`）。
    public static let defaultShortcut = UserDictionaryShortcutSetting(
        enabled: true,
        key: "d",
        modifiers: [.control, .shift]
    )

    /// KotoType 本体の未確定／変換中種別変換と競合する `Ctrl` 単体キー。
    private static let reservedControlOnlyKeys: Set<String> = ["j", "k", "l"]

    /// ショートカット機能が有効かどうか。
    public var enabled: Bool
    /// 正規化済み小文字 ASCII 英数字 1 文字（`"a"`〜`"z"` または `"0"`〜`"9"`）。
    public var key: String
    /// 重複排除・正規化順（`control`, `option`, `shift`, `command`）の修飾キー配列。
    public var modifiers: [ShortcutModifierKey]

    public init(
        enabled: Bool = true,
        key: String = UserDictionaryShortcutSetting.defaultShortcut.key,
        modifiers: [ShortcutModifierKey] = UserDictionaryShortcutSetting.defaultShortcut.modifiers
    ) {
        if case .success(let validated) = Self.validate(key: key, modifiers: modifiers, enabled: enabled) {
            self = validated
        } else {
            self.enabled = enabled
            self.key = Self.defaultShortcut.key
            self.modifiers = Self.defaultShortcut.modifiers
        }
    }

    private init(validatedEnabled: Bool, normalizedKey: String, canonicalModifiers: [ShortcutModifierKey]) {
        self.enabled = validatedEnabled
        self.key = normalizedKey
        self.modifiers = canonicalModifiers
    }

    /// 入力されたキーと修飾キーを安全検証して設定値を生成する。
    public static func validate(
        key rawKey: String,
        modifiers rawModifiers: [ShortcutModifierKey],
        enabled: Bool = true
    ) -> Result<UserDictionaryShortcutSetting, ShortcutValidationError> {
        guard let normalizedKey = normalizeASCIIAlphanumericKey(rawKey) else {
            return .failure(.invalidKey)
        }

        let canonicalModifiers = canonicalizeModifiers(rawModifiers)
        guard canonicalModifiers.contains(.control) || canonicalModifiers.contains(.option) else {
            return .failure(.missingRequiredModifier)
        }

        if canonicalModifiers == [.control], reservedControlOnlyKeys.contains(normalizedKey) {
            return .failure(.conflictsWithKotoTypeBuiltin)
        }

        return .success(
            UserDictionaryShortcutSetting(
                validatedEnabled: enabled,
                normalizedKey: normalizedKey,
                canonicalModifiers: canonicalModifiers
            )
        )
    }

    /// 修飾キーが 1 つだけ（例: `Option+D` / `Ctrl+D`）で他アプリや記号入力と衝突しやすい場合に `true`。
    public var hasSingleModifierConflictWarning: Bool {
        modifiers.count == 1
    }

    /// 記号表記のショートカット文字列（例: `⌃⇧D`）。
    public var displaySymbols: String {
        let modText = modifiers.map(\.symbol).joined()
        return modText + key.uppercased()
    }

    /// 可読表記のショートカット文字列（例: `Ctrl+Shift+D`）。
    public var readableLabel: String {
        let parts = modifiers.map(\.displayName) + [key.uppercased()]
        return parts.joined(separator: "+")
    }

    // MARK: - Codable（欠損・不正値に対する安全フォールバック）

    private enum CodingKeys: String, CodingKey {
        case enabled
        case key
        case modifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        let decodedKey = try? container.decodeIfPresent(String.self, forKey: .key)
        let decodedRawModifiers = try? container.decodeIfPresent([String].self, forKey: .modifiers)

        if let decodedKey, let decodedRawModifiers {
            let parsedModifiers = decodedRawModifiers.compactMap { ShortcutModifierKey(rawValue: $0) }
            if parsedModifiers.count == decodedRawModifiers.count,
               case .success(let validated) = Self.validate(
                   key: decodedKey,
                   modifiers: parsedModifiers,
                   enabled: decodedEnabled
               ) {
                self = validated
                return
            }
        }

        // 不正値または欠損時は enabled のみ尊重し、キーバインドは安全な既定値へフォールバックする。
        self.enabled = decodedEnabled
        self.key = Self.defaultShortcut.key
        self.modifiers = Self.defaultShortcut.modifiers
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(key, forKey: .key)
        try container.encode(modifiers, forKey: .modifiers)
    }

    // MARK: - ヘルパー

    /// ASCII 英数字 1 文字を小文字へ正規化する。対象外は `nil`。
    public static func normalizeASCIIAlphanumericKey(_ rawKey: String) -> String? {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1,
              trimmed.unicodeScalars.count == 1,
              let scalar = trimmed.unicodeScalars.first,
              scalar.isASCII else {
            return nil
        }
        let value = scalar.value
        let isDigit = (0x30...0x39).contains(value)
        let isUpper = (0x41...0x5A).contains(value)
        let isLower = (0x61...0x7A).contains(value)
        guard isDigit || isUpper || isLower else {
            return nil
        }
        return trimmed.lowercased()
    }

    public static func canonicalizeModifiers(_ rawModifiers: [ShortcutModifierKey]) -> [ShortcutModifierKey] {
        let set = Set(rawModifiers)
        return ShortcutModifierKey.canonicalOrder.filter { set.contains($0) }
    }
}
