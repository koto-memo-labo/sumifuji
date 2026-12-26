import Foundation

/// コンパイル時の Zenzai バックエンド有効状態。
public enum ZenzaiBackendAvailability {
    /// `Zenzai` または `ZenzaiCPU` Trait が有効化されてビルドされているか。
    public static var isCompiled: Bool {
        #if Zenzai || ZenzaiCPU
        true
        #else
        false
        #endif
    }

    /// CPU 専用モード（`ZenzaiCPU` Trait）でビルドされているか。
    public static var isCPUOnly: Bool {
        #if ZenzaiCPU
        true
        #else
        false
        #endif
    }
}

/// Zenzai で使用する `zenz` モデルの世代指定。
public enum ZenzaiModelVersion: Equatable, Hashable, Sendable {
    /// `zenz-v2` 世代（左文脈・プロフィール対応）。
    case v2
    /// `zenz-v3` / `zenz-v3.1` / `zenz-v3.2` 世代（前置コンテキスト・トピック・右文脈対応）。
    case v3
}

/// `AzooKeyConverter` へ注入する Zenzai（ニューラルかな漢字変換）設定値。
/// ローカルの GGUF モデルファイルパスと推論パラメータを保持する純粋な値型。
public struct ZenzaiConfiguration: Equatable, Hashable, Sendable {
    /// ローカルの GGUF モデルファイル URL。
    public let modelURL: URL
    /// 使用する `zenz` モデルの世代。
    public let modelVersion: ZenzaiModelVersion
    /// 推論回数の上限（小さいほど高速、大きいほど探索が深い）。
    public let inferenceLimit: Int
    /// リッチな N-Best 候補生成を有効にするか。
    public let requestRichCandidates: Bool
    /// Zenzai へ渡す左文脈（カーソル直前テキスト）の最大文字数。
    public let maxLeftContextLength: Int
    /// Zenzai へ渡す右文脈（カーソル直後テキスト）の最大文字数。
    public let maxRightContextLength: Int
    /// `v3` モデルへ右文脈（`rightSideContext`）を渡すか（`zenz-v3.2` 系では既定有効、非対応モデルでは安全弁として無効）。
    public let enableRightSideContext: Bool
    /// `v3` モデルの `topic`（`\u{EE04}`）としてウィンドウタイトルを注入するか（既定 `false`）。
    /// 実測により、メタタイトルや無関係なウィンドウタイトルの常時注入は本文変換を悪化させ得るため既定無効とし、
    /// タイトル語の活用は `ContextRerankingConverter` 側の語彙一致リランキングへ委ねる。
    public let enableWindowTitleAsTopic: Bool
    /// 任意のプロンプト用プロフィール（空文字は `nil` 扱い）。
    public let profile: String?
    /// 任意のプロンプト用スタイル（`v3` のみ、空文字は `nil` 扱い）。
    public let style: String?
    /// 任意のプロンプト用プリファレンス（`v3` のみ、空文字は `nil` 扱い）。
    public let preference: String?
    /// `v3` の alignment separator を有効にするか。
    public let enableAlignmentSeparator: Bool

    /// モデル URL のファイル名から右文脈（`rightSideContext`）対応モデル（`zenz-v3.2` 系）かを判定する。
    /// 親ディレクトリ名は見ず、非対応モデル（`v3.1` / `v3.0` / `v2` / 未知のファイル名）は保守的に `false` を返す。
    public static func supportsRightSideContext(for modelURL: URL) -> Bool {
        let fileName = modelURL.lastPathComponent.lowercased()
        let markers = ["zenz-v3.2", "zenz_v3.2"]
        for marker in markers {
            var searchStart = fileName.startIndex
            while let range = fileName.range(of: marker, range: searchStart..<fileName.endIndex) {
                let hasValidPrefix: Bool
                if range.lowerBound == fileName.startIndex {
                    hasValidPrefix = true
                } else {
                    let prevChar = fileName[fileName.index(before: range.lowerBound)]
                    hasValidPrefix = (prevChar == "-" || prevChar == "_")
                }

                let hasValidSuffix: Bool
                if range.upperBound == fileName.endIndex {
                    hasValidSuffix = true
                } else {
                    let nextChar = fileName[range.upperBound]
                    hasValidSuffix = !(nextChar >= "0" && nextChar <= "9")
                }

                if hasValidPrefix && hasValidSuffix {
                    return true
                }
                searchStart = range.upperBound
            }
        }
        return false
    }

    public init(
        modelURL: URL,
        modelVersion: ZenzaiModelVersion = .v3,
        inferenceLimit: Int = 3,
        requestRichCandidates: Bool = false,
        maxLeftContextLength: Int = 40,
        maxRightContextLength: Int = 40,
        enableRightSideContext: Bool? = nil,
        enableWindowTitleAsTopic: Bool = false,
        profile: String? = nil,
        style: String? = nil,
        preference: String? = nil,
        enableAlignmentSeparator: Bool = false
    ) {
        let standardizedURL = modelURL.standardizedFileURL
        self.modelURL = standardizedURL
        self.modelVersion = modelVersion
        self.inferenceLimit = max(1, inferenceLimit)
        self.requestRichCandidates = requestRichCandidates
        self.maxLeftContextLength = max(0, maxLeftContextLength)
        self.maxRightContextLength = max(0, maxRightContextLength)
        switch modelVersion {
        case .v2:
            self.enableRightSideContext = false
        case .v3:
            self.enableRightSideContext = enableRightSideContext
                ?? Self.supportsRightSideContext(for: standardizedURL)
        }
        self.enableWindowTitleAsTopic = enableWindowTitleAsTopic
        self.profile = Self.normalizeOptionalCondition(profile)
        self.style = Self.normalizeOptionalCondition(style)
        self.preference = Self.normalizeOptionalCondition(preference)
        self.enableAlignmentSeparator = enableAlignmentSeparator
    }

    private static func normalizeOptionalCondition(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// ローカル環境上の GGUF モデルファイルを探索する完全ローカル・無通信のロケータ。
/// モデルのダウンロードやネットワークアクセスは一切行わない。
public enum ZenzaiModelLocator {
    /// モデルパスを明示指定する環境変数名。
    public static let environmentVariableName = "KOTOTYPE_ZENZAI_MODEL_PATH"
    /// デフォルト探索ディレクトリ内の最優先モデルファイル名（`zenz-v3.2`）。
    public static let defaultModelFileName = "zenz-v3.2-small-Q5_K_M.gguf"
    /// 既存環境向け後方互換フォールバックモデルファイル名（`zenz-v3.1`）。
    public static let fallbackModelFileName = "zenz-v3.1-small.gguf"
    /// デフォルト探索ディレクトリ内で優先確認するモデルファイル名一覧。
    public static let preferredModelFileNames: [String] = [
        defaultModelFileName,
        fallbackModelFileName,
    ]

    /// デフォルトのローカルモデル配置ディレクトリ（`~/Library/Application Support/KotoType/Models`）。
    public static func defaultModelsDirectoryURL(
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("KotoType", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    /// 指定 URL が読み取り可能な通常ファイル（非ディレクトリ）であるかを検証する。
    public static func isReadableModelFile(
        at url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard url.isFileURL else {
            return false
        }
        let path = url.standardizedFileURL.path
        guard !path.isEmpty else {
            return false
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }
        return fileManager.isReadableFile(atPath: path)
    }

    /// 環境変数またはデフォルト配置ディレクトリから利用可能なローカル GGUF モデル URL を解決する。
    /// - Note:
    ///   1. 環境変数 `KOTOTYPE_ZENZAI_MODEL_PATH` が設定されている場合はそのパスのみを検証し、存在しなければ `nil` を返す（意図しない別モデルの誤読を防ぐ）。
    ///   2. 環境変数が未設定または空の場合は `modelsDirectoryURL` 配下の `preferredFileNames`（既定：`zenz-v3.2-small-Q5_K_M.gguf` → `zenz-v3.1-small.gguf`）を先頭から優先確認する。
    ///   3. いずれも存在しない場合、`allowDirectoryFallbackScan == true` のとき同ディレクトリ内の読み取り可能な `.gguf` ファイルを名前順で1件選択する。
    public static func resolveModelURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        preferredFileNames: [String] = preferredModelFileNames,
        modelsDirectoryURL: URL? = nil,
        allowDirectoryFallbackScan: Bool = true,
        fileManager: FileManager = .default
    ) -> URL? {
        let homeURL = fileManager.homeDirectoryForCurrentUser

        if let rawEnvPath = environment[environmentVariableName] {
            let trimmed = rawEnvPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let expandedPath = expandTilde(in: trimmed, homeDirectoryURL: homeURL)
                let envURL = URL(fileURLWithPath: expandedPath).standardizedFileURL
                return isReadableModelFile(at: envURL, fileManager: fileManager) ? envURL : nil
            }
        }

        let directoryURL = modelsDirectoryURL ?? defaultModelsDirectoryURL(homeDirectoryURL: homeURL)
        for fileName in preferredFileNames where !fileName.isEmpty {
            let preferredURL = directoryURL.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL
            if isReadableModelFile(at: preferredURL, fileManager: fileManager) {
                return preferredURL
            }
        }

        guard allowDirectoryFallbackScan else {
            return nil
        }

        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let ggufCandidates = entries
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .filter { isReadableModelFile(at: $0, fileManager: fileManager) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        return ggufCandidates.first?.standardizedFileURL
    }

    /// 単一の優先ファイル名を指定してローカル GGUF モデル URL を解決する後方互換オーバーロード。
    public static func resolveModelURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaultFileName: String,
        modelsDirectoryURL: URL? = nil,
        allowDirectoryFallbackScan: Bool = true,
        fileManager: FileManager = .default
    ) -> URL? {
        resolveModelURL(
            environment: environment,
            preferredFileNames: [defaultFileName],
            modelsDirectoryURL: modelsDirectoryURL,
            allowDirectoryFallbackScan: allowDirectoryFallbackScan,
            fileManager: fileManager
        )
    }

    private static func expandTilde(in path: String, homeDirectoryURL: URL) -> String {
        if path == "~" {
            return homeDirectoryURL.path
        }
        if path.hasPrefix("~/") {
            let relative = String(path.dropFirst(2))
            return homeDirectoryURL.appendingPathComponent(relative).path
        }
        return path
    }
}
