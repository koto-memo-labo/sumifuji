import Foundation

/// ユーザー辞書ファイルの読み込み結果スナップショット（UI・診断・テスト向け）。
public struct UserDictionaryLoadResult: Equatable, Sendable {
    public let index: UserDictionaryIndex
    public let parseResult: UserDictionaryParseResult
    public let fileExists: Bool
    public let exceededFileSizeLimit: Bool

    public static let empty = UserDictionaryLoadResult(
        index: .empty,
        parseResult: .empty,
        fileExists: false,
        exceededFileSizeLimit: false
    )

    public init(
        index: UserDictionaryIndex,
        parseResult: UserDictionaryParseResult,
        fileExists: Bool,
        exceededFileSizeLimit: Bool
    ) {
        self.index = index
        self.parseResult = parseResult
        self.fileExists = fileExists
        self.exceededFileSizeLimit = exceededFileSizeLimit
    }
}

/// ユーザー辞書への一括追記結果（TOCTOU 再照合後の実績値）。
public struct UserDictionaryBatchAppendResult: Equatable, Sendable {
    /// 実際に追記・保存されたエントリ一覧。
    public let addedEntries: [UserDictionaryEntry]
    /// 既存辞書との重複によりスキップされた件数。
    public let skippedExistingDuplicateCount: Int
    /// 候補配列内の重複によりスキップされた件数。
    public let skippedInFileDuplicateCount: Int
    /// 登録件数上限（10,000 件）により切り捨てられた件数。
    public let truncatedByEntryLimitCount: Int
    /// ファイルサイズ上限（2 MB）により切り捨てられた件数。
    public let truncatedByFileSizeLimitCount: Int

    public var addedCount: Int { addedEntries.count }
    public var skippedDuplicateCount: Int {
        skippedExistingDuplicateCount + skippedInFileDuplicateCount
    }
    public var truncatedByLimitCount: Int {
        truncatedByEntryLimitCount + truncatedByFileSizeLimitCount
    }

    public init(
        addedEntries: [UserDictionaryEntry],
        skippedExistingDuplicateCount: Int = 0,
        skippedInFileDuplicateCount: Int = 0,
        truncatedByEntryLimitCount: Int = 0,
        truncatedByFileSizeLimitCount: Int = 0
    ) {
        self.addedEntries = addedEntries
        self.skippedExistingDuplicateCount = skippedExistingDuplicateCount
        self.skippedInFileDuplicateCount = skippedInFileDuplicateCount
        self.truncatedByEntryLimitCount = truncatedByEntryLimitCount
        self.truncatedByFileSizeLimitCount = truncatedByFileSizeLimitCount
    }
}

/// `~/Library/Application Support/KotoType/user_dictionary.tsv` の読み書きと
/// `(mtime, size, inode)` ベースの変更検知を担うスレッドセーフなユーザー辞書ストア。
/// - 変換ホットパス（`currentIndex()`）はロック取得のみで不変インデックスを返し、ファイル自動生成やディスク I/O を行わない。
/// - テンプレート自動生成（`ensureTemplateFileExistsIfNeeded()`）は設定アプリ起動時や「ファイルを開く」押下時のみ呼び出す。
public final class UserDictionaryStore: UserDictionaryProviding, @unchecked Sendable {
    public let paths: KotoTypePaths
    private let lock = NSLock()
    private let mutationLock = NSLock()
    private var cachedLoadResult: UserDictionaryLoadResult = .empty
    private var lastFingerprint: FileFingerprint?
    private var hasLoadedOnce = false
    private var lastCheckTime: CFAbsoluteTime = 0

    public init(paths: KotoTypePaths = .default) {
        self.paths = paths
        _ = reloadIfChanged()
    }

    /// 変換エンジンから高速に参照する現在の不変インデックス（ディスク I/O なし）。
    public func currentIndex() -> UserDictionaryIndex {
        lock.lock()
        defer { lock.unlock() }
        return cachedLoadResult.index
    }

    /// 現在の読み込み結果スナップショットを返す。
    public func currentLoadResult() -> UserDictionaryLoadResult {
        lock.lock()
        defer { lock.unlock() }
        return cachedLoadResult
    }

    /// `(mtime, size, inode)` の変化を検知した場合のみ TSV を再読み込みする。
    /// ファイルが存在しない場合は空インデックスを返し、ファイル自体は自動生成しない。
    /// - Returns: 再読み込みまたは空へのリセットが行われた場合は `true`。
    @discardableResult
    public func reloadIfChanged() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        let currentFingerprint = FileFingerprint.capture(at: paths.userDictionaryFileURL)

        lock.lock()
        let shouldReload = !hasLoadedOnce || currentFingerprint != lastFingerprint
        lastCheckTime = now
        lock.unlock()

        guard shouldReload else {
            return false
        }

        let loaded = loadFromDisk(fingerprint: currentFingerprint)

        lock.lock()
        cachedLoadResult = loaded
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
    public func forceReload() -> UserDictionaryLoadResult {
        let currentFingerprint = FileFingerprint.capture(at: paths.userDictionaryFileURL)
        let loaded = loadFromDisk(fingerprint: currentFingerprint)

        lock.lock()
        cachedLoadResult = loaded
        lastFingerprint = currentFingerprint
        hasLoadedOnce = true
        lastCheckTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()
        return loaded
    }

    /// `user_dictionary.tsv` が未作成の場合のみ、書き方コメント付きテンプレートファイルを atomic 生成する。
    /// 設定アプリ初回起動時または「ファイルを開く」押下時に呼び出す（変換ホットパスでは呼ばない）。
    @discardableResult
    public func ensureTemplateFileExistsIfNeeded(fileManager: FileManager = .default) throws -> URL {
        let fileURL = paths.userDictionaryFileURL
        if !fileManager.fileExists(atPath: fileURL.path) {
            let templateData = Data(UserDictionaryTSVCodec.templateContent.utf8)
            try KotoTypeAtomicFileWriter.write(templateData, to: fileURL, fileManager: fileManager)
            _ = forceReload()
        }
        return fileURL
    }

    /// 既存コメント行を保持しつつ 1 エントリを検証・追記して atomic 保存する。
    @discardableResult
    public func addEntry(
        reading: String,
        word: String,
        partOfSpeech: UserDictionaryPartOfSpeech = .defaultValue,
        comment: String = ""
    ) throws -> UserDictionaryEntry {
        let entry: UserDictionaryEntry
        switch UserDictionaryEntry.validated(
            reading: reading,
            word: word,
            partOfSpeech: partOfSpeech,
            comment: comment
        ) {
        case .success(let validated):
            entry = validated
        case .failure(let error):
            throw error
        }

        mutationLock.lock()
        defer { mutationLock.unlock() }

        let currentFingerprint = FileFingerprint.capture(at: paths.userDictionaryFileURL)
        if let currentFingerprint, currentFingerprint.fileSize > UserDictionaryTSVCodec.maxFileSizeBytes {
            throw UserDictionaryValidationError.fileSizeLimitExceeded(
                maxBytes: UserDictionaryTSVCodec.maxFileSizeBytes
            )
        }

        let existingText: String?
        if currentFingerprint != nil {
            guard let data = try? Data(contentsOf: paths.userDictionaryFileURL),
                  let decoded = String(data: data, encoding: .utf8) else {
                throw UserDictionaryValidationError.unreadableExistingFile
            }
            existingText = decoded
        } else {
            existingText = nil
        }

        let existingParsed = existingText.map { UserDictionaryTSVCodec.parse(text: $0) } ?? .empty
        if existingParsed.entries.contains(where: { $0.identityKey == entry.identityKey }) {
            throw UserDictionaryValidationError.duplicateEntry
        }
        if existingParsed.entries.count >= UserDictionaryTSVCodec.maxEntryCount {
            throw UserDictionaryValidationError.entryLimitExceeded(
                maxCount: UserDictionaryTSVCodec.maxEntryCount
            )
        }

        let updatedText = UserDictionaryTSVCodec.appendingEntry(entry, to: existingText)
        let updatedData = Data(updatedText.utf8)
        if UInt64(updatedData.count) > UserDictionaryTSVCodec.maxFileSizeBytes {
            throw UserDictionaryValidationError.fileSizeLimitExceeded(
                maxBytes: UserDictionaryTSVCodec.maxFileSizeBytes
            )
        }

        try KotoTypeAtomicFileWriter.write(updatedData, to: paths.userDictionaryFileURL)
        _ = forceReload()
        return entry
    }

    /// 既存コメント行・既存エントリを保持しつつ、複数エントリを最新ディスク状態と再照合して
    /// 1 回の atomic 書き込みで非破壊一括追記する。
    /// - 既存辞書が 2 MB を超えている場合や UTF-8 として読み取れない場合は上書きせずエラーを投げる。
    /// - 追加対象が 0 件の場合はディスクへ書き込まない。
    @discardableResult
    public func appendEntries(_ candidates: [UserDictionaryEntry]) throws -> UserDictionaryBatchAppendResult {
        mutationLock.lock()
        defer { mutationLock.unlock() }

        let currentFingerprint = FileFingerprint.capture(at: paths.userDictionaryFileURL)
        if let currentFingerprint, currentFingerprint.fileSize > UserDictionaryTSVCodec.maxFileSizeBytes {
            throw UserDictionaryValidationError.fileSizeLimitExceeded(
                maxBytes: UserDictionaryTSVCodec.maxFileSizeBytes
            )
        }

        let existingText: String?
        if currentFingerprint != nil {
            guard let data = try? Data(contentsOf: paths.userDictionaryFileURL),
                  let decoded = String(data: data, encoding: .utf8) else {
                throw UserDictionaryValidationError.unreadableExistingFile
            }
            existingText = decoded
        } else {
            existingText = nil
        }

        let existingParsed = existingText.map { UserDictionaryTSVCodec.parse(text: $0) } ?? .empty
        let existingKeys = Set(existingParsed.entries.map(\.identityKey))
        var seenInBatch = Set<UserDictionaryEntry.IdentityKey>()
        seenInBatch.reserveCapacity(candidates.count)

        var addedEntries: [UserDictionaryEntry] = []
        addedEntries.reserveCapacity(min(candidates.count, UserDictionaryTSVCodec.maxEntryCount))

        var skippedExistingDuplicateCount = 0
        var skippedInFileDuplicateCount = 0
        var truncatedByEntryLimitCount = 0
        var truncatedByFileSizeLimitCount = 0

        var currentEntryCount = existingParsed.entries.count
        var currentByteCount = UInt64(
            UserDictionaryTSVCodec.normalizedAppendBase(for: existingText).utf8.count
        )

        for entry in candidates {
            if existingKeys.contains(entry.identityKey) {
                skippedExistingDuplicateCount += 1
                continue
            }
            guard seenInBatch.insert(entry.identityKey).inserted else {
                skippedInFileDuplicateCount += 1
                continue
            }
            if currentEntryCount >= UserDictionaryTSVCodec.maxEntryCount {
                truncatedByEntryLimitCount += 1
                continue
            }

            let lineBytes = UInt64(UserDictionaryTSVCodec.encodeLine(entry).utf8.count) + 1
            if currentByteCount + lineBytes > UserDictionaryTSVCodec.maxFileSizeBytes {
                truncatedByFileSizeLimitCount += 1
                continue
            }

            addedEntries.append(entry)
            currentEntryCount += 1
            currentByteCount += lineBytes
        }

        if !addedEntries.isEmpty {
            let updatedText = UserDictionaryTSVCodec.appendingEntries(addedEntries, to: existingText)
            let updatedData = Data(updatedText.utf8)
            if UInt64(updatedData.count) > UserDictionaryTSVCodec.maxFileSizeBytes {
                throw UserDictionaryValidationError.fileSizeLimitExceeded(
                    maxBytes: UserDictionaryTSVCodec.maxFileSizeBytes
                )
            }
            try KotoTypeAtomicFileWriter.write(updatedData, to: paths.userDictionaryFileURL)
            _ = forceReload()
        }

        return UserDictionaryBatchAppendResult(
            addedEntries: addedEntries,
            skippedExistingDuplicateCount: skippedExistingDuplicateCount,
            skippedInFileDuplicateCount: skippedInFileDuplicateCount,
            truncatedByEntryLimitCount: truncatedByEntryLimitCount,
            truncatedByFileSizeLimitCount: truncatedByFileSizeLimitCount
        )
    }

    /// 既存コメント行を保持しつつ指定キーのエントリを削除して atomic 保存する。
    @discardableResult
    public func removeEntry(key: UserDictionaryEntry.IdentityKey) throws -> Bool {
        mutationLock.lock()
        defer { mutationLock.unlock() }

        let currentFingerprint = FileFingerprint.capture(at: paths.userDictionaryFileURL)
        guard let currentFingerprint else {
            return false
        }
        if currentFingerprint.fileSize > UserDictionaryTSVCodec.maxFileSizeBytes {
            throw UserDictionaryValidationError.fileSizeLimitExceeded(
                maxBytes: UserDictionaryTSVCodec.maxFileSizeBytes
            )
        }
        guard let data = try? Data(contentsOf: paths.userDictionaryFileURL),
              let existingText = String(data: data, encoding: .utf8) else {
            return false
        }

        let result = UserDictionaryTSVCodec.removingEntry(key: key, from: existingText)
        guard result.removed else {
            return false
        }

        let updatedData = Data(result.updatedText.utf8)
        try KotoTypeAtomicFileWriter.write(updatedData, to: paths.userDictionaryFileURL)
        _ = forceReload()
        return true
    }

    // MARK: - 内部読み込み

    private func loadFromDisk(fingerprint: FileFingerprint?) -> UserDictionaryLoadResult {
        guard let fingerprint else {
            return .empty
        }
        guard fingerprint.fileSize <= UserDictionaryTSVCodec.maxFileSizeBytes else {
            return UserDictionaryLoadResult(
                index: .empty,
                parseResult: .empty,
                fileExists: true,
                exceededFileSizeLimit: true
            )
        }
        guard let data = try? Data(contentsOf: paths.userDictionaryFileURL) else {
            return UserDictionaryLoadResult(
                index: .empty,
                parseResult: .empty,
                fileExists: true,
                exceededFileSizeLimit: false
            )
        }
        let parsed = UserDictionaryTSVCodec.parse(data: data)
        return UserDictionaryLoadResult(
            index: UserDictionaryIndex(entries: parsed.entries),
            parseResult: parsed,
            fileExists: true,
            exceededFileSizeLimit: false
        )
    }
}
