import AppKit
import Combine
import Foundation
import SumiFujiStorage
import UniformTypeIdentifiers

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

/// `SumiFuji` 本体プロセスから取得した Accessibility 権限状態。
enum MainAppAccessibilityStatus: Equatable {
    case checking
    case trusted
    case notTrusted
    case imeNotRunning
}

/// 確認シート表示用の他 IME 辞書インポートプレビュー状態。
struct UserDictionaryImportPreview: Identifiable, Equatable {
    let id: UUID
    let plan: UserDictionaryImportPlan
}

/// 設定アプリ（`SumiFujiSettings`）の状態管理・永続ファイル操作・IME 通知連携を担う ViewModel。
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

    // ユーザー辞書インポート状態（reloadAllFromDisk からはリセットしない）
    @Published var isAnalyzingImportFile: Bool = false
    @Published var activeImportPreview: UserDictionaryImportPreview?
    @Published var isExecutingImport: Bool = false
    @Published var importSheetErrorMessage: String?

    // 入力方式・キー操作設定
    @Published var inputMode: InputMode = .romaji
    @Published var inputModeErrorMessage: String?
    @Published var numberWidthMode: NumberWidthMode = .halfWidth
    @Published var numberWidthModeErrorMessage: String?

    // ローマ字カスタム設定・状態
    @Published var romajiCustomEnabled: Bool = true
    @Published var romajiCustomEntries: [RomajiCustomEntry] = []
    @Published var romajiCustomInvalidLineCount: Int = 0
    @Published var romajiCustomDuplicateCount: Int = 0
    @Published var romajiCustomTruncatedByLimit: Bool = false
    @Published var romajiCustomExceededFileSizeLimit: Bool = false
    @Published var romajiCustomDidFailUTF8Decode: Bool = false
    @Published var romajiCustomInputText: String = ""
    @Published var romajiCustomOutputText: String = ""
    @Published var romajiCustomCommentText: String = ""
    @Published var romajiCustomFormErrorMessage: String?
    @Published var romajiCustomStatusNoticeMessage: String?

    // ユーザー辞書ショートカット設定
    @Published var userDictionaryShortcut: UserDictionaryShortcutSetting = .defaultShortcut
    @Published var shortcutValidationError: String?
    @Published var shortcutCancelRecordingID: UInt64 = 0

    // 文脈・プライバシー設定状態
    @Published var accessibilityContextEnabled: Bool = true
    @Published var didFallbackFromCorruptSettings: Bool = false
    @Published var mainAppAccessibilityStatus: MainAppAccessibilityStatus = .checking

    private let paths: SumiFujiPaths
    private let settingsStore: SettingsStore
    private let userDictionaryStore: UserDictionaryStore
    private let romajiCustomStore: RomajiCustomStore
    private var accessibilityResponseObserver: NSObjectProtocol?
    private var statusRequestGeneration: UInt64 = 0
    private var importAnalysisGeneration: UInt64 = 0
    private var isUpdatingToggleFromReload = false

    init(paths: SumiFujiPaths = .default) {
        self.paths = paths
        self.settingsStore = SettingsStore(paths: paths)
        self.userDictionaryStore = UserDictionaryStore(paths: paths)
        self.romajiCustomStore = RomajiCustomStore(paths: paths)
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

    /// ディスクから `user_dictionary.tsv`・`romaji_custom.tsv`・`settings.json` を最新状態へ再読み込みする。
    /// `romaji_custom.tsv` は未作成でも自動生成しない。
    func reloadAllFromDisk() {
        let dictResult = userDictionaryStore.forceReload()
        applyDictionaryLoadResult(dictResult)

        let romajiResult = romajiCustomStore.forceReload()
        applyRomajiCustomLoadResult(romajiResult)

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

    /// 周囲文脈読み込みトグルが操作可能か（`SumiFuji` 本体のアクセシビリティ権限が許可済みのときのみ有効）。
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
    /// かな入力へ切り替えても `romajiCustomEnabled` や `romaji_custom.tsv` の保存値は上書き・削除しない。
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

    /// 日本語入力時の数字（`0-9`）の入力幅（半角 / 全角）を自動保存し、IME へ即時反映を通知する。
    func setNumberWidthMode(_ mode: NumberWidthMode) {
        guard !isUpdatingToggleFromReload, mode != numberWidthMode else {
            return
        }
        numberWidthModeErrorMessage = nil
        numberWidthMode = mode

        var updated = settingsStore.currentSettings()
        updated.numberWidthMode = mode

        do {
            try settingsStore.save(updated)
            didFallbackFromCorruptSettings = false
            postSettingsDidChange()
        } catch {
            numberWidthModeErrorMessage = "数字の入力幅の保存に失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - ローマ字カスタム操作

    /// ローマ字カスタム設定が現在操作可能か（ローマ字入力選択時のみ有効）。
    var isRomajiCustomInteractive: Bool {
        inputMode == .romaji
    }

    /// ローマ字カスタム追加フォームにクリア対象があるか。
    var canClearRomajiCustomAddForm: Bool {
        !romajiCustomInputText.isEmpty
            || !romajiCustomOutputText.isEmpty
            || !romajiCustomCommentText.isEmpty
    }

    /// ローマ字カスタム追加フォームの入力欄・ステータス表示を初期状態へ戻す。
    func clearRomajiCustomAddForm() {
        romajiCustomInputText = ""
        romajiCustomOutputText = ""
        romajiCustomCommentText = ""
        romajiCustomFormErrorMessage = nil
        romajiCustomStatusNoticeMessage = nil
    }

    /// ローマ字カスタムの有効／無効を自動保存し、IME へ即時反映を通知する。
    /// かな入力選択中は既存保存値を上書きしない。
    func setRomajiCustomEnabled(_ enabled: Bool) {
        guard !isUpdatingToggleFromReload, isRomajiCustomInteractive else {
            return
        }
        romajiCustomFormErrorMessage = nil
        romajiCustomEnabled = enabled

        var updated = settingsStore.currentSettings()
        updated.romajiCustomEnabled = enabled

        do {
            try settingsStore.save(updated)
            didFallbackFromCorruptSettings = false
            postSettingsDidChange()
        } catch {
            romajiCustomFormErrorMessage = "ローマ字カスタム設定の保存に失敗しました: \(error.localizedDescription)"
        }
    }

    /// ディスクから `romaji_custom.tsv` を再読み込みする（未作成時は生成しない）。
    func reloadRomajiCustomFromDisk() {
        guard isRomajiCustomInteractive else {
            return
        }
        romajiCustomFormErrorMessage = nil
        let result = romajiCustomStore.forceReload()
        applyRomajiCustomLoadResult(result)
        romajiCustomStatusNoticeMessage = "ローマ字カスタムを再読み込みしました。"
    }

    /// フォーム入力を検証し、ローマ字カスタムへ 1 エントリを追加保存して IME へ通知する。
    func addRomajiCustomEntry() {
        guard isRomajiCustomInteractive else {
            return
        }
        romajiCustomFormErrorMessage = nil
        romajiCustomStatusNoticeMessage = nil

        let trimmedComment = romajiCustomCommentText.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            _ = try romajiCustomStore.addEntry(
                input: romajiCustomInputText,
                output: romajiCustomOutputText,
                comment: trimmedComment
            )
            applyRomajiCustomLoadResult(romajiCustomStore.currentLoadResult())
            romajiCustomInputText = ""
            romajiCustomOutputText = ""
            romajiCustomCommentText = ""
            romajiCustomStatusNoticeMessage = "ローマ字ルールを追加しました。"
            postRomajiCustomDidChange()
        } catch let validationError as RomajiCustomValidationError {
            romajiCustomFormErrorMessage = validationError.errorDescription
        } catch {
            romajiCustomFormErrorMessage = "保存に失敗しました: \(error.localizedDescription)"
        }
    }

    /// 指定のローマ字カスタムエントリを削除保存し、IME へ即時反映を通知する。
    func deleteRomajiCustomEntry(_ entry: RomajiCustomEntry) {
        guard isRomajiCustomInteractive else {
            return
        }
        romajiCustomFormErrorMessage = nil
        romajiCustomStatusNoticeMessage = nil

        do {
            let removed = try romajiCustomStore.removeEntry(input: entry.input)
            applyRomajiCustomLoadResult(romajiCustomStore.currentLoadResult())
            if removed {
                romajiCustomStatusNoticeMessage = "ローマ字ルールを削除しました。"
                postRomajiCustomDidChange()
            }
        } catch let validationError as RomajiCustomValidationError {
            romajiCustomFormErrorMessage = validationError.errorDescription
        } catch {
            romajiCustomFormErrorMessage = "削除に失敗しました: \(error.localizedDescription)"
        }
    }

    /// 登録済みのすべてのローマ字カスタムエントリを `#` コメント行を保持したままクリアし、IME へ通知する。
    func clearAllRomajiCustomEntries() {
        guard isRomajiCustomInteractive else {
            return
        }
        romajiCustomFormErrorMessage = nil
        romajiCustomStatusNoticeMessage = nil

        do {
            let removedCount = try romajiCustomStore.clearAllEntries()
            applyRomajiCustomLoadResult(romajiCustomStore.currentLoadResult())
            if removedCount > 0 {
                romajiCustomStatusNoticeMessage = "ローマ字ルールをすべてクリアしました（\(removedCount) 件）。"
                postRomajiCustomDidChange()
            }
        } catch let validationError as RomajiCustomValidationError {
            romajiCustomFormErrorMessage = validationError.errorDescription
        } catch {
            romajiCustomFormErrorMessage = "クリアに失敗しました: \(error.localizedDescription)"
        }
    }

    /// `romaji_custom.tsv`（未作成時はテンプレート生成）を既定エディタで開く。
    func openRomajiCustomFile() {
        guard isRomajiCustomInteractive else {
            return
        }
        romajiCustomFormErrorMessage = nil
        do {
            let fileURL = try romajiCustomStore.ensureTemplateFileExistsIfNeeded()
            applyRomajiCustomLoadResult(romajiCustomStore.currentLoadResult())
            NSWorkspace.shared.open(fileURL)
        } catch {
            romajiCustomFormErrorMessage = "ローマ字カスタムファイルを開けませんでした: \(error.localizedDescription)"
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

    // MARK: - 他 IME 辞書インポート

    /// 他 IME 辞書ファイル（`.txt` / `.tsv` / `.plist`）を選択する `NSOpenPanel` を開く。
    func presentImportFilePicker() {
        guard !isAnalyzingImportFile, !isExecutingImport else {
            return
        }
        formErrorMessage = nil
        statusNoticeMessage = nil
        importSheetErrorMessage = nil

        let panel = NSOpenPanel()
        var contentTypes: [UTType] = [.plainText, .tabSeparatedText, .propertyList]
        if let tsvType = UTType(filenameExtension: "tsv"), !contentTypes.contains(tsvType) {
            contentTypes.append(tsvType)
        }
        panel.allowedContentTypes = contentTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        panel.title = "ユーザー辞書をインポート"
        panel.prompt = "選択"
        panel.message = "読み込む辞書ファイル（.txt / .tsv / .plist）を選択してください。元のファイルは変更されません。"

        let handleSelection: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let selectedURL = panel.url else {
                return
            }
            self.analyzeImportFile(at: selectedURL)
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleSelection)
        } else {
            panel.begin(completionHandler: handleSelection)
        }
    }

    /// 選択された辞書ファイルをバックグラウンドスレッドで読み取り専用解析し、プレビュー確認シートを表示する。
    func analyzeImportFile(at sourceURL: URL) {
        importAnalysisGeneration &+= 1
        let expectedGeneration = importAnalysisGeneration
        let existingDictionaryURL = paths.userDictionaryFileURL

        isAnalyzingImportFile = true
        formErrorMessage = nil
        statusNoticeMessage = nil
        importSheetErrorMessage = nil

        Task.detached(priority: .userInitiated) {
            let analysisResult: Result<UserDictionaryImportPlan, Error>
            do {
                let plan = try UserDictionaryImporter.analyzeFile(
                    at: sourceURL,
                    existingDictionaryURL: existingDictionaryURL
                )
                analysisResult = .success(plan)
            } catch {
                analysisResult = .failure(error)
            }

            await MainActor.run { [weak self] in
                guard let self, self.importAnalysisGeneration == expectedGeneration else {
                    return
                }
                self.isAnalyzingImportFile = false
                switch analysisResult {
                case .success(let plan):
                    self.activeImportPreview = UserDictionaryImportPreview(
                        id: UUID(),
                        plan: plan
                    )
                case .failure(let error):
                    if let localized = error as? LocalizedError,
                       let description = localized.errorDescription {
                        self.formErrorMessage = description
                    } else {
                        self.formErrorMessage = "辞書ファイルの解析に失敗しました: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    /// 表示中のインポート確認シートをキャンセルして閉じる。
    func cancelImportPreview() {
        guard !isExecutingImport else {
            return
        }
        activeImportPreview = nil
        importSheetErrorMessage = nil
    }

    /// 確認シートで承認されたエントリを最新ディスク状態へ再照合して 1 回の atomic 書き込みで追記し、
    /// IME 本体へ即時反映通知を送信する。
    func confirmActiveImport() {
        guard let preview = activeImportPreview,
              preview.plan.canImport,
              !isExecutingImport else {
            return
        }

        let plan = preview.plan
        let store = userDictionaryStore
        isExecutingImport = true
        importSheetErrorMessage = nil

        Task.detached(priority: .userInitiated) {
            let appendResult: Result<UserDictionaryBatchAppendResult, Error>
            do {
                let result = try store.appendEntries(plan.entriesToAdd)
                appendResult = .success(result)
            } catch {
                appendResult = .failure(error)
            }

            await MainActor.run { [weak self] in
                guard let self else {
                    return
                }
                self.isExecutingImport = false

                switch appendResult {
                case .success(let batchResult):
                    self.activeImportPreview = nil
                    self.importSheetErrorMessage = nil
                    self.applyDictionaryLoadResult(self.userDictionaryStore.currentLoadResult())

                    let totalDuplicateCount = plan.duplicateCount + batchResult.skippedDuplicateCount
                    let totalTruncatedCount = plan.truncatedByLimitCount + batchResult.truncatedByLimitCount

                    if batchResult.addedCount > 0 {
                        self.postUserDictionaryDidChange()
                        self.statusNoticeMessage = Self.formatImportCompletionNotice(
                            fileName: plan.sourceFileName,
                            addedCount: batchResult.addedCount,
                            duplicateCount: totalDuplicateCount,
                            invalidCount: plan.invalidCount,
                            truncatedCount: totalTruncatedCount
                        )
                    } else {
                        self.statusNoticeMessage = "取り込める新規エントリはありませんでした（最新状態の辞書と重複または上限到達）。"
                    }

                case .failure(let error):
                    if let localized = error as? LocalizedError,
                       let description = localized.errorDescription {
                        self.importSheetErrorMessage = description
                    } else {
                        self.importSheetErrorMessage = "インポートの保存に失敗しました: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private static func formatImportCompletionNotice(
        fileName: String,
        addedCount: Int,
        duplicateCount: Int,
        invalidCount: Int,
        truncatedCount: Int
    ) -> String {
        var skippedParts: [String] = []
        if duplicateCount > 0 {
            skippedParts.append("重複 \(duplicateCount) 件")
        }
        if invalidCount > 0 {
            skippedParts.append("対象外 \(invalidCount) 件")
        }
        if truncatedCount > 0 {
            skippedParts.append("上限超過 \(truncatedCount) 件")
        }

        if skippedParts.isEmpty {
            return "「\(fileName)」から \(addedCount) 件をインポートしました。"
        }
        return "「\(fileName)」から \(addedCount) 件をインポートしました（\(skippedParts.joined(separator: "・"))をスキップ）。"
    }

    /// 設定フォルダ（`~/Library/Application Support/SumiFuji/`）を Finder で開く。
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

    /// `SumiFuji` 本体プロセスへ現在の `AXIsProcessTrusted()` 状態を問い合わせる。
    /// 設定アプリ自身の権限ではなく、必ず `SumiFuji` 本体側の状態を表示する。
    func refreshMainAppAccessibilityStatus() {
        statusRequestGeneration &+= 1
        let expectedGeneration = statusRequestGeneration
        mainAppAccessibilityStatus = .checking

        let isMainAppRunning = NSRunningApplication
            .runningApplications(withBundleIdentifier: SumiFujiIPCConstants.mainAppBundleIdentifier)
            .contains { !$0.isTerminated }

        guard isMainAppRunning else {
            mainAppAccessibilityStatus = .imeNotRunning
            return
        }

        DistributedNotificationCenter.default().postNotificationName(
            SumiFujiIPCConstants.accessibilityStatusRequestNotification,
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

    private func applyRomajiCustomLoadResult(_ result: RomajiCustomLoadResult) {
        romajiCustomEntries = result.entries
        romajiCustomInvalidLineCount = result.parseResult.invalidLineCount
        romajiCustomDuplicateCount = result.parseResult.duplicateCount
        romajiCustomTruncatedByLimit = result.parseResult.truncatedByLimit
        romajiCustomExceededFileSizeLimit = result.exceededFileSizeLimit
        romajiCustomDidFailUTF8Decode = result.didFailToDecodeUTF8
    }

    private func applySettingsLoadResult(_ result: SettingsLoadResult) {
        isUpdatingToggleFromReload = true
        accessibilityContextEnabled = result.settings.accessibilityContextEnabled
        inputMode = result.settings.inputMode
        numberWidthMode = result.settings.numberWidthMode
        romajiCustomEnabled = result.settings.romajiCustomEnabled
        userDictionaryShortcut = result.settings.userDictionaryShortcut
        didFallbackFromCorruptSettings = result.didFallbackFromCorruptJSON
        isUpdatingToggleFromReload = false
    }

    private func registerAccessibilityStatusObserver() {
        guard accessibilityResponseObserver == nil else {
            return
        }
        accessibilityResponseObserver = DistributedNotificationCenter.default().addObserver(
            forName: SumiFujiIPCConstants.accessibilityStatusResponseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let trusted = notification.userInfo?[SumiFujiIPCConstants.accessibilityTrustedUserInfoKey] as? Bool else {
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
            SumiFujiIPCConstants.userDictionaryDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func postRomajiCustomDidChange() {
        DistributedNotificationCenter.default().postNotificationName(
            SumiFujiIPCConstants.romajiCustomDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func postSettingsDidChange() {
        DistributedNotificationCenter.default().postNotificationName(
            SumiFujiIPCConstants.settingsDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
