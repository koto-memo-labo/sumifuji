import AppKit
import ApplicationServices
import Carbon
import Foundation
import IMECore
import SumiFujiStorage

/// メインスレッドで軽量取得したアクティブアプリのメタデータ。
struct FrontmostAppSnapshot: Equatable, Sendable {
    let appName: String?
    let bundleIdentifier: String?
    let processIdentifier: pid_t?

    static func current() -> FrontmostAppSnapshot {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return FrontmostAppSnapshot(appName: nil, bundleIdentifier: nil, processIdentifier: nil)
        }
        return FrontmostAppSnapshot(
            appName: app.localizedName,
            bundleIdentifier: app.bundleIdentifier,
            processIdentifier: app.processIdentifier
        )
    }
}

/// Accessibility API（`AXUIElement`）を用いてアクティブアプリの文脈を収集するコレクター。
/// - 取得したテキスト本文・ウィンドウタイトルはメモリ上のみで扱い、ログ出力・ディスク保存は一切行わない。
/// - Accessibility 権限ダイアログを勝手に表示せず（`AXIsProcessTrusted()` のみ使用）、未許可時はフォールバックする。
/// - `IsSecureEventInputEnabled()` および `AXSecureTextField` では文脈取得を完全にスキップする。
final class ContextCollector: @unchecked Sendable {
    static let shared = ContextCollector()

    /// 文脈取得全体のデフォルト時間バジェット（秒）。
    static let defaultBudgetSeconds: TimeInterval = 0.050
    /// ショートカット起動時の選択テキスト取得に使うデフォルト時間バジェット（秒）。
    static let defaultSelectedTextBudgetSeconds: TimeInterval = 0.080
    /// 第 1 経路成功後の軽量 `AXSecureTextField` 確認に使うデフォルト時間バジェット（秒）。
    static let defaultSecureCheckBudgetSeconds: TimeInterval = 0.040

    private enum Config {
        /// 単発の AX IPC に設定するタイムアウト（秒）。応答停止アプリでのハングを防ぐ。
        static let axMessagingTimeoutSeconds: Float = 0.040
        /// 確定時の軽量 SecureField 判定に使うタイムアウト（秒）。
        static let secureCheckTimeoutSeconds: Float = 0.020
        /// 親要素へ遡って検査する最大階層数。
        static let maxParentInspectionDepth = 2
        /// Chromium 向け Web Accessibility 有効化属性。
        static let manualAccessibilityAttribute = "AXManualAccessibility"
        /// 親要素フォールバックでテキスト取得を許可する入力要素ロール（ページ全体を取得しないよう限定）。
        static let allowedParentTextRoles: Set<String> = [
            "AXTextArea",
            "AXTextField",
            "AXComboBox",
            "AXSearchField",
        ]
        /// `AXStringForRange` 非対応アプリで `AXValue` 全文フォールバックを許可する最大文字数安全上限。
        /// これを超える超巨大ドキュメントでは全文 IPC によるタイムアウト・ハングを避け履歴フォールバックへ逃がす。
        static let maxAXValueFallbackCharacterCount = 100_000
    }

    /// タイムアウトとバックグラウンド完了の競合を防ぐ1回限り実行ゲート。
    private final class OneShotGate: @unchecked Sendable {
        private let lock = NSLock()
        private var hasFired = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if hasFired {
                return false
            }
            hasFired = true
            return true
        }
    }

    private let workQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.SumiFuji.context",
        qos: .userInitiated
    )
    private let timeoutQueue = DispatchQueue(
        label: "io.github.koto-memo-labo.inputmethod.SumiFuji.context.timeout",
        qos: .userInteractive
    )
    private let stateLock = NSLock()
    private var manualAccessibilityAppliedPIDs: Set<pid_t> = []
    private var isCollectionInFlight = false
    private var activateObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var accessibilityContextEnabledProvider: @Sendable () -> Bool = { true }

    private init() {}

    /// 周囲文脈読み込み設定の現在値プロバイダを登録する（メインスレッド非ブロック・メモリキャッシュ参照想定）。
    func setAccessibilityContextEnabledProvider(_ provider: @escaping @Sendable () -> Bool) {
        stateLock.lock()
        accessibilityContextEnabledProvider = provider
        stateLock.unlock()
    }

    private func isAccessibilityContextEnabledBySetting() -> Bool {
        stateLock.lock()
        let provider = accessibilityContextEnabledProvider
        stateLock.unlock()
        return provider()
    }

    /// アクティブアプリの切替監視を開始し、Chromium 系アプリ（Chrome / Gemini PWA 等）へ
    /// バックグラウンドで1回だけ `AXManualAccessibility` を事前適用する。
    func startMonitoringWorkspace() {
        stateLock.lock()
        let alreadyMonitoring = (activateObserver != nil)
        stateLock.unlock()
        guard !alreadyMonitoring else {
            return
        }

        let center = NSWorkspace.shared.notificationCenter
        let onActivate = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let bundleID = app.bundleIdentifier
            guard ContextAssembler.isChromiumBundleIdentifier(bundleID) else {
                return
            }
            self.workQueue.async {
                guard self.isAccessibilityContextEnabledBySetting(),
                      AXIsProcessTrusted() else {
                    return
                }
                _ = self.ensureManualAccessibilityIfNeeded(pid: pid, bundleIdentifier: bundleID)
            }
        }

        let onTerminate = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self.removeAppliedPID(app.processIdentifier)
        }

        stateLock.lock()
        activateObserver = onActivate
        terminateObserver = onTerminate
        stateLock.unlock()

        // 起動時点で既に前面が Chromium 系アプリだった場合も事前準備しておく。
        let current = FrontmostAppSnapshot.current()
        if let pid = current.processIdentifier,
           ContextAssembler.isChromiumBundleIdentifier(current.bundleIdentifier) {
            workQueue.async { [weak self] in
                guard let self,
                      self.isAccessibilityContextEnabledBySetting(),
                      AXIsProcessTrusted() else {
                    return
                }
                _ = self.ensureManualAccessibilityIfNeeded(pid: pid, bundleIdentifier: current.bundleIdentifier)
            }
        }
    }

    /// タイムアウト付きで非同期に文脈を収集し、`InputContext` と安全なメトリクスを返す。
    /// メインスレッドを一切ブロックしない。
    func collectAsync(
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        isAccessibilityContextEnabled: Bool? = nil,
        markedText: String? = nil,
        historyFallbackProvider: @escaping @Sendable () -> String?,
        budgetSeconds: TimeInterval = ContextCollector.defaultBudgetSeconds,
        maxPrecedingLength: Int = ContextTextExtractor.defaultMaxPrecedingLength,
        completion: @escaping @Sendable (ContextAssemblyResult) -> Void
    ) {
        let startTime = CFAbsoluteTimeGetCurrent()
        let effectiveMaxPrecedingLength = max(0, maxPrecedingLength)
        let settingEnabled = isAccessibilityContextEnabled ?? isAccessibilityContextEnabledBySetting()

        // 最速パス 1: SecureEventInput 有効時は設定 ON/OFF に関わらず AX に一切触れず即座に除外する。
        if isSecureEventInput {
            let observation = ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: AXIsProcessTrusted(),
                isAccessibilityContextEnabled: settingEnabled,
                isSecureEventInputEnabled: true,
                textObservation: .unavailable,
                markedText: nil,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
            completion(
                ContextAssembler.assemble(
                    observation: observation,
                    historyFallbackText: nil,
                    maxPrecedingLength: effectiveMaxPrecedingLength
                )
            )
            return
        }

        // 最速パス 2: 設定で周囲文脈読み込みが OFF のときは AXUIElement / AXManualAccessibility を完全スキップし、
        // 確定履歴フォールバックへ落とす。
        guard settingEnabled else {
            let observation = ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: AXIsProcessTrusted(),
                isAccessibilityContextEnabled: false,
                isSecureEventInputEnabled: false,
                textObservation: .unavailable,
                markedText: nil,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
            let result = ContextAssembler.assemble(
                observation: observation,
                historyFallbackText: historyFallbackProvider(),
                maxPrecedingLength: effectiveMaxPrecedingLength
            )
            completion(result)
            return
        }

        // 最速パス 3: Accessibility 権限 OFF 時はダイアログを出さず即座に履歴フォールバックする。
        guard AXIsProcessTrusted() else {
            let observation = ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: false,
                isAccessibilityContextEnabled: true,
                isSecureEventInputEnabled: false,
                textObservation: .permissionDenied,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
            let result = ContextAssembler.assemble(
                observation: observation,
                historyFallbackText: historyFallbackProvider(),
                maxPrecedingLength: effectiveMaxPrecedingLength
            )
            completion(result)
            return
        }

        // 前回の AX 取得がバックグラウンドでまだ完了していない場合は詰まりを避けて即フォールバックする。
        guard tryBeginInFlightCollection() else {
            let observation = ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: true,
                isSecureEventInputEnabled: false,
                textObservation: .timedOut,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
            let result = ContextAssembler.assemble(
                observation: observation,
                historyFallbackText: historyFallbackProvider(),
                maxPrecedingLength: effectiveMaxPrecedingLength
            )
            completion(result)
            return
        }

        let effectiveBudget = max(0.010, budgetSeconds)
        let deadline = startTime + effectiveBudget
        let gate = OneShotGate()

        timeoutQueue.asyncAfter(deadline: .now() + effectiveBudget) { [self] in
            guard gate.claim() else {
                return
            }
            let observation = ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: true,
                isSecureEventInputEnabled: false,
                textObservation: .timedOut,
                manualAccessibilityApplied: self.isManualAccessibilityApplied(pid: appSnapshot.processIdentifier),
                elapsedMilliseconds: self.elapsedMilliseconds(since: startTime)
            )
            let result = ContextAssembler.assemble(
                observation: observation,
                historyFallbackText: historyFallbackProvider(),
                maxPrecedingLength: effectiveMaxPrecedingLength
            )
            completion(result)
        }

        workQueue.async { [self] in
            defer {
                self.endInFlightCollection()
            }
            let observation = self.performAXCollection(
                appSnapshot: appSnapshot,
                markedText: markedText,
                maxPrecedingLength: effectiveMaxPrecedingLength,
                startTime: startTime,
                deadline: deadline
            )
            guard gate.claim() else {
                return
            }
            let result = ContextAssembler.assemble(
                observation: observation,
                historyFallbackText: historyFallbackProvider(),
                maxPrecedingLength: effectiveMaxPrecedingLength
            )
            completion(result)
        }
    }

    /// 確定履歴への記録前に、現在のフォーカス要素が機密入力欄（`AXSecureTextField`）かを非同期で軽量判定する。
    /// 設定で周囲文脈読み込みが OFF の場合でも、`IsSecureEventInputEnabled()` による遮断は必ず維持する。
    func checkSecureFieldForCommitAsync(
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        isAccessibilityContextEnabled: Bool? = nil,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        if isSecureEventInput {
            completion(true)
            return
        }
        let settingEnabled = isAccessibilityContextEnabled ?? isAccessibilityContextEnabledBySetting()
        guard settingEnabled else {
            completion(false)
            return
        }
        guard AXIsProcessTrusted(), let pid = appSnapshot.processIdentifier else {
            completion(false)
            return
        }

        workQueue.async { [self] in
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, Config.secureCheckTimeoutSeconds)

            guard let focusedElement = self.resolveFocusedElement(
                from: appElement,
                timeoutSeconds: Config.secureCheckTimeoutSeconds
            ) else {
                completion(false)
                return
            }

            let chain = self.inspectElementChain(
                startingAt: focusedElement,
                timeoutSeconds: Config.secureCheckTimeoutSeconds
            )
            let isSecure = ContextAssembler.isSecureField(
                isSecureEventInputEnabled: false,
                inspectedElementRoles: chain.roles
            )
            completion(isSecure)
        }
    }

    /// タイムアウト付きで現在のフォーカス要素が `AXSecureTextField` かを非同期確認する。
    /// `IsSecureEventInputEnabled()` が真のときは即座に `true`、AX トグル OFF または権限 OFF のときは AX に触れず `false` を返す。
    func checkSecureFieldWithBudgetAsync(
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        isAccessibilityContextEnabled: Bool? = nil,
        budgetSeconds: TimeInterval = ContextCollector.defaultSecureCheckBudgetSeconds,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        if isSecureEventInput {
            completion(true)
            return
        }
        let settingEnabled = isAccessibilityContextEnabled ?? isAccessibilityContextEnabledBySetting()
        guard settingEnabled, AXIsProcessTrusted(), let pid = appSnapshot.processIdentifier else {
            completion(false)
            return
        }

        let effectiveBudget = max(0.015, budgetSeconds)
        let gate = OneShotGate()

        timeoutQueue.asyncAfter(deadline: .now() + effectiveBudget) {
            guard gate.claim() else {
                return
            }
            completion(false)
        }

        workQueue.async { [self] in
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, Config.secureCheckTimeoutSeconds)

            guard let focusedElement = self.resolveFocusedElement(
                from: appElement,
                timeoutSeconds: Config.secureCheckTimeoutSeconds
            ) else {
                if gate.claim() {
                    completion(false)
                }
                return
            }

            let chain = self.inspectElementChain(
                startingAt: focusedElement,
                timeoutSeconds: Config.secureCheckTimeoutSeconds
            )
            let isSecure = ContextAssembler.isSecureField(
                isSecureEventInputEnabled: false,
                inspectedElementRoles: chain.roles
            )
            if gate.claim() {
                completion(isSecure)
            }
        }
    }

    /// ショートカット起動時の第 2 経路として、非同期・短タイムアウトで現在選択中のテキストを取得する。
    /// - `IsSecureEventInputEnabled()` / `AXSecureTextField` では完全遮断して `nil` を返す。
    /// - `settings.json` の周囲文脈読み込みトグル OFF または AX 権限 OFF 時は AX に一切触れず即 `nil` を返す。
    /// - 全文読み取り（`kAXValueAttribute`）は行わず、`kAXSelectedTextAttribute` と安全範囲内の
    ///   `kAXStringForRangeParameterizedAttribute` のみを使用する。
    func collectSelectedTextAsync(
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        isAccessibilityContextEnabled: Bool? = nil,
        budgetSeconds: TimeInterval = ContextCollector.defaultSelectedTextBudgetSeconds,
        completion: @escaping @Sendable (String?) -> Void
    ) {
        if isSecureEventInput {
            completion(nil)
            return
        }

        let settingEnabled = isAccessibilityContextEnabled ?? isAccessibilityContextEnabledBySetting()
        guard settingEnabled, AXIsProcessTrusted(), let pid = appSnapshot.processIdentifier else {
            completion(nil)
            return
        }

        let effectiveBudget = max(0.020, budgetSeconds)
        let deadline = CFAbsoluteTimeGetCurrent() + effectiveBudget
        let gate = OneShotGate()

        timeoutQueue.asyncAfter(deadline: .now() + effectiveBudget) {
            guard gate.claim() else {
                return
            }
            completion(nil)
        }

        workQueue.async { [self] in
            let rawSelected = self.performAXSelectedTextCollection(
                pid: pid,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                deadline: deadline
            )
            guard gate.claim() else {
                return
            }
            completion(UserDictionaryPrefillSanitizer.sanitize(rawSelected))
        }
    }

    private func performAXSelectedTextCollection(
        pid: pid_t,
        bundleIdentifier: String?,
        deadline: CFAbsoluteTime
    ) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Config.axMessagingTimeoutSeconds)

        _ = ensureManualAccessibilityIfNeeded(pid: pid, bundleIdentifier: bundleIdentifier)
        if CFAbsoluteTimeGetCurrent() >= deadline {
            return nil
        }

        guard let focusedElement = resolveFocusedElement(
            from: appElement,
            timeoutSeconds: Config.axMessagingTimeoutSeconds
        ) else {
            return nil
        }

        let chain = inspectElementChain(
            startingAt: focusedElement,
            timeoutSeconds: Config.axMessagingTimeoutSeconds
        )

        // 機密入力欄（AXSecureTextField）はテキスト属性に触れる前に完全遮断する。
        if ContextAssembler.isSecureField(
            isSecureEventInputEnabled: false,
            inspectedElementRoles: chain.roles
        ) {
            return nil
        }

        for element in chain.elements {
            if CFAbsoluteTimeGetCurrent() >= deadline {
                return nil
            }
            if let selected = Self.copyStringAttribute(kAXSelectedTextAttribute, from: element),
               !selected.isEmpty {
                return selected
            }
            if let selectedRange = Self.copySelectedUTF16Range(from: element),
               selectedRange.length > 0 {
                if selectedRange.length > UserDictionaryPrefillSanitizer.maxRawUTF16SelectionLength {
                    return nil
                }
                if let rangedText = Self.copyStringForRange(selectedRange, from: element),
                   !rangedText.isEmpty {
                    return rangedText
                }
            }
        }

        return nil
    }

    // MARK: - AX 収集本体（workQueue 上でのみ実行）

    private struct ElementChain {
        let elements: [AXUIElement]
        let roles: [AXElementRoleInfo]
    }

    private func performAXCollection(
        appSnapshot: FrontmostAppSnapshot,
        markedText: String?,
        maxPrecedingLength: Int,
        startTime: CFAbsoluteTime,
        deadline: CFAbsoluteTime
    ) -> ContextObservation {
        guard let pid = appSnapshot.processIdentifier else {
            return ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: true,
                isSecureEventInputEnabled: false,
                textObservation: .unavailable,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Config.axMessagingTimeoutSeconds)

        let manualAXApplied = ensureManualAccessibilityIfNeeded(
            pid: pid,
            bundleIdentifier: appSnapshot.bundleIdentifier
        )

        if CFAbsoluteTimeGetCurrent() >= deadline {
            return ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: true,
                isSecureEventInputEnabled: false,
                textObservation: .timedOut,
                manualAccessibilityApplied: manualAXApplied,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
        }

        // 1. フォーカス要素を取得し、最優先で SecureField 判定を行う（タイトル・本文を読む前に遮断）。
        let focusedElement = resolveFocusedElement(
            from: appElement,
            timeoutSeconds: Config.axMessagingTimeoutSeconds
        )

        var inspectedChain = ElementChain(elements: [], roles: [])
        if let focusedElement {
            inspectedChain = inspectElementChain(
                startingAt: focusedElement,
                timeoutSeconds: Config.axMessagingTimeoutSeconds
            )
            if ContextAssembler.isSecureField(
                isSecureEventInputEnabled: false,
                inspectedElementRoles: inspectedChain.roles
            ) {
                return ContextObservation(
                    appName: appSnapshot.appName,
                    bundleIdentifier: appSnapshot.bundleIdentifier,
                    isAccessibilityTrusted: true,
                    isSecureEventInputEnabled: false,
                    inspectedElementRoles: inspectedChain.roles,
                    rawWindowTitle: nil,
                    textObservation: .unavailable,
                    manualAccessibilityApplied: manualAXApplied,
                    usedPartialRangeFetch: false,
                    elapsedMilliseconds: elapsedMilliseconds(since: startTime)
                )
            }
        }

        if CFAbsoluteTimeGetCurrent() >= deadline {
            return ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: true,
                isSecureEventInputEnabled: false,
                inspectedElementRoles: inspectedChain.roles,
                textObservation: .timedOut,
                manualAccessibilityApplied: manualAXApplied,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
        }

        // 2. ウィンドウタイトルを取得（AXFocusedWindow → AXMainWindow の順）。
        let rawWindowTitle = copyWindowTitle(from: appElement)

        if CFAbsoluteTimeGetCurrent() >= deadline {
            return ContextObservation(
                appName: appSnapshot.appName,
                bundleIdentifier: appSnapshot.bundleIdentifier,
                isAccessibilityTrusted: true,
                isSecureEventInputEnabled: false,
                inspectedElementRoles: inspectedChain.roles,
                rawWindowTitle: rawWindowTitle,
                textObservation: .timedOut,
                manualAccessibilityApplied: manualAXApplied,
                elapsedMilliseconds: elapsedMilliseconds(since: startTime)
            )
        }

        // 3. フォーカス要素（または親のテキスト入力要素）から前後テキスト用データを取得する。
        let (textObservation, usedPartialRange) = readTextObservation(
            from: inspectedChain,
            maxPrecedingLength: maxPrecedingLength,
            deadline: deadline
        )

        return ContextObservation(
            appName: appSnapshot.appName,
            bundleIdentifier: appSnapshot.bundleIdentifier,
            isAccessibilityTrusted: true,
            isSecureEventInputEnabled: false,
            inspectedElementRoles: inspectedChain.roles,
            rawWindowTitle: rawWindowTitle,
            textObservation: textObservation,
            markedText: markedText,
            manualAccessibilityApplied: manualAXApplied,
            usedPartialRangeFetch: usedPartialRange,
            elapsedMilliseconds: elapsedMilliseconds(since: startTime)
        )
    }

    private func resolveFocusedElement(
        from appElement: AXUIElement,
        timeoutSeconds: Float
    ) -> AXUIElement? {
        if let appFocused = Self.copyElementAttribute(kAXFocusedUIElementAttribute, from: appElement) {
            AXUIElementSetMessagingTimeout(appFocused, timeoutSeconds)
            return appFocused
        }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, timeoutSeconds)
        if let systemFocused = Self.copyElementAttribute(kAXFocusedUIElementAttribute, from: systemWide) {
            AXUIElementSetMessagingTimeout(systemFocused, timeoutSeconds)
            return systemFocused
        }

        return nil
    }

    private func inspectElementChain(
        startingAt element: AXUIElement,
        timeoutSeconds: Float
    ) -> ElementChain {
        var elements: [AXUIElement] = []
        var roles: [AXElementRoleInfo] = []
        var current: AXUIElement? = element

        for depth in 0...Config.maxParentInspectionDepth {
            guard let target = current else {
                break
            }
            AXUIElementSetMessagingTimeout(target, timeoutSeconds)
            let role = Self.copyStringAttribute(kAXRoleAttribute, from: target)
            let subrole = Self.copyStringAttribute(kAXSubroleAttribute, from: target)
            elements.append(target)
            roles.append(AXElementRoleInfo(role: role, subrole: subrole))

            // 機密入力欄と判明した時点で即座に打ち切る。
            if role == ContextAssembler.secureTextFieldIdentifier
                || subrole == ContextAssembler.secureTextFieldIdentifier {
                break
            }

            if depth < Config.maxParentInspectionDepth {
                current = Self.copyElementAttribute(kAXParentAttribute, from: target)
            }
        }

        return ElementChain(elements: elements, roles: roles)
    }

    private func copyWindowTitle(from appElement: AXUIElement) -> String? {
        if let focusedWindow = Self.copyElementAttribute(kAXFocusedWindowAttribute, from: appElement) {
            AXUIElementSetMessagingTimeout(focusedWindow, Config.axMessagingTimeoutSeconds)
            if let title = Self.copyStringAttribute(kAXTitleAttribute, from: focusedWindow), !title.isEmpty {
                return title
            }
        }

        if let mainWindow = Self.copyElementAttribute(kAXMainWindowAttribute, from: appElement) {
            AXUIElementSetMessagingTimeout(mainWindow, Config.axMessagingTimeoutSeconds)
            if let title = Self.copyStringAttribute(kAXTitleAttribute, from: mainWindow), !title.isEmpty {
                return title
            }
        }

        return nil
    }

    private func readTextObservation(
        from chain: ElementChain,
        maxPrecedingLength: Int,
        deadline: CFAbsoluteTime
    ) -> (AXTextObservation, Bool) {
        guard !chain.elements.isEmpty else {
            return (.unavailable, false)
        }

        // まずはフォーカス要素自身から取得を試みる。
        if let selfResult = readTextFromSingleElement(
            chain.elements[0],
            maxPrecedingLength: maxPrecedingLength
        ) {
            // 自身で非空テキストが取れた場合、または自身がテキスト入力ロールの場合はそのまま採用する。
            let selfRole = chain.roles.first?.role
            if !selfResult.text.isEmpty || (selfRole.map { Config.allowedParentTextRoles.contains($0) } == true) {
                return (.text(selfResult.text, selectedUTF16Range: selfResult.selectedRange), selfResult.usedPartialRange)
            }
        }

        // Web の contenteditable 等で子要素（AXStaticText / AXGroup）にフォーカスが落ちている場合のみ、
        // 入力要素ロールを持つ直近親（最大2階層）から取得を試みる。
        if chain.elements.count > 1 {
            for index in 1..<chain.elements.count {
                if CFAbsoluteTimeGetCurrent() >= deadline {
                    return (.timedOut, false)
                }
                guard let parentRole = chain.roles[index].role,
                      Config.allowedParentTextRoles.contains(parentRole) else {
                    continue
                }
                if let parentResult = readTextFromSingleElement(
                    chain.elements[index],
                    maxPrecedingLength: maxPrecedingLength
                ) {
                    return (
                        .text(parentResult.text, selectedUTF16Range: parentResult.selectedRange),
                        parentResult.usedPartialRange
                    )
                }
            }
        }

        return (.unavailable, false)
    }

    private struct SingleElementTextResult {
        let text: String
        let selectedRange: UTF16Range?
        let usedPartialRange: Bool
    }

    private func readTextFromSingleElement(
        _ element: AXUIElement,
        maxPrecedingLength: Int
    ) -> SingleElementTextResult? {
        let selectedRange = Self.copySelectedUTF16Range(from: element)
        let characterCount = Self.copyIntAttribute(kAXNumberOfCharactersAttribute, from: element)

        // 長文入力欄では AXStringForRange でカーソル周辺のみ部分取得し IPC 転送量を抑える。
        if let selectedRange,
           let characterCount,
           characterCount > ContextTextExtractor.defaultPartialFetchThreshold,
           let window = ContextTextExtractor.partialFetchWindow(
               totalUTF16Length: characterCount,
               selectedUTF16Range: selectedRange,
               maxPrecedingLength: maxPrecedingLength
           ),
           let partialText = Self.copyStringForRange(window.fetchRange, from: element) {
            return SingleElementTextResult(
                text: partialText,
                selectedRange: window.relativeSelectedRange,
                usedPartialRange: true
            )
        }

        // 通常サイズまたは部分取得非対応時は AXValue を取得する。
        // ただし超巨大ドキュメントでは全文 IPC によるハング・タイムアウトを防ぐため安全上限で抑止する。
        let canFallbackToAXValue = characterCount.map { $0 <= Config.maxAXValueFallbackCharacterCount } ?? true
        if canFallbackToAXValue,
           let valueText = Self.copyStringAttribute(kAXValueAttribute, from: element) {
            return SingleElementTextResult(
                text: valueText,
                selectedRange: selectedRange,
                usedPartialRange: false
            )
        }

        // 一部の Web 入力欄や超巨大ドキュメントで AXValue を避けた場合に AXNumberOfCharacters + AXStringForRange で補助取得する。
        if let characterCount, characterCount > 0 {
            if let selectedRange,
               let window = ContextTextExtractor.partialFetchWindow(
                   totalUTF16Length: characterCount,
                   selectedUTF16Range: selectedRange,
                   maxPrecedingLength: maxPrecedingLength
               ),
               let partialText = Self.copyStringForRange(window.fetchRange, from: element) {
                return SingleElementTextResult(
                    text: partialText,
                    selectedRange: window.relativeSelectedRange,
                    usedPartialRange: true
                )
            }

            let tailBudget = ContextTextExtractor.utf16FetchBudget(forCharacterLimit: maxPrecedingLength)
            let fetchStart = max(0, characterCount - tailBudget)
            let tailRange = UTF16Range(location: fetchStart, length: characterCount - fetchStart)
            if let tailText = Self.copyStringForRange(tailRange, from: element) {
                return SingleElementTextResult(
                    text: tailText,
                    selectedRange: nil,
                    usedPartialRange: true
                )
            }
        }

        return nil
    }

    // MARK: - Chromium 向け AXManualAccessibility 管理

    private func ensureManualAccessibilityIfNeeded(pid: pid_t, bundleIdentifier: String?) -> Bool {
        guard ContextAssembler.isChromiumBundleIdentifier(bundleIdentifier) else {
            return false
        }
        if isManualAccessibilityApplied(pid: pid) {
            return true
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Config.axMessagingTimeoutSeconds)
        let status = AXUIElementSetAttributeValue(
            appElement,
            Config.manualAccessibilityAttribute as CFString,
            kCFBooleanTrue
        )
        if status == .success {
            markManualAccessibilityApplied(pid: pid)
            return true
        }
        return false
    }

    private func isManualAccessibilityApplied(pid: pid_t?) -> Bool {
        guard let pid else {
            return false
        }
        stateLock.lock()
        defer { stateLock.unlock() }
        return manualAccessibilityAppliedPIDs.contains(pid)
    }

    private func markManualAccessibilityApplied(pid: pid_t) {
        stateLock.lock()
        manualAccessibilityAppliedPIDs.insert(pid)
        stateLock.unlock()
    }

    private func removeAppliedPID(_ pid: pid_t) {
        stateLock.lock()
        manualAccessibilityAppliedPIDs.remove(pid)
        stateLock.unlock()
    }

    private func tryBeginInFlightCollection() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if isCollectionInFlight {
            return false
        }
        isCollectionInFlight = true
        return true
    }

    private func endInFlightCollection() {
        stateLock.lock()
        isCollectionInFlight = false
        stateLock.unlock()
    }

    private func elapsedMilliseconds(since startTime: CFAbsoluteTime) -> Double {
        max(0, (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0)
    }

    // MARK: - 安全な AX 属性読み取りヘルパー（強制アンラップ不使用）

    private static func copyElementAttribute(
        _ attribute: String,
        from element: AXUIElement
    ) -> AXUIElement? {
        var rawValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue)
        guard status == .success,
              let value = rawValue,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func copyStringAttribute(
        _ attribute: String,
        from element: AXUIElement
    ) -> String? {
        var rawValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue)
        guard status == .success else {
            return nil
        }
        return rawValue as? String
    }

    private static func copyIntAttribute(
        _ attribute: String,
        from element: AXUIElement
    ) -> Int? {
        var rawValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue)
        guard status == .success, let number = rawValue as? NSNumber else {
            return nil
        }
        return number.intValue
    }

    private static func copySelectedUTF16Range(from element: AXUIElement) -> UTF16Range? {
        var rawValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rawValue
        )
        guard status == .success,
              let value = rawValue,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeBitCast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cfRange else {
            return nil
        }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axValue, .cfRange, &range) else {
            return nil
        }
        return UTF16Range(location: range.location, length: range.length)
    }

    private static func copyStringForRange(
        _ range: UTF16Range,
        from element: AXUIElement
    ) -> String? {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let axRange = AXValueCreate(.cfRange, &cfRange) else {
            return nil
        }
        var rawValue: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            axRange,
            &rawValue
        )
        guard status == .success else {
            return nil
        }
        return rawValue as? String
    }
}
