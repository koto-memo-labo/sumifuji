import AppKit
import Combine
import Foundation
import KotoTypeStorage

/// 設定アプリの左サイドバーカテゴリ定義。
enum SettingsCategory: String, CaseIterable, Identifiable {
    case userDictionary
    case inputAndKeyOperations
    case contextAndPrivacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userDictionary:
            return "ユーザー辞書"
        case .inputAndKeyOperations:
            return "入力・キー操作"
        case .contextAndPrivacy:
            return "文脈・プライバシー"
        }
    }

    var symbolName: String {
        switch self {
        case .userDictionary:
            return "character.book.closed"
        case .inputAndKeyOperations:
            return "keyboard"
        case .contextAndPrivacy:
            return "hand.raised"
        }
    }
}

/// `KotoType` 本体プロセスから取得した Accessibility 権限状態。
enum MainAppAccessibilityStatus: Equatable {
    case checking
    case trusted
    case notTrusted
    case imeNotRunning
}

/// 設定アプリ（`KotoTypeSettings`）の状態管理・永続ファイル操作・IME 通知連携を担う ViewModel。
@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var selectedCategory: SettingsCategory = .userDictionary

    // ユーザー辞書状態
    @Published var entries: [UserDictionaryEntry] = []
    @Published var searchQuery: String = ""
    @Published var invalidLineCount: Int = 0
    @Published var duplicateCount: Int = 0
    @Published var truncatedByLimit: Bool = false
    @Published var exceededFileSizeLimit: Bool = false

    // ユーザー辞書追加フォーム
    @Published var readingInput: String = ""
    @Published var wordInput: String = ""
    @Published var selectedPartOfSpeech: UserDictionaryPartOfSpeech = .defaultValue
    @Published var commentInput: String = ""
    @Published var formErrorMessage: String?
    @Published var statusNoticeMessage: String?
    @Published var readingFocusRequestID: UInt64 = 0

    // 入力方式・キー操作設定
    @Published var inputMode: InputMode = .romaji
    @Published var inputModeErrorMessage: String?

    // ユーザー辞書ショートカット設定
    @Published var userDictionaryShortcut: UserDictionaryShortcutSetting = .defaultShortcut
    @Published var shortcutValidationError: String?
    @Published var shortcutCancelRecordingID: UInt64 = 0

    // 文脈・プライバシー設定状態
    @Published var accessibilityContextEnabled: Bool = true
    @Published var didFallbackFromCorruptSettings: Bool = false
    @Published var mainAppAccessibilityStatus: MainAppAccessibilityStatus = .checking

    private let paths: KotoTypePaths
    private let settingsStore: SettingsStore
    private let userDictionaryStore: UserDictionaryStore
    private var accessibilityResponseObserver: NSObjectProtocol?
    private var statusRequestGeneration: UInt64 = 0
    private var isUpdatingToggleFromReload = false

    init(paths: KotoTypePaths = .default) {
        self.paths = paths
        self.settingsStore = SettingsStore(paths: paths)
        self.userDictionaryStore = UserDictionaryStore(paths: paths)
    }

    deinit {
        if let observer = accessibilityResponseObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    /// 検索キーワードで絞り込んだ登録エントリ一覧。
    var filteredEntries: [UserDictionaryEntry] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return entries
        }
        let lowerQuery = trimmed.lowercased()
        let katakanaQuery = UserDictionaryEntry.toFullWidthKatakana(trimmed)
        let hiraganaQuery = UserDictionaryEntry.toHiragana(trimmed)

        return entries.filter { entry in
            entry.reading.localizedCaseInsensitiveContains(trimmed)
                || entry.katakanaReading.contains(katakanaQuery)
                || entry.hiraganaReading.contains(hiraganaQuery)
                || entry.word.lowercased().contains(lowerQuery)
                || entry.partOfSpeech.displayName.contains(trimmed)
                || entry.comment.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// 初回起動時の初期化（未作成時テンプレート生成・読込・権限状態問い合わせ）。
    func initializeOnLaunch() {
        do {
            _ = try userDictionaryStore.ensureTemplateFileExistsIfNeeded()
        } catch {
            statusNoticeMessage = "ユーザー辞書ファイルの初期化に失敗しました: \(error.localizedDescription)"
        }

        registerAccessibilityStatusObserver()
        reloadAllFromDisk()
        refreshMainAppAccessibilityStatus()
    }

    /// ディスクから `user_dictionary.tsv` と `settings.json` を最新状態へ再読み込みする。
    func reloadAllFromDisk() {
        let dictResult = userDictionaryStore.forceReload()
        applyDictionaryLoadResult(dictResult)

        let settingsResult = settingsStore.forceReload()
        applySettingsLoadResult(settingsResult)
    }

    /// フォーム入力を検証し、ユーザー辞書へ 1 エントリを追加保存して IME へ通知する。
    func addEntry() {
        formErrorMessage = nil
        statusNoticeMessage = nil

        let trimmedReading = readingInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedComment = commentInput.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            _ = try userDictionaryStore.addEntry(
                reading: trimmedReading,
                word: wordInput,
                partOfSpeech: selectedPartOfSpeech,
                comment: trimmedComment
            )
            applyDictionaryLoadResult(userDictionaryStore.currentLoadResult())
            readingInput = ""
            wordInput = ""
            commentInput = ""
            statusNoticeMessage = "単語を追加しました。"
            postUserDictionaryDidChange()
        } catch let validationError as UserDictionaryValidationError {
            formErrorMessage = validationError.errorDescription
        } catch {
            formErrorMessage = "保存に失敗しました: \(error.localizedDescription)"
        }
    }

    /// 指定エントリを削除保存し、IME へ即時反映を通知する。
    func deleteEntry(_ entry: UserDictionaryEntry) {
        formErrorMessage = nil
        statusNoticeMessage = nil

        do {
            let removed = try userDictionaryStore.removeEntry(key: entry.identityKey)
            applyDictionaryLoadResult(userDictionaryStore.currentLoadResult())
            if removed {
                statusNoticeMessage = "単語を削除しました。"
                postUserDictionaryDidChange()
            }
        } catch let validationError as UserDictionaryValidationError {
            formErrorMessage = validationError.errorDescription
        } catch {
            formErrorMessage = "削除に失敗しました: \(error.localizedDescription)"
        }
    }

    /// 周囲文脈読み込みトグルが操作可能か（`KotoType` 本体のアクセシビリティ権限が許可済みのときのみ有効）。
    var canToggleAccessibilityContext: Bool {
        mainAppAccessibilityStatus == .trusted
    }

    /// 「単語を追加」フォームにクリア対象（入力値・既定以外の品詞）が存在するか。
    var canClearAddForm: Bool {
        !readingInput.isEmpty
            || !wordInput.isEmpty
            || !commentInput.isEmpty
            || selectedPartOfSpeech != .defaultValue
    }

    /// 「単語を追加」フォームの入力欄・品詞・ステータス表示を初期状態へ戻す。
    func clearAddForm() {
        readingInput = ""
        wordInput = ""
        commentInput = ""
        selectedPartOfSpeech = .defaultValue
        formErrorMessage = nil
        statusNoticeMessage = nil
    }

    /// ローカル IPC 経由で受け取った起動／再前面化インテントを適用する。
    /// 通常起動（インテントなし）時は呼ばれないため、既存の入力内容やタブ選択は維持される。
    func applyLaunchIntent(_ intent: SettingsLaunchIntent) {
        guard !intent.isEmpty else {
            return
        }

        shortcutCancelRecordingID &+= 1
        shortcutValidationError = nil

        if let targetCategory = intent.targetCategory {
            switch targetCategory {
            case .userDictionary:
                selectedCategory = .userDictionary
            case .contextAndPrivacy:
                selectedCategory = .contextAndPrivacy
            }
        }

        if intent.targetCategory == .userDictionary {
            let sanitizedWord = UserDictionaryPrefillSanitizer.sanitize(intent.prefillWord)
            wordInput = sanitizedWord ?? ""
            readingInput = ""
            formErrorMessage = nil
            statusNoticeMessage = nil
        }

        if intent.focusReadingField {
            readingFocusRequestID &+= 1
        }
    }

    /// 入力方式（ローマ字入力 / かな入力）を自動保存し、IME へ即時反映を通知する。
    func setInputMode(_ mode: InputMode) {
        guard !isUpdatingToggleFromReload, mode != inputMode else {
            return
        }
        inputModeErrorMessage = nil
        inputMode = mode

        var updated = settingsStore.currentSettings()
        updated.inputMode = mode

        do {
            try settingsStore.save(updated)
            didFallbackFromCorruptSettings = false
            postSettingsDidChange()
        } catch {
            inputModeErrorMessage = "入力方式の保存に失敗しました: \(error.localizedDescription)"
        }
    }

    /// ユーザー辞書ショートカットの有効／無効を自動保存し、IME へ即時反映を通知する。
    func setUserDictionaryShortcutEnabled(_ enabled: Bool) {
        guard !isUpdatingToggleFromReload else {
            return
        }
        shortcutValidationError = nil
        var updatedShortcut = userDictionaryShortcut
        updatedShortcut.enabled = enabled
        saveUserDictionaryShortcut(updatedShortcut)
    }

    /// 新しいキーバインドを検証し、安全な場合のみ自動保存して IME へ即時反映を通知する。
    func updateUserDictionaryShortcut(key: String, modifiers: [ShortcutModifierKey]) {
        switch UserDictionaryShortcutSetting.validate(
            key: key,
            modifiers: modifiers,
            enabled: userDictionaryShortcut.enabled
        ) {
        case .success(let validated):
            shortcutValidationError = nil
            saveUserDictionaryShortcut(validated)
        case .failure(let error):
            shortcutValidationError = error.errorDescription
        }
    }

    /// 特殊キー等の非対応キー押下時にバリデーションエラーを表示する（現在の設定は変更しない）。
    func reportInvalidShortcutKey() {
        shortcutValidationError = ShortcutValidationError.invalidKey.errorDescription
    }

    /// ユーザー辞書ショートカットを既定値（有効・`Ctrl+Shift+D`）へ戻して保存する。
    func resetUserDictionaryShortcutToDefault() {
        shortcutValidationError = nil
        saveUserDictionaryShortcut(.defaultShortcut)
    }

    private func saveUserDictionaryShortcut(_ shortcut: UserDictionaryShortcutSetting) {
        userDictionaryShortcut = shortcut
        var updated = settingsStore.currentSettings()
        updated.userDictionaryShortcut = shortcut

        do {
            try settingsStore.save(updated)
            didFallbackFromCorruptSettings = false
            postSettingsDidChange()
        } catch {
            shortcutValidationError = "ショートカット設定の保存に失敗しました: \(error.localizedDescription)"
        }
    }

    /// 周囲文脈読み込み ON/OFF を即座に `settings.json` へ自動保存し、IME へ通知する。
    /// 権限未許可時は既存保存値を上書きせず操作を無視する。
    func setAccessibilityContextEnabled(_ enabled: Bool) {
        guard !isUpdatingToggleFromReload, canToggleAccessibilityContext else {
            return
        }
        accessibilityContextEnabled = enabled
        var updated = settingsStore.currentSettings()
        updated.accessibilityContextEnabled = enabled

        do {
            try settingsStore.save(updated)
            didFallbackFromCorruptSettings = false
            postSettingsDidChange()
        } catch {
            statusNoticeMessage = "設定の保存に失敗しました: \(error.localizedDescription)"
        }
    }

    /// `user_dictionary.tsv`（未作成時はテンプレート生成）を既定エディタで開く。
    func openUserDictionaryFile() {
        formErrorMessage = nil
        do {
            let fileURL = try userDictionaryStore.ensureTemplateFileExistsIfNeeded()
            NSWorkspace.shared.open(fileURL)
        } catch {
            statusNoticeMessage = "辞書ファイルを開けませんでした: \(error.localizedDescription)"
        }
    }

    /// 設定フォルダ（`~/Library/Application Support/KotoType/`）を Finder で開く。
    func openSettingsFolder() {
        do {
            try FileManager.default.createDirectory(
                at: paths.baseDirectoryURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
            NSWorkspace.shared.open(paths.baseDirectoryURL)
        } catch {
            statusNoticeMessage = "設定フォルダを開けませんでした: \(error.localizedDescription)"
        }
    }

    /// `KotoType` 本体プロセスへ現在の `AXIsProcessTrusted()` 状態を問い合わせる。
    /// 設定アプリ自身の権限ではなく、必ず `KotoType` 本体側の状態を表示する。
    func refreshMainAppAccessibilityStatus() {
        statusRequestGeneration &+= 1
        let expectedGeneration = statusRequestGeneration
        mainAppAccessibilityStatus = .checking

        let isMainAppRunning = NSRunningApplication
            .runningApplications(withBundleIdentifier: KotoTypeIPCConstants.mainAppBundleIdentifier)
            .contains { !$0.isTerminated }

        guard isMainAppRunning else {
            mainAppAccessibilityStatus = .imeNotRunning
            return
        }

        DistributedNotificationCenter.default().postNotificationName(
            KotoTypeIPCConstants.accessibilityStatusRequestNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self,
                  self.statusRequestGeneration == expectedGeneration,
                  self.mainAppAccessibilityStatus == .checking else {
                return
            }
            self.mainAppAccessibilityStatus = .imeNotRunning
        }
    }

    /// macOS システム設定の「プライバシーとセキュリティ > アクセシビリティ」を開く。
    func openAccessibilitySystemSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 内部ヘルパー

    private func applyDictionaryLoadResult(_ result: UserDictionaryLoadResult) {
        entries = result.index.entries
        invalidLineCount = result.parseResult.invalidLineCount
        duplicateCount = result.parseResult.duplicateCount
        truncatedByLimit = result.parseResult.truncatedByLimit
        exceededFileSizeLimit = result.exceededFileSizeLimit
    }

    private func applySettingsLoadResult(_ result: SettingsLoadResult) {
        isUpdatingToggleFromReload = true
        accessibilityContextEnabled = result.settings.accessibilityContextEnabled
        inputMode = result.settings.inputMode
        userDictionaryShortcut = result.settings.userDictionaryShortcut
        didFallbackFromCorruptSettings = result.didFallbackFromCorruptJSON
        isUpdatingToggleFromReload = false
    }

    private func registerAccessibilityStatusObserver() {
        guard accessibilityResponseObserver == nil else {
            return
        }
        accessibilityResponseObserver = DistributedNotificationCenter.default().addObserver(
            forName: KotoTypeIPCConstants.accessibilityStatusResponseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let trusted = notification.userInfo?[KotoTypeIPCConstants.accessibilityTrustedUserInfoKey] as? Bool else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.statusRequestGeneration &+= 1
                self.mainAppAccessibilityStatus = trusted ? .trusted : .notTrusted
            }
        }
    }

    private func postUserDictionaryDidChange() {
        DistributedNotificationCenter.default().postNotificationName(
            KotoTypeIPCConstants.userDictionaryDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func postSettingsDidChange() {
        DistributedNotificationCenter.default().postNotificationName(
            KotoTypeIPCConstants.settingsDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
