import Foundation

/// ローマ字カスタムファイルの読み込み結果スナップショット（UI・診断・ランタイムキャッシュ・テスト向け）。
public struct RomajiCustomLoadResult: Equatable, Sendable {
    public let entries: [RomajiCustomEntry]
    public let parseResult: RomajiCustomParseResult
    public let fileExists: Bool
    public let exceededFileSizeLimit: Bool
    public let didFailToDecodeUTF8: Bool
    public let generation: UInt64

    public static let empty = RomajiCustomLoadResult(
        entries: [],
        parseResult: .empty,
        fileExists: false,
        exceededFileSizeLimit: false,
        didFailToDecodeUTF8: false,
        generation: 0
    )

    public init(
        entries: [RomajiCustomEntry],
        parseResult: RomajiCustomParseResult,
        fileExists: Bool,
        exceededFileSizeLimit: Bool,
        didFailToDecodeUTF8: Bool = false,
        generation: UInt64 = 0
    ) {
        self.entries = entries
        self.parseResult = parseResult
        self.fileExists = fileExists
        self.exceededFileSizeLimit = exceededFileSizeLimit
        self.didFailToDecodeUTF8 = didFailToDecodeUTF8
        self.generation = generation
    }
}

/// `~/Library/Application Support/KotoType/romaji_custom.tsv` の読み書きと
/// `(mtime, size, inode)` ベースの変更検知・世代番号管理を担うスレッドセーフストア。
/// - 変換・入力ホットパスではファイル自動生成やディスク I/O を行わない。
/// - テンプレート生成（`ensureTemplateFileExistsIfNeeded()`）は設定アプリの初回操作時（追加／TSV を開く）のみ呼び出す。
/// - 破損データやサイズ上限超過時でもクラッシュせず安全に空エントリへフォールバックする。
public final class RomajiCustomStore: @unchecked Sendable {
    public let paths: KotoTypePaths
    private let lock = NSLock()
    private var cachedLoadResult: RomajiCustomLoadResult = .empty
    private var generationCounter: UInt64 = 0
    private var lastFingerprint: FileFingerprint?
    private var hasLoadedOnce = false
    private var lastCheckTime: CFAbsoluteTime = 0

    public init(paths: KotoTypePaths = .default) {
        self.paths = paths
        _ = reloadIfChanged()
    }

    /// 現在キャッシュされている有効なローマ字カスタムエントリ列をディスク I/O なしで返す。
    public func currentEntries() -> [RomajiCustomEntry] {
        lock.lock()
        defer { lock.unlock() }
        return cachedLoadResult.entries
    }

    /// 現在のスナップショット世代番号をディスク I/O なしで返す。
    public func currentGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generationCounter
    }

    /// 現在の読み込み結果スナップショットを返す。
    public func currentLoadResult() -> RomajiCustomLoadResult {
        lock.lock()
        defer { lock.unlock() }
        return cachedLoadResult
    }

    /// `(mtime, size, inode)` の変化を検知した場合のみ TSV を再読み込みする。
    /// ファイルが存在しない場合は空結果を返し、ファイル自体は自動生成しない。
    /// - Returns: 再読み込みまたは空へのリセットが行われた場合は `true`。
    @discardableResult
    public func reloadIfChanged() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        let currentFingerprint = FileFingerprint.capture(at: paths.romajiCustomFileURL)

        lock.lock()
        let shouldReload = !hasLoadedOnce || currentFingerprint != lastFingerprint
        lastCheckTime = now
        lock.unlock()

        guard shouldReload else {
            return false
        }

        let loadedWithoutGeneration = loadFromDisk(fingerprint: currentFingerprint)

        lock.lock()
        generationCounter &+= 1
        let updatedGeneration = generationCounter
        cachedLoadResult = RomajiCustomLoadResult(
            entries: loadedWithoutGeneration.entries,
            parseResult: loadedWithoutGeneration.parseResult,
            fileExists: loadedWithoutGeneration.fileExists,
            exceededFileSizeLimit: loadedWithoutGeneration.exceededFileSizeLimit,
            didFailToDecodeUTF8: loadedWithoutGeneration.didFailToDecodeUTF8,
            generation: updatedGeneration
        )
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
    public func forceReload() -> RomajiCustomLoadResult {
        let currentFingerprint = FileFingerprint.capture(at: paths.romajiCustomFileURL)
        let loadedWithoutGeneration = loadFromDisk(fingerprint: currentFingerprint)

        lock.lock()
        generationCounter &+= 1
        let updatedGeneration = generationCounter
        let result = RomajiCustomLoadResult(
            entries: loadedWithoutGeneration.entries,
            parseResult: loadedWithoutGeneration.parseResult,
            fileExists: loadedWithoutGeneration.fileExists,
            exceededFileSizeLimit: loadedWithoutGeneration.exceededFileSizeLimit,
            didFailToDecodeUTF8: loadedWithoutGeneration.didFailToDecodeUTF8,
            generation: updatedGeneration
        )
        cachedLoadResult = result
        lastFingerprint = currentFingerprint
        hasLoadedOnce = true
        lastCheckTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()
        return result
    }

    /// `romaji_custom.tsv` が未作成の場合のみ、書き方コメント付きテンプレートファイルを atomic 生成する。
    /// 設定アプリの初回操作時（追加／TSV を開く）のみ呼び出す（変換・入力ホットパスでは呼ばない）。
    @discardableResult
    public func ensureTemplateFileExistsIfNeeded(fileManager: FileManager = .default) throws -> URL {
        let fileURL = paths.romajiCustomFileURL
        if !fileManager.fileExists(atPath: fileURL.path) {
            let templateData = Data(RomajiCustomTSVCodec.templateContent.utf8)
            try KotoTypeAtomicFileWriter.write(templateData, to: fileURL, fileManager: fileManager)
            _ = forceReload()
        }
        return fileURL
    }

    /// 既存コメント行を保持しつつ 1 エントリを検証・追記して atomic 保存する。
    /// ファイル未作成時はテンプレート付きで新規作成する。
    @discardableResult
    public func addEntry(
        input: String,
        output: String,
        comment: String = ""
    ) throws -> RomajiCustomEntry {
        let entry: RomajiCustomEntry
        switch RomajiCustomEntry.validated(
            input: input,
            output: output,
            comment: comment
        ) {
        case .success(let validated):
            entry = validated
        case .failure(let error):
            throw error
        }

        let currentFingerprint = FileFingerprint.capture(at: paths.romajiCustomFileURL)
        if let currentFingerprint, currentFingerprint.fileSize > RomajiCustomTSVCodec.maxFileSizeBytes {
            throw RomajiCustomValidationError.fileSizeLimitExceeded(
                maxBytes: RomajiCustomTSVCodec.maxFileSizeBytes
            )
        }

        let existingText: String?
        if currentFingerprint != nil,
           let data = try? Data(contentsOf: paths.romajiCustomFileURL),
           let decoded = String(data: data, encoding: .utf8) {
            existingText = decoded
        } else {
            existingText = nil
        }

        let existingParsed = existingText.map { RomajiCustomTSVCodec.parse(text: $0) } ?? .empty
        if existingParsed.entries.contains(where: { $0.input == entry.input }) {
            throw RomajiCustomValidationError.duplicateInput
        }
        if existingParsed.entries.count >= RomajiCustomTSVCodec.maxEntryCount {
            throw RomajiCustomValidationError.entryLimitExceeded(
                maxCount: RomajiCustomTSVCodec.maxEntryCount
            )
        }

        let updatedText = RomajiCustomTSVCodec.appendingEntry(entry, to: existingText)
        let updatedData = Data(updatedText.utf8)
        if UInt64(updatedData.count) > RomajiCustomTSVCodec.maxFileSizeBytes {
            throw RomajiCustomValidationError.fileSizeLimitExceeded(
                maxBytes: RomajiCustomTSVCodec.maxFileSizeBytes
            )
        }

        try KotoTypeAtomicFileWriter.write(updatedData, to: paths.romajiCustomFileURL)
        _ = forceReload()
        return entry
    }

    /// 既存コメント行を保持しつつ指定打鍵のエントリを削除して atomic 保存する。
    @discardableResult
    public func removeEntry(input: String) throws -> Bool {
        let currentFingerprint = FileFingerprint.capture(at: paths.romajiCustomFileURL)
        guard let currentFingerprint else {
            return false
        }
        if currentFingerprint.fileSize > RomajiCustomTSVCodec.maxFileSizeBytes {
            throw RomajiCustomValidationError.fileSizeLimitExceeded(
                maxBytes: RomajiCustomTSVCodec.maxFileSizeBytes
            )
        }
        guard let data = try? Data(contentsOf: paths.romajiCustomFileURL),
              let existingText = String(data: data, encoding: .utf8) else {
            return false
        }

        let result = RomajiCustomTSVCodec.removingEntry(input: input, from: existingText)
        guard result.removed else {
            return false
        }

        let updatedData = Data(result.updatedText.utf8)
        try KotoTypeAtomicFileWriter.write(updatedData, to: paths.romajiCustomFileURL)
        _ = forceReload()
        return true
    }

    /// 既存 `#` コメント行・空行を保持したまま、すべてのデータ行を削除して atomic 保存する。
    /// ファイル未作成時はファイルを生成せず `0` を返す。
    @discardableResult
    public func clearAllEntries() throws -> Int {
        let currentFingerprint = FileFingerprint.capture(at: paths.romajiCustomFileURL)
        guard let currentFingerprint else {
            return 0
        }
        if currentFingerprint.fileSize > RomajiCustomTSVCodec.maxFileSizeBytes {
            throw RomajiCustomValidationError.fileSizeLimitExceeded(
                maxBytes: RomajiCustomTSVCodec.maxFileSizeBytes
            )
        }
        guard let data = try? Data(contentsOf: paths.romajiCustomFileURL),
              let existingText = String(data: data, encoding: .utf8) else {
            return 0
        }

        let result = RomajiCustomTSVCodec.clearingAllEntries(from: existingText)
        guard result.removedCount > 0 else {
            return 0
        }

        let updatedData = Data(result.updatedText.utf8)
        try KotoTypeAtomicFileWriter.write(updatedData, to: paths.romajiCustomFileURL)
        _ = forceReload()
        return result.removedCount
    }

    // MARK: - 内部読み込み

    private func loadFromDisk(fingerprint: FileFingerprint?) -> RomajiCustomLoadResult {
        guard let fingerprint else {
            return .empty
        }
        guard fingerprint.fileSize <= RomajiCustomTSVCodec.maxFileSizeBytes else {
            return RomajiCustomLoadResult(
                entries: [],
                parseResult: .empty,
                fileExists: true,
                exceededFileSizeLimit: true,
                didFailToDecodeUTF8: false
            )
        }
        guard let data = try? Data(contentsOf: paths.romajiCustomFileURL) else {
            return RomajiCustomLoadResult(
                entries: [],
                parseResult: .empty,
                fileExists: true,
                exceededFileSizeLimit: false,
                didFailToDecodeUTF8: false
            )
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return RomajiCustomLoadResult(
                entries: [],
                parseResult: .empty,
                fileExists: true,
                exceededFileSizeLimit: false,
                didFailToDecodeUTF8: true
            )
        }
        let parsed = RomajiCustomTSVCodec.parse(text: text)
        return RomajiCustomLoadResult(
            entries: parsed.entries,
            parseResult: parsed,
            fileExists: true,
            exceededFileSizeLimit: false,
            didFailToDecodeUTF8: false
        )
    }
}
