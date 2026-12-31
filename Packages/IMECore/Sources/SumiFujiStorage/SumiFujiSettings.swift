import Foundation

/// テキスト入力方式（ローマ字入力 / かな入力）。
public enum InputMode: String, CaseIterable, Equatable, Hashable, Codable, Sendable, Identifiable {
    /// ローマ字入力（既定）。
    case romaji
    /// かな入力（JIS かな標準配列）。
    case kana

    public var id: String { rawValue }

    /// UI 表示用名称。
    public var displayName: String {
        switch self {
        case .romaji:
            return "ローマ字入力"
        case .kana:
            return "かな入力（JIS 配列）"
        }
    }
}

/// 日本語入力時の数字（`0-9`）の入力幅設定。
public enum NumberWidthMode: String, CaseIterable, Equatable, Hashable, Codable, Sendable, Identifiable {
    /// 半角数字（`0-9`、既定）。
    case halfWidth
    /// 全角数字（`０-９`）。
    case fullWidth

    public var id: String { rawValue }

    /// UI 表示用名称。
    public var displayName: String {
        switch self {
        case .halfWidth:
            return "半角（既定）"
        case .fullWidth:
            return "全角"
        }
    }
}

/// `~/Library/Application Support/SumiFuji/settings.json` に永続化する設定モデル。
/// 欠損キーがあっても安全に既定値へフォールバックしてデコードする。
public struct SumiFujiSettings: Equatable, Hashable, Codable, Sendable {
    public static let currentSchemaVersion = 1

    /// 設定スキーマバージョン（将来拡張用）。
    public var schemaVersion: Int
    /// Accessibility API による周囲文脈読み込み（最大 2,000 文字）を有効にするか。
    public var accessibilityContextEnabled: Bool
    /// 入力方式（ローマ字入力 / かな入力）。
    public var inputMode: InputMode
    /// ローマ字カスタムテーブル（`romaji_custom.tsv`）を有効にするか（既定 `true`）。
    public var romajiCustomEnabled: Bool
    /// ユーザー辞書を直接開くショートカット設定。
    public var userDictionaryShortcut: UserDictionaryShortcutSetting
    /// 日本語入力時の数字（`0-9`）の入力幅設定（既定 `.halfWidth`）。
    public var numberWidthMode: NumberWidthMode

    /// 既定設定（周囲文脈読み込み ON・ローマ字入力・数字半角・ローマ字カスタム ON・ユーザー辞書ショートカット `Ctrl+Shift+D` 有効・スキーマバージョン 1）。
    public static let `default` = SumiFujiSettings()

    public init(
        schemaVersion: Int = SumiFujiSettings.currentSchemaVersion,
        accessibilityContextEnabled: Bool = true,
        inputMode: InputMode = .romaji,
        romajiCustomEnabled: Bool = true,
        userDictionaryShortcut: UserDictionaryShortcutSetting = .defaultShortcut,
        numberWidthMode: NumberWidthMode = .halfWidth
    ) {
        self.schemaVersion = schemaVersion > 0 ? schemaVersion : Self.currentSchemaVersion
        self.accessibilityContextEnabled = accessibilityContextEnabled
        self.inputMode = inputMode
        self.romajiCustomEnabled = romajiCustomEnabled
        self.userDictionaryShortcut = userDictionaryShortcut
        self.numberWidthMode = numberWidthMode
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case accessibilityContextEnabled
        case inputMode
        case romajiCustomEnabled
        case userDictionaryShortcut
        case numberWidthMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion))
            ?? Self.currentSchemaVersion
        let decodedContextEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .accessibilityContextEnabled))
            ?? true
        let decodedRawInputMode = try? container.decodeIfPresent(String.self, forKey: .inputMode)
        let decodedInputMode = decodedRawInputMode.flatMap { InputMode(rawValue: $0) } ?? .romaji
        let decodedRomajiCustomEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .romajiCustomEnabled))
            ?? true
        let decodedShortcut = (try? container.decodeIfPresent(
            UserDictionaryShortcutSetting.self,
            forKey: .userDictionaryShortcut
        )) ?? .defaultShortcut
        let decodedRawNumberWidthMode = try? container.decodeIfPresent(String.self, forKey: .numberWidthMode)
        let decodedNumberWidthMode = decodedRawNumberWidthMode.flatMap { NumberWidthMode(rawValue: $0) } ?? .halfWidth
        self.schemaVersion = decodedVersion > 0 ? decodedVersion : Self.currentSchemaVersion
        self.accessibilityContextEnabled = decodedContextEnabled
        self.inputMode = decodedInputMode
        self.romajiCustomEnabled = decodedRomajiCustomEnabled
        self.userDictionaryShortcut = decodedShortcut
        self.numberWidthMode = decodedNumberWidthMode
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(accessibilityContextEnabled, forKey: .accessibilityContextEnabled)
        try container.encode(inputMode, forKey: .inputMode)
        try container.encode(romajiCustomEnabled, forKey: .romajiCustomEnabled)
        try container.encode(userDictionaryShortcut, forKey: .userDictionaryShortcut)
        try container.encode(numberWidthMode, forKey: .numberWidthMode)
    }
}

/// 設定ファイル読み込み結果のスナップショット。
public struct SettingsLoadResult: Equatable, Sendable {
    public let settings: SumiFujiSettings
    public let fileExists: Bool
    public let didFallbackFromCorruptJSON: Bool

    public init(
        settings: SumiFujiSettings,
        fileExists: Bool,
        didFallbackFromCorruptJSON: Bool
    ) {
        self.settings = settings
        self.fileExists = fileExists
        self.didFallbackFromCorruptJSON = didFallbackFromCorruptJSON
    }
}

/// `settings.json` の読み書きと `(mtime, size, inode)` ベースの軽量変更検知を担うスレッドセーフストア。
public final class SettingsStore: @unchecked Sendable {
    /// 防御的最大設定ファイルサイズ（64 KB）。異常な巨大ファイルの読み込みを防ぐ。
    public static let maxFileSizeBytes: UInt64 = 64 * 1024

    public let paths: SumiFujiPaths
    private let lock = NSLock()
    private var cachedSettings: SumiFujiSettings = .default
    private var cachedDidFallbackFromCorruptJSON = false
    private var cachedFileExists = false
    private var lastFingerprint: FileFingerprint?
    private var hasLoadedOnce = false
    private var lastCheckTime: CFAbsoluteTime = 0

    public init(paths: SumiFujiPaths = .default) {
        self.paths = paths
        _ = reloadIfChanged()
    }

    /// 現在キャッシュされている設定をディスク I/O なしで即座に返す（メインスレッド・変換ホットパス向け）。
    public func currentSettings() -> SumiFujiSettings {
        lock.lock()
        defer { lock.unlock() }
        return cachedSettings
    }

    /// 現在の設定と読み込み状態スナップショットを返す。
    public func currentSnapshot() -> SettingsLoadResult {
        lock.lock()
        defer { lock.unlock() }
        return SettingsLoadResult(
            settings: cachedSettings,
            fileExists: cachedFileExists,
            didFallbackFromCorruptJSON: cachedDidFallbackFromCorruptJSON
        )
    }

    /// `(mtime, size, inode)` の変化を検知した場合のみ `settings.json` を再読み込みする。
    /// - Returns: 再読み込み（またはファイル削除による既定値リセット）が発生した場合は `true`。
    @discardableResult
    public func reloadIfChanged() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        let currentFingerprint = FileFingerprint.capture(at: paths.settingsFileURL)

        lock.lock()
        let shouldReload = !hasLoadedOnce || currentFingerprint != lastFingerprint
        lastCheckTime = now
        lock.unlock()

        guard shouldReload else {
            return false
        }

        let loaded = loadFromDisk(fingerprint: currentFingerprint)

        lock.lock()
        cachedSettings = loaded.settings
        cachedFileExists = loaded.fileExists
        cachedDidFallbackFromCorruptJSON = loaded.didFallbackFromCorruptJSON
        lastFingerprint = currentFingerprint
        hasLoadedOnce = true
        lastCheckTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()
        return true
    }

    /// 前回チェックから `minInterval` 秒以上経過している場合のみ変更検知を行う（スロットル付き）。
    @discardableResult
    public func reloadIfNeeded(minInterval: TimeInterval) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let elapsed = now - lastCheckTime
        let alreadyLoaded = hasLoadedOnce
        lock.unlock()

        if alreadyLoaded && elapsed < max(0, minInterval) {
            return false
        }
        return reloadIfChanged()
    }

    /// メタデータ一致に関わらず強制再読み込みする。
    @discardableResult
    public func forceReload() -> SettingsLoadResult {
        let currentFingerprint = FileFingerprint.capture(at: paths.settingsFileURL)
        let loaded = loadFromDisk(fingerprint: currentFingerprint)

        lock.lock()
        cachedSettings = loaded.settings
        cachedFileExists = loaded.fileExists
        cachedDidFallbackFromCorruptJSON = loaded.didFallbackFromCorruptJSON
        lastFingerprint = currentFingerprint
        hasLoadedOnce = true
        lastCheckTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()
        return loaded
    }

    /// 設定を整形済み UTF-8 JSON として atomic に保存し、メモリキャッシュを更新する。
    public func save(_ settings: SumiFujiSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var encoded = try encoder.encode(settings)
        encoded.append(0x0A) // 末尾 LF
        try SumiFujiAtomicFileWriter.write(encoded, to: paths.settingsFileURL)

        let updatedFingerprint = FileFingerprint.capture(at: paths.settingsFileURL)
        lock.lock()
        cachedSettings = settings
        cachedFileExists = true
        cachedDidFallbackFromCorruptJSON = false
        lastFingerprint = updatedFingerprint
        hasLoadedOnce = true
        lastCheckTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    // MARK: - 内部読み込み

    private func loadFromDisk(fingerprint: FileFingerprint?) -> SettingsLoadResult {
        guard let fingerprint else {
            return SettingsLoadResult(
                settings: .default,
                fileExists: false,
                didFallbackFromCorruptJSON: false
            )
        }
        guard fingerprint.fileSize <= Self.maxFileSizeBytes else {
            return SettingsLoadResult(
                settings: .default,
                fileExists: true,
                didFallbackFromCorruptJSON: true
            )
        }

        guard let data = try? Data(contentsOf: paths.settingsFileURL) else {
            return SettingsLoadResult(
                settings: .default,
                fileExists: true,
                didFallbackFromCorruptJSON: true
            )
        }

        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode(SumiFujiSettings.self, from: data) {
            return SettingsLoadResult(
                settings: decoded,
                fileExists: true,
                didFallbackFromCorruptJSON: false
            )
        }

        // 破損 JSON 時はクラッシュさせず、元ファイルも破壊せずに既定値へフォールバックする。
        return SettingsLoadResult(
            settings: .default,
            fileExists: true,
            didFallbackFromCorruptJSON: true
        )
    }
}
