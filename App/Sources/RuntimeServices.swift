import AppKit
import ApplicationServices
import Darwin
import Foundation
import IMECore
import SumiFujiStorage

/// `IMKTextInput`（第 1 経路）から軽量取得した選択テキストの観測結果。
enum ClientSelectionProbe: Equatable, Sendable {
    /// 選択範囲なし、または `IMKTextInput` が空／未対応を返した（第 2 経路フォールバック対象）。
    case empty
    /// 選択範囲が事前安全上限（UTF-16 長 512）を超過していたため取得自体を打ち切った（第 2 経路スキップ）。
    case rejectedTooLong
    /// 第 1 経路で非空の生文字列を取得した。
    case text(String)
}

/// IME アプリプロセス内で共有するランタイムサービス。
/// 変換エンジンは必ず `ClauseAwareConverter`（`ContextAwareConverter`）プロトコル越しに扱い、
/// 取得した文脈および確定履歴バッファは揮発性メモリ上のみで保持する（ディスク保存・ログ出力は行わない）。
/// 永続データ（`user_dictionary.tsv`・`romaji_custom.tsv`・`settings.json`）は 3 重経路（分散通知・ディレクトリ監視・スロットル付きメタデータ検査）で
/// メインスレッドをブロックせずに自動反映する。
final class RuntimeServices: @unchecked Sendable {
    static let shared = RuntimeServices()

    private let paths = SumiFujiPaths.default
    private let settingsStore: SettingsStore
    private let userDictionaryStore: UserDictionaryStore
    private let romajiCustomStore: RomajiCustomStore
    private let reloadThrottleSeconds: TimeInterval = 1.0

    private let converterQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.SumiFuji.converter",
        qos: .userInteractive
    )
    private let watcherQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.SumiFuji.configWatcher",
        qos: .utility
    )

    private let historyLock = NSLock()
    private var historyBuffer = CommittedHistoryBuffer()
    private var converter: (any ClauseAwareConverter)?
    private let contextCollector = ContextCollector.shared
    private let settingsIPCServer: SettingsLaunchIPCServer

    private let settingsOpenLock = NSLock()
    private var settingsOpenGeneration: UInt64 = 0

    private let romajiTableCacheLock = NSLock()
    private var cachedRomajiTable: RomajiRuleTable = .default
    private var cachedRomajiTableGeneration: UInt64 = 0
    private var cachedRomajiTableNumberWidthMode: NumberWidthMode = .halfWidth
    private var hasBuiltRomajiTableCache = false

    private let watcherLock = NSLock()
    private var isMonitoringConfiguration = false
    private var notificationObservers: [NSObjectProtocol] = []
    private var directoryWatcherSource: (any DispatchSourceFileSystemObject)?
    private var pendingDirectoryReloadWorkItem: DispatchWorkItem?
    private var lastAsyncThrottleDispatchTime: CFAbsoluteTime = 0

    private init() {
        self.settingsStore = SettingsStore(paths: paths)
        self.userDictionaryStore = UserDictionaryStore(paths: paths)
        self.romajiCustomStore = RomajiCustomStore(paths: paths)
        let helperExecutableURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("SumiFujiSettings.app", isDirectory: true)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent("SumiFujiSettings", isDirectory: false)
        self.settingsIPCServer = SettingsLaunchIPCServer(
            peerValidator: SettingsLaunchIPCServer.makeExecutablePathValidator(
                expectedExecutableURL: helperExecutableURL
            )
        )
        refreshRomajiTableCache()
    }

    /// 起動直後に設定・ユーザー辞書の非同期監視を開始する（メインスレッド非ブロック）。
    func startConfigurationMonitoring() {
        watcherLock.lock()
        let alreadyStarted = isMonitoringConfiguration
        isMonitoringConfiguration = true
        watcherLock.unlock()

        guard !alreadyStarted else {
            return
        }

        contextCollector.setAccessibilityContextEnabledProvider { [self] in
            self.isAccessibilityContextEnabled()
        }

        let center = DistributedNotificationCenter.default()

        let dictObserver = center.addObserver(
            forName: SumiFujiIPCConstants.userDictionaryDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.converterQueue.async {
                _ = self.userDictionaryStore.reloadIfChanged()
                self.watcherQueue.async {
                    self.attachDirectoryWatcherIfNeeded()
                }
            }
        }

        let settingsObserver = center.addObserver(
            forName: SumiFujiIPCConstants.settingsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.converterQueue.async {
                if self.settingsStore.reloadIfChanged() {
                    self.refreshRomajiTableCache()
                }
                self.watcherQueue.async {
                    self.attachDirectoryWatcherIfNeeded()
                }
            }
        }

        let romajiCustomObserver = center.addObserver(
            forName: SumiFujiIPCConstants.romajiCustomDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.converterQueue.async {
                if self.romajiCustomStore.reloadIfChanged() {
                    self.refreshRomajiTableCache()
                }
                self.watcherQueue.async {
                    self.attachDirectoryWatcherIfNeeded()
                }
            }
        }

        // SumiFuji 本体自身の Accessibility 権限状態（Bool のみ）を設定アプリへ応答する。
        // 本文・登録語・ファイルパスは一切乗せない。
        let statusRequestObserver = center.addObserver(
            forName: SumiFujiIPCConstants.accessibilityStatusRequestNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.watcherQueue.async {
                self.postAccessibilityStatusResponse()
            }
        }

        watcherLock.lock()
        notificationObservers = [dictObserver, settingsObserver, romajiCustomObserver, statusRequestObserver]
        watcherLock.unlock()

        watcherQueue.async { [self] in
            self.attachDirectoryWatcherIfNeeded()
            _ = self.settingsIPCServer.start()
        }
    }

    /// 終了時にローカル IPC ソケットとメモリ上の保留インテントをクリーンアップする。
    func stopSettingsIPCServer() {
        settingsIPCServer.stop()
    }

    /// 起動直後にバックグラウンドで変換エンジン・デフォルト辞書を事前初期化し、
    /// ローカルに GGUF モデルが存在する場合は別キューで Zenzai の非同期プリウォームを開始する。
    func preloadConverter() {
        converterQueue.async { [self] in
            _ = self.resolveConverterOnQueue()
        }
    }

    /// アクティブアプリの監視を開始し、Chromium 系アプリの初回遅延を抑える。
    func startContextMonitoring() {
        contextCollector.startMonitoringWorkspace()
    }

    /// 別プロセス設定アプリ（`Contents/Helpers/SumiFujiSettings.app`）を通常起動／前面化する。
    /// 保留中のショートカットインテントをクリアし、既存入力内容を消さずに開く。
    func openSettingsApp() {
        advanceSettingsOpenGeneration()
        settingsIPCServer.clearPendingIntent()
        launchOrActivateSettingsAppOnMain()
    }

    /// ショートカットキー経由で「ユーザー辞書」タブを直接開く（2 段構えの選択テキスト取得・メインスレッド非ブロック）。
    func openUserDictionaryFromShortcut(
        clientSelection: ClientSelectionProbe,
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool
    ) {
        let requestGeneration = advanceSettingsOpenGeneration()

        // 機密入力欄（IsSecureEventInputEnabled）では第 1・第 2 経路とも完全バイパスする。
        if isSecureEventInput {
            deliverShortcutIntentAndOpen(prefillWord: nil, expectedGeneration: requestGeneration)
            return
        }

        switch clientSelection {
        case .rejectedTooLong:
            // 既に上限超過が判明しているため AX フォールバックも呼ばず空欄で開く。
            deliverShortcutIntentAndOpen(prefillWord: nil, expectedGeneration: requestGeneration)

        case .text(let rawText):
            guard let sanitized = UserDictionaryPrefillSanitizer.sanitize(rawText) else {
                // 改行・タブ・制御文字・128 文字超・空白のみは不適格確定のため AX へフォールバックしない。
                deliverShortcutIntentAndOpen(prefillWord: nil, expectedGeneration: requestGeneration)
                return
            }

            let axEnabled = isAccessibilityContextEnabled()
            if axEnabled && AXIsProcessTrusted() {
                // ブラウザの <input type="password"> 等で IsSecureEventInputEnabled が偽でも
                // AXSecureTextField であるケースを非同期・短タイムアウトで二重遮断する。
                contextCollector.checkSecureFieldWithBudgetAsync(
                    appSnapshot: appSnapshot,
                    isSecureEventInput: false,
                    isAccessibilityContextEnabled: true
                ) { [self] isSecureField in
                    let finalWord = isSecureField ? nil : sanitized
                    self.deliverShortcutIntentAndOpen(
                        prefillWord: finalWord,
                        expectedGeneration: requestGeneration
                    )
                }
            } else {
                deliverShortcutIntentAndOpen(prefillWord: sanitized, expectedGeneration: requestGeneration)
            }

        case .empty:
            let axEnabled = isAccessibilityContextEnabled()
            guard axEnabled && AXIsProcessTrusted() else {
                deliverShortcutIntentAndOpen(prefillWord: nil, expectedGeneration: requestGeneration)
                return
            }

            contextCollector.collectSelectedTextAsync(
                appSnapshot: appSnapshot,
                isSecureEventInput: false,
                isAccessibilityContextEnabled: true
            ) { [self] sanitizedWord in
                self.deliverShortcutIntentAndOpen(
                    prefillWord: sanitizedWord,
                    expectedGeneration: requestGeneration
                )
            }
        }
    }

    /// 現在のメモリキャッシュからショートカット設定を取得する（ディスク I/O なし）。
    func currentShortcutConfiguration() -> ShortcutConfiguration {
        ShortcutConfiguration(settings: settingsStore.currentSettings())
    }

    /// 現在のメモリキャッシュから入力方式構成および世代番号キャッシュ済みローマ字テーブルを O(1) で取得する
    /// （ディスク I/O なし・メインスレッド非ブロック）。
    /// 変換を伴わない入力中でも設定・ローマ字カスタム変更を拾えるよう、一定間隔ごとに非同期で軽量再検査をスケジュールする。
    func currentInputConfiguration() -> InputConfiguration {
        scheduleThrottledSettingsCheckIfNeeded()
        let settings = settingsStore.currentSettings()
        let romajiTable: RomajiRuleTable = settings.romajiCustomEnabled
            ? currentCachedRomajiTable(numberWidthMode: settings.numberWidthMode)
            : RomajiRuleTable.baseTable(for: settings.numberWidthMode)
        return InputConfiguration(
            inputMode: settings.inputMode,
            romajiTable: romajiTable,
            numberWidthMode: settings.numberWidthMode
        )
    }

    /// 現在のメモリキャッシュから周囲文脈読み込み設定値を取得する（ディスク I/O なし）。
    func isAccessibilityContextEnabled() -> Bool {
        settingsStore.currentSettings().accessibilityContextEnabled
    }

    @discardableResult
    private func advanceSettingsOpenGeneration() -> UInt64 {
        settingsOpenLock.lock()
        settingsOpenGeneration &+= 1
        let next = settingsOpenGeneration
        settingsOpenLock.unlock()
        return next
    }

    private func currentSettingsOpenGeneration() -> UInt64 {
        settingsOpenLock.lock()
        defer { settingsOpenLock.unlock() }
        return settingsOpenGeneration
    }

    private func deliverShortcutIntentAndOpen(prefillWord: String?, expectedGeneration: UInt64) {
        guard currentSettingsOpenGeneration() == expectedGeneration else {
            return
        }
        _ = settingsIPCServer.start()
        settingsIPCServer.setPendingIntent(.openUserDictionary(prefillWord: prefillWord))
        launchOrActivateSettingsAppOnMain()
    }

    private func launchOrActivateSettingsAppOnMain() {
        let performLaunch = { [self] in
            let runningSettingsApps = NSRunningApplication.runningApplications(
                withBundleIdentifier: SumiFujiIPCConstants.settingsAppBundleIdentifier
            )
            if let existingApp = runningSettingsApps.first(where: { !$0.isTerminated }) {
                existingApp.activate(options: [])
                DistributedNotificationCenter.default().postNotificationName(
                    SumiFujiIPCConstants.openSettingsWindowNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                self.watcherQueue.async { [self] in
                    self.postAccessibilityStatusResponse()
                }
                return
            }

            let helperURL = Bundle.main.bundleURL
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("Helpers", isDirectory: true)
                .appendingPathComponent("SumiFujiSettings.app", isDirectory: true)

            guard FileManager.default.fileExists(atPath: helperURL.path) else {
                return
            }

            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { _, _ in }
        }

        if Thread.isMainThread {
            performLaunch()
        } else {
            DispatchQueue.main.async(execute: performLaunch)
        }
    }

    /// `ContextCollector` で非同期に `InputContext` を収集し、
    /// `ClauseAwareConverter.convertWithClauses` で初回一括変換＋文節分割を実行する。
    /// メインスレッドをブロックせず、`isCancelled` が真となった古い世代の推論は実行開始時にスキップする。
    func convertWithClausesAsync(
        segments: [CompositionSegment],
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        completion: @escaping @Sendable (InitialConversionResult, InputContext) -> Void
    ) {
        let markedText: String? = isSecureEventInput ? nil : segments.joinedText
        let accessibilitySettingEnabled = isAccessibilityContextEnabled()

        contextCollector.collectAsync(
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput,
            isAccessibilityContextEnabled: accessibilitySettingEnabled,
            markedText: markedText,
            historyFallbackProvider: { [self] in
                self.recentHistoryText()
            }
        ) { [self] assemblyResult in
            guard !isCancelled() else {
                return
            }
            let safeContext: InputContext = assemblyResult.context.isSecureField
                ? .secure
                : assemblyResult.context

            self.converterQueue.async { [self] in
                guard !isCancelled() else {
                    return
                }
                self.refreshStoresIfNeededOnQueue()
                let activeConverter = self.resolveConverterOnQueue()
                let result = activeConverter.convertWithClauses(
                    segments: segments,
                    context: safeContext
                )
                guard !isCancelled() else {
                    return
                }
                completion(result, safeContext)
            }
        }
    }

    /// 保持済み `baseContext` を使い AX 再取得なしで注目文節を非同期再変換する。
    /// 機密入力欄では文脈合成を行わず常に `InputContext.secure` を渡す。
    func reconvertClauseAsync(
        reading: String,
        clauses: [ConversionClause],
        clauseIndex: Int,
        baseContext: InputContext,
        isCancelled: @escaping @Sendable () -> Bool,
        completion: @escaping @Sendable ([ConversionCandidate]) -> Void
    ) {
        converterQueue.async { [self] in
            guard !isCancelled() else {
                return
            }
            self.refreshStoresIfNeededOnQueue()
            let composedContext: InputContext
            if baseContext.isSecureField {
                composedContext = .secure
            } else {
                composedContext = ClauseContextComposer.compose(
                    baseContext: baseContext,
                    clauses: clauses,
                    focusedIndex: clauseIndex
                )
            }
            let activeConverter = self.resolveConverterOnQueue()
            let candidates = activeConverter.reconvertClause(
                reading: reading,
                context: composedContext
            )
            guard !isCancelled() else {
                return
            }
            completion(candidates)
        }
    }

    /// 保持済み `baseContext` を使い AX 再取得なしで文節伸縮後の再変換・残余再分割を実行する。
    /// 機密入力欄では文脈合成を行わず常に `InputContext.secure` を渡す。
    func reconvertResizedClauseAsync(
        focusedReading: String,
        trailingKanaReading: String?,
        clausesSnapshot: [ConversionClause],
        clauseIndex: Int,
        baseContext: InputContext,
        isCancelled: @escaping @Sendable () -> Bool,
        completion: @escaping @Sendable (ResizedClauseConversionResult) -> Void
    ) {
        converterQueue.async { [self] in
            guard !isCancelled() else {
                return
            }
            self.refreshStoresIfNeededOnQueue()
            let safeBaseContext: InputContext = baseContext.isSecureField ? .secure : baseContext
            let precedingSessionText: String
            let followingAfterTrailingText: String

            if safeBaseContext.isSecureField {
                precedingSessionText = ""
                followingAfterTrailingText = ""
            } else {
                if clauseIndex > 0, clauseIndex <= clausesSnapshot.count {
                    precedingSessionText = clausesSnapshot[..<clauseIndex].map(\.surface).joined()
                } else {
                    precedingSessionText = ""
                }
                // `ConversionSession` の伸縮処理は後続の連続かな文節群を単一の仮文節（clauseIndex + 1）へ畳み込むため、
                // 残余あり時は clauseIndex + 2 以降、残余なし時は clauseIndex + 1 以降が対象範囲外の文節列となる。
                let hasTrailingClause = (trailingKanaReading?.isEmpty == false)
                let followingStartIndex = hasTrailingClause ? (clauseIndex + 2) : (clauseIndex + 1)
                if followingStartIndex >= 0, followingStartIndex < clausesSnapshot.count {
                    followingAfterTrailingText = clausesSnapshot[followingStartIndex...].map(\.surface).joined()
                } else {
                    followingAfterTrailingText = ""
                }
            }

            let activeConverter = self.resolveConverterOnQueue()
            let result = activeConverter.reconvertResizedClause(
                focusedReading: focusedReading,
                trailingKanaReading: trailingKanaReading,
                baseContext: safeBaseContext,
                precedingSessionText: precedingSessionText,
                followingAfterTrailingText: followingAfterTrailingText
            )
            guard !isCancelled() else {
                return
            }
            completion(result)
        }
    }

    /// 確定文字列をメモリ上の履歴バッファへ記録する。
    /// `IsSecureEventInputEnabled()` が真のとき、およびフォーカス要素が `AXSecureTextField` のときは
    /// プライバシー保護のため記録を完全にスキップする。
    func recordCommittedText(
        _ text: String,
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool
    ) {
        guard !isSecureEventInput, !text.isEmpty else {
            return
        }

        let accessibilitySettingEnabled = isAccessibilityContextEnabled()
        contextCollector.checkSecureFieldForCommitAsync(
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput,
            isAccessibilityContextEnabled: accessibilitySettingEnabled
        ) { [self] isSecureField in
            guard !isSecureField else {
                return
            }
            self.historyLock.lock()
            self.historyBuffer.append(text, isSecureField: false)
            self.historyLock.unlock()
        }
    }

    // MARK: - 内部ヘルパー

    private func recentHistoryText() -> String? {
        historyLock.lock()
        let recentText = historyBuffer.recentText(maxLength: CommittedHistoryBuffer.defaultMaxCharacterCount)
        historyLock.unlock()
        return recentText.isEmpty ? nil : recentText
    }

    private func resolveConverterOnQueue() -> any ClauseAwareConverter {
        if let existing = converter {
            return existing
        }
        // プリウォーム完了前の変換要求を待たせないよう軽量リランカー単体で即座に立ち上げ、
        // ローカルモデルが存在する場合は別キューで非同期に Hybrid（Zenzai）へ昇格する。
        // ユーザー辞書プロバイダは fallbackBase / 昇格後 zenzaiBase の双方で共有する。
        let coordinator = WarmupPromotingConverter.makeDefaultHybrid(
            preloadDictionary: true,
            userDictionaryProvider: userDictionaryStore
        )
        coordinator.startWarmup()
        let created: any ClauseAwareConverter = coordinator
        converter = created
        return created
    }

    /// 現在の `RomajiCustomStore` 世代番号および `NumberWidthMode` に同期した不変 `RomajiRuleTable` を O(1) で返す。
    private func currentCachedRomajiTable(numberWidthMode: NumberWidthMode) -> RomajiRuleTable {
        let storeGeneration = romajiCustomStore.currentGeneration()

        romajiTableCacheLock.lock()
        if hasBuiltRomajiTableCache,
           cachedRomajiTableGeneration == storeGeneration,
           cachedRomajiTableNumberWidthMode == numberWidthMode {
            let table = cachedRomajiTable
            romajiTableCacheLock.unlock()
            return table
        }
        romajiTableCacheLock.unlock()

        return refreshRomajiTableCache(numberWidthMode: numberWidthMode)
    }

    @discardableResult
    private func refreshRomajiTableCache(numberWidthMode: NumberWidthMode? = nil) -> RomajiRuleTable {
        let effectiveNumberWidthMode = numberWidthMode ?? settingsStore.currentSettings().numberWidthMode
        let snapshot = romajiCustomStore.currentLoadResult()
        let rebuilt = RomajiRuleTable.overlaying(
            customEntries: snapshot.entries,
            enabled: true,
            numberWidthMode: effectiveNumberWidthMode
        )

        romajiTableCacheLock.lock()
        cachedRomajiTable = rebuilt
        cachedRomajiTableGeneration = snapshot.generation
        cachedRomajiTableNumberWidthMode = effectiveNumberWidthMode
        hasBuiltRomajiTableCache = true
        romajiTableCacheLock.unlock()
        return rebuilt
    }

    /// 経路 (C) 補助: キー入力ホットパスを一切ブロックせず、スロットル間隔経過時のみバックグラウンドで設定・ローマ字カスタム再検査を行う。
    private func scheduleThrottledSettingsCheckIfNeeded() {
        let now = CFAbsoluteTimeGetCurrent()
        watcherLock.lock()
        let shouldDispatch = (now - lastAsyncThrottleDispatchTime) >= reloadThrottleSeconds
        if shouldDispatch {
            lastAsyncThrottleDispatchTime = now
        }
        watcherLock.unlock()

        guard shouldDispatch else {
            return
        }
        watcherQueue.async { [weak self] in
            guard let self else { return }
            let settingsChanged = self.settingsStore.reloadIfNeeded(minInterval: self.reloadThrottleSeconds)
            let romajiChanged = self.romajiCustomStore.reloadIfNeeded(minInterval: self.reloadThrottleSeconds)
            if settingsChanged || romajiChanged {
                self.refreshRomajiTableCache()
            }
            self.attachDirectoryWatcherIfNeeded()
        }
    }

    /// 経路 (C): `converterQueue` 上でスロットル付き `(mtime, size, inode)` チェックを行う。
    private func refreshStoresIfNeededOnQueue() {
        _ = userDictionaryStore.reloadIfNeeded(minInterval: reloadThrottleSeconds)
        let settingsChanged = settingsStore.reloadIfNeeded(minInterval: reloadThrottleSeconds)
        let romajiChanged = romajiCustomStore.reloadIfNeeded(minInterval: reloadThrottleSeconds)
        if settingsChanged || romajiChanged {
            refreshRomajiTableCache()
        }

        watcherLock.lock()
        let hasWatcher = (directoryWatcherSource != nil)
        watcherLock.unlock()
        if !hasWatcher {
            watcherQueue.async { [self] in
                self.attachDirectoryWatcherIfNeeded()
            }
        }
    }

    /// 経路 (B): `~/Library/Application Support/SumiFuji/` のディレクトリ変更を `DispatchSource` で監視する。
    /// ディレクトリ未作成時は自動生成せず、後続通知やスロットル検査で存在を検知した時点で接続する。
    private func attachDirectoryWatcherIfNeeded() {
        watcherLock.lock()
        if directoryWatcherSource != nil {
            watcherLock.unlock()
            return
        }
        watcherLock.unlock()

        let dirPath = paths.baseDirectoryURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dirPath, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return
        }

        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else {
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: watcherQueue
        )

        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            let flags = source?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.detachDirectoryWatcher()
            }
            self.scheduleCoalescedDirectoryReload()
        }

        source.setCancelHandler {
            close(fd)
        }

        watcherLock.lock()
        if directoryWatcherSource != nil {
            watcherLock.unlock()
            source.cancel()
            return
        }
        directoryWatcherSource = source
        watcherLock.unlock()

        source.resume()
    }

    private func detachDirectoryWatcher() {
        watcherLock.lock()
        let existing = directoryWatcherSource
        directoryWatcherSource = nil
        watcherLock.unlock()
        existing?.cancel()
    }

    private func scheduleCoalescedDirectoryReload() {
        watcherLock.lock()
        pendingDirectoryReloadWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.converterQueue.async {
                _ = self.userDictionaryStore.reloadIfChanged()
                let settingsChanged = self.settingsStore.reloadIfChanged()
                let romajiChanged = self.romajiCustomStore.reloadIfChanged()
                if settingsChanged || romajiChanged {
                    self.refreshRomajiTableCache()
                }
            }
            self.attachDirectoryWatcherIfNeeded()
        }
        pendingDirectoryReloadWorkItem = workItem
        watcherLock.unlock()

        watcherQueue.asyncAfter(deadline: .now() + 0.08, execute: workItem)
    }

    private func postAccessibilityStatusResponse() {
        let trusted = AXIsProcessTrusted()
        DistributedNotificationCenter.default().postNotificationName(
            SumiFujiIPCConstants.accessibilityStatusResponseNotification,
            object: nil,
            userInfo: [SumiFujiIPCConstants.accessibilityTrustedUserInfoKey: trusted],
            deliverImmediately: true
        )
    }
}
