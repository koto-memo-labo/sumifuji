import AppKit
import ApplicationServices
import Darwin
import Foundation
import IMECore
import KotoTypeStorage

/// IME アプリプロセス内で共有するランタイムサービス。
/// 変換エンジンは必ず `ClauseAwareConverter`（`ContextAwareConverter`）プロトコル越しに扱い、
/// 取得した文脈および確定履歴バッファは揮発性メモリ上のみで保持する（ディスク保存・ログ出力は行わない）。
/// 永続データ（`user_dictionary.tsv`・`settings.json`）は 3 重経路（分散通知・ディレクトリ監視・スロットル付きメタデータ検査）で
/// メインスレッドをブロックせずに自動反映する。
final class RuntimeServices: @unchecked Sendable {
    static let shared = RuntimeServices()

    private let paths = KotoTypePaths.default
    private let settingsStore: SettingsStore
    private let userDictionaryStore: UserDictionaryStore
    private let reloadThrottleSeconds: TimeInterval = 1.0

    private let converterQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.KotoType.converter",
        qos: .userInteractive
    )
    private let watcherQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.KotoType.configWatcher",
        qos: .utility
    )

    private let historyLock = NSLock()
    private var historyBuffer = CommittedHistoryBuffer()
    private var converter: (any ClauseAwareConverter)?
    private let contextCollector = ContextCollector.shared

    private let watcherLock = NSLock()
    private var isMonitoringConfiguration = false
    private var notificationObservers: [NSObjectProtocol] = []
    private var directoryWatcherSource: (any DispatchSourceFileSystemObject)?
    private var pendingDirectoryReloadWorkItem: DispatchWorkItem?

    private init() {
        self.settingsStore = SettingsStore(paths: paths)
        self.userDictionaryStore = UserDictionaryStore(paths: paths)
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
            forName: KotoTypeIPCConstants.userDictionaryDidChangeNotification,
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
            forName: KotoTypeIPCConstants.settingsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.converterQueue.async {
                _ = self.settingsStore.reloadIfChanged()
                self.watcherQueue.async {
                    self.attachDirectoryWatcherIfNeeded()
                }
            }
        }

        // KotoType 本体自身の Accessibility 権限状態（Bool のみ）を設定アプリへ応答する。
        // 本文・登録語・ファイルパスは一切乗せない。
        let statusRequestObserver = center.addObserver(
            forName: KotoTypeIPCConstants.accessibilityStatusRequestNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.watcherQueue.async {
                self.postAccessibilityStatusResponse()
            }
        }

        watcherLock.lock()
        notificationObservers = [dictObserver, settingsObserver, statusRequestObserver]
        watcherLock.unlock()

        watcherQueue.async { [self] in
            self.attachDirectoryWatcherIfNeeded()
        }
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

    /// 別プロセス設定アプリ（`Contents/Helpers/KotoTypeSettings.app`）を開く。
    /// すでに起動中の場合は重複起動せず既存ウィンドウを最前面化する。
    func openSettingsApp() {
        let runningSettingsApps = NSRunningApplication.runningApplications(
            withBundleIdentifier: KotoTypeIPCConstants.settingsAppBundleIdentifier
        )
        if let existingApp = runningSettingsApps.first(where: { !$0.isTerminated }) {
            existingApp.activate(options: [])
            DistributedNotificationCenter.default().postNotificationName(
                KotoTypeIPCConstants.openSettingsWindowNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            watcherQueue.async { [self] in
                self.postAccessibilityStatusResponse()
            }
            return
        }

        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("KotoTypeSettings.app", isDirectory: true)

        guard FileManager.default.fileExists(atPath: helperURL.path) else {
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { _, _ in }
    }

    /// 現在のメモリキャッシュから周囲文脈読み込み設定値を取得する（ディスク I/O なし）。
    func isAccessibilityContextEnabled() -> Bool {
        settingsStore.currentSettings().accessibilityContextEnabled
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

    /// 経路 (C): `converterQueue` 上でスロットル付き `(mtime, size, inode)` チェックを行う。
    private func refreshStoresIfNeededOnQueue() {
        _ = userDictionaryStore.reloadIfNeeded(minInterval: reloadThrottleSeconds)
        _ = settingsStore.reloadIfNeeded(minInterval: reloadThrottleSeconds)

        watcherLock.lock()
        let hasWatcher = (directoryWatcherSource != nil)
        watcherLock.unlock()
        if !hasWatcher {
            watcherQueue.async { [self] in
                self.attachDirectoryWatcherIfNeeded()
            }
        }
    }

    /// 経路 (B): `~/Library/Application Support/KotoType/` のディレクトリ変更を `DispatchSource` で監視する。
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
                _ = self.settingsStore.reloadIfChanged()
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
            KotoTypeIPCConstants.accessibilityStatusResponseNotification,
            object: nil,
            userInfo: [KotoTypeIPCConstants.accessibilityTrustedUserInfoKey: trusted],
            deliverImmediately: true
        )
    }
}
