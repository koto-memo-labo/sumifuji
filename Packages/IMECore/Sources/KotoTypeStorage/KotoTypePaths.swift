import Darwin
import Foundation

/// KotoType の永続データ保存先パス（`~/Library/Application Support/KotoType/` 配下）を管理する純粋モデル。
/// テスト時は `baseDirectoryURL` を差し替えて実ユーザー環境を汚染せずに検証できる。
public struct KotoTypePaths: Equatable, Hashable, Sendable {
    /// 標準のアプリケーションサポートディレクトリ名。
    public static let applicationDirectoryName = "KotoType"
    /// ユーザー辞書 TSV ファイル名。
    public static let userDictionaryFileName = "user_dictionary.tsv"
    /// ローマ字カスタム TSV ファイル名。
    public static let romajiCustomFileName = "romaji_custom.tsv"
    /// 設定 JSON ファイル名。
    public static let settingsFileName = "settings.json"
    /// ローカル GGUF モデル配置ディレクトリ名。
    public static let modelsDirectoryName = "Models"

    /// ベースディレクトリ（通常は `~/Library/Application Support/KotoType/`）。
    public let baseDirectoryURL: URL

    /// 現在のユーザー環境における既定パス。
    public static var `default`: KotoTypePaths {
        KotoTypePaths(
            baseDirectoryURL: defaultBaseDirectoryURL(
                homeDirectoryURL: FileManager.default.homeDirectoryForCurrentUser
            )
        )
    }

    public static func defaultBaseDirectoryURL(
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(applicationDirectoryName, isDirectory: true)
            .standardizedFileURL
    }

    public init(baseDirectoryURL: URL) {
        self.baseDirectoryURL = baseDirectoryURL.standardizedFileURL
    }

    /// ユーザー辞書 TSV ファイルの URL（`user_dictionary.tsv`）。
    public var userDictionaryFileURL: URL {
        baseDirectoryURL
            .appendingPathComponent(Self.userDictionaryFileName, isDirectory: false)
            .standardizedFileURL
    }

    /// ローマ字カスタム TSV ファイルの URL（`romaji_custom.tsv`）。
    public var romajiCustomFileURL: URL {
        baseDirectoryURL
            .appendingPathComponent(Self.romajiCustomFileName, isDirectory: false)
            .standardizedFileURL
    }

    /// 設定 JSON ファイルの URL（`settings.json`）。
    public var settingsFileURL: URL {
        baseDirectoryURL
            .appendingPathComponent(Self.settingsFileName, isDirectory: false)
            .standardizedFileURL
    }

    /// ローカル GGUF モデル配置ディレクトリの URL（`Models/`）。
    public var modelsDirectoryURL: URL {
        baseDirectoryURL
            .appendingPathComponent(Self.modelsDirectoryName, isDirectory: true)
            .standardizedFileURL
    }
}

/// ファイルの変更検知に用いる `(mtime, size, inode)` スナップショット。
/// ナノ秒精度の更新時刻・ファイルサイズ・inode 番号を比較し、同一秒内の連続保存や atomic 置換も確実に検知する。
public struct FileFingerprint: Equatable, Hashable, Sendable {
    public let modificationTimeSeconds: Int64
    public let modificationTimeNanoseconds: Int64
    public let fileSize: UInt64
    public let inode: UInt64

    public init(
        modificationTimeSeconds: Int64,
        modificationTimeNanoseconds: Int64,
        fileSize: UInt64,
        inode: UInt64
    ) {
        self.modificationTimeSeconds = modificationTimeSeconds
        self.modificationTimeNanoseconds = modificationTimeNanoseconds
        self.fileSize = fileSize
        self.inode = inode
    }

    /// 指定 URL の通常ファイルメタデータを取得する。ファイル不在・ディレクトリ・取得不可時は `nil` を返す。
    public static func capture(at url: URL) -> FileFingerprint? {
        guard url.isFileURL else {
            return nil
        }
        var statBuf = stat()
        let result = url.path.withCString { cPath in
            stat(cPath, &statBuf)
        }
        guard result == 0 else {
            return nil
        }
        // 通常ファイル以外（ディレクトリ等）は除外する。
        guard (statBuf.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        let size = statBuf.st_size >= 0 ? UInt64(statBuf.st_size) : 0
        return FileFingerprint(
            modificationTimeSeconds: Int64(statBuf.st_mtimespec.tv_sec),
            modificationTimeNanoseconds: Int64(statBuf.st_mtimespec.tv_nsec),
            fileSize: size,
            inode: UInt64(statBuf.st_ino)
        )
    }
}

/// 永続ファイルを親ディレクトリ作成＋一時ファイルからの atomic 置換で安全に書き出すヘルパー。
public enum KotoTypeAtomicFileWriter {
    public static func write(
        _ data: Data,
        to fileURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let standardizedURL = fileURL.standardizedFileURL
        let directoryURL = standardizedURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        try data.write(to: standardizedURL, options: [.atomic])
    }
}

/// `KotoType` 本体と `KotoTypeSettings` 間で共有するローカル通知定数。
/// プライバシー保護のため、通知には本文・登録語・ファイルパスを一切乗せず、
/// 通知名と最小限の権限状態フラグ（Bool）のみをやり取りする。
public enum KotoTypeIPCConstants {
    /// KotoType 本体（IME）の Bundle ID。
    public static let mainAppBundleIdentifier = "io.github.koto-memo-labo.inputmethod.KotoType"
    /// 設定アプリ（別プロセス）の Bundle ID。
    public static let settingsAppBundleIdentifier = "io.github.koto-memo-labo.inputmethod.KotoType.Settings"

    /// ユーザー辞書 TSV 更新通知（ペイロードなし）。
    public static let userDictionaryDidChangeNotification = Notification.Name(
        "io.github.koto-memo-labo.KotoType.userDictionaryDidChange"
    )
    /// ローマ字カスタム TSV 更新通知（ペイロードなし）。
    public static let romajiCustomDidChangeNotification = Notification.Name(
        "io.github.koto-memo-labo.KotoType.romajiCustomDidChange"
    )
    /// 設定 JSON 更新通知（ペイロードなし）。
    public static let settingsDidChangeNotification = Notification.Name(
        "io.github.koto-memo-labo.KotoType.settingsDidChange"
    )
    /// 設定アプリ起動中に既存ウィンドウを前面化する通知（ペイロードなし）。
    public static let openSettingsWindowNotification = Notification.Name(
        "io.github.koto-memo-labo.KotoType.openSettingsWindow"
    )
    /// `KotoType` 本体の Accessibility 権限状態問い合わせ通知（ペイロードなし）。
    public static let accessibilityStatusRequestNotification = Notification.Name(
        "io.github.koto-memo-labo.KotoType.accessibilityStatusRequest"
    )
    /// `KotoType` 本体の Accessibility 権限状態応答通知（`accessibilityTrustedUserInfoKey` の Bool のみ）。
    public static let accessibilityStatusResponseNotification = Notification.Name(
        "io.github.koto-memo-labo.KotoType.accessibilityStatusResponse"
    )
    /// 応答通知の `userInfo` に格納する最小限の Bool フラグキー。
    public static let accessibilityTrustedUserInfoKey = "trusted"

    /// ローカル IPC ソケットファイル名。
    public static let settingsIPCSocketFileName = "settings.sock"

    /// ユーザー専用一時ディレクトリ（`confstr(_CS_DARWIN_USER_TEMP_DIR)`）配下に配置する
    /// `0600` ローカル Unix ドメインソケットの既定 URL を返す。
    public static func defaultSettingsIPCSocketURL() -> URL {
        let baseTempURL = darwinUserTempDirectoryURL() ?? FileManager.default.temporaryDirectory
        let uid = geteuid()
        return baseTempURL
            .appendingPathComponent("kototype-ipc-\(uid)", isDirectory: true)
            .appendingPathComponent(settingsIPCSocketFileName, isDirectory: false)
            .standardizedFileURL
    }

    private static func darwinUserTempDirectoryURL() -> URL? {
        let requiredLength = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard requiredLength > 1 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: requiredLength)
        let written = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, requiredLength)
        guard written > 1 else {
            return nil
        }
        let path = String(cString: buffer)
        guard !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }
}
