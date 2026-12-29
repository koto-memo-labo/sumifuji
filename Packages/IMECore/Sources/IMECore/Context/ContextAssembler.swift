import Foundation

/// Accessibility 要素から取得したロール・サブロール情報。
public struct AXElementRoleInfo: Equatable, Hashable, Sendable {
    public let role: String?
    public let subrole: String?

    public init(role: String?, subrole: String?) {
        self.role = role
        self.subrole = subrole
    }
}

/// Accessibility API からのテキスト取得ステータス。
public enum ContextTextFetchStatus: String, Equatable, Hashable, Sendable {
    /// Accessibility 要素から非空テキストを取得できた。
    case extracted
    /// Accessibility 要素の取得には成功したが入力欄が空だった。
    case emptyField
    /// Canvas・未対応アプリ・AX エラー等によりテキストを取得できなかった。
    case unavailable
    /// Accessibility 権限が未許可（`AXIsProcessTrusted() == false`）。
    case permissionDenied
    /// タイムアウトまたは実行中スキップにより打ち切った。
    case timedOut
    /// 設定（`settings.json`）で周囲文脈読み込みが OFF にされている。
    case disabledBySetting
    /// 機密入力欄（`IsSecureEventInputEnabled()` または `AXSecureTextField`）のためスキップした。
    case secureSkipped
}

/// Accessibility API から得たテキスト観測結果。
public enum AXTextObservation: Equatable, Sendable {
    /// テキストと UTF-16 選択範囲（未取得時は `nil`）を取得した。
    case text(String, selectedUTF16Range: UTF16Range?)
    /// テキスト取得不可（Canvas / 未対応要素 / AX エラー等）。
    case unavailable
    /// Accessibility 権限が未許可。
    case permissionDenied
    /// タイムアウトで打ち切り。
    case timedOut
}

/// Accessibility 層から `ContextAssembler` へ渡す生の観測スナップショット（メモリ上のみ）。
public struct ContextObservation: Equatable, Sendable {
    public let appName: String?
    public let bundleIdentifier: String?
    public let isAccessibilityTrusted: Bool
    /// 設定（`settings.json`）で周囲文脈読み込みが有効になっているか。
    public let isAccessibilityContextEnabled: Bool
    public let isSecureEventInputEnabled: Bool
    /// フォーカス要素自身および直近親要素（最大2階層）のロール情報。
    public let inspectedElementRoles: [AXElementRoleInfo]
    public let rawWindowTitle: String?
    public let textObservation: AXTextObservation
    /// 現在変換中の未確定文字列（AX テキスト末尾／先頭への混入を剥離するために使用）。
    public let markedText: String?
    public let manualAccessibilityApplied: Bool
    public let usedPartialRangeFetch: Bool
    public let elapsedMilliseconds: Double

    public init(
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        isAccessibilityTrusted: Bool = false,
        isAccessibilityContextEnabled: Bool = true,
        isSecureEventInputEnabled: Bool = false,
        inspectedElementRoles: [AXElementRoleInfo] = [],
        rawWindowTitle: String? = nil,
        textObservation: AXTextObservation = .unavailable,
        markedText: String? = nil,
        manualAccessibilityApplied: Bool = false,
        usedPartialRangeFetch: Bool = false,
        elapsedMilliseconds: Double = 0
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isAccessibilityContextEnabled = isAccessibilityContextEnabled
        self.isSecureEventInputEnabled = isSecureEventInputEnabled
        self.inspectedElementRoles = inspectedElementRoles
        self.rawWindowTitle = rawWindowTitle
        self.textObservation = textObservation
        self.markedText = markedText
        self.manualAccessibilityApplied = manualAccessibilityApplied
        self.usedPartialRangeFetch = usedPartialRangeFetch
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// 実機検証および計測用の安全なメトリクス構造体。
/// プライバシー保護のため、ウィンドウタイトルおよびテキスト本文の文字列自体は型レベルで一切保持しない。
public struct ContextCollectionMetrics: Equatable, Sendable {
    public let appName: String?
    public let bundleIdentifier: String?
    public let isAccessibilityTrusted: Bool
    public let isSecureField: Bool
    public let textFetchStatus: ContextTextFetchStatus
    public let isWindowTitleAvailable: Bool
    public let windowTitleLength: Int
    public let precedingTextLength: Int
    public let followingTextLength: Int
    public let usedHistoryFallback: Bool
    public let usedPartialRangeFetch: Bool
    public let manualAccessibilityApplied: Bool
    public let focusedRole: String?
    public let focusedSubrole: String?
    public let elapsedMilliseconds: Double

    public init(
        appName: String?,
        bundleIdentifier: String?,
        isAccessibilityTrusted: Bool,
        isSecureField: Bool,
        textFetchStatus: ContextTextFetchStatus,
        isWindowTitleAvailable: Bool,
        windowTitleLength: Int,
        precedingTextLength: Int,
        followingTextLength: Int,
        usedHistoryFallback: Bool,
        usedPartialRangeFetch: Bool,
        manualAccessibilityApplied: Bool,
        focusedRole: String?,
        focusedSubrole: String?,
        elapsedMilliseconds: Double
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isSecureField = isSecureField
        self.textFetchStatus = textFetchStatus
        self.isWindowTitleAvailable = isWindowTitleAvailable
        self.windowTitleLength = windowTitleLength
        self.precedingTextLength = precedingTextLength
        self.followingTextLength = followingTextLength
        self.usedHistoryFallback = usedHistoryFallback
        self.usedPartialRangeFetch = usedPartialRangeFetch
        self.manualAccessibilityApplied = manualAccessibilityApplied
        self.focusedRole = focusedRole
        self.focusedSubrole = focusedSubrole
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// 文脈合成の結果（変換エンジンへ渡す `InputContext` と本文を含まない `ContextCollectionMetrics`）。
public struct ContextAssemblyResult: Equatable, Sendable {
    public let context: InputContext
    public let metrics: ContextCollectionMetrics

    public init(context: InputContext, metrics: ContextCollectionMetrics) {
        self.context = context
        self.metrics = metrics
    }
}

/// AX 観測結果と `CommittedHistoryBuffer` を安全に合成し、`InputContext` とメトリクスを生成する純粋ロジック。
public enum ContextAssembler {
    /// macOS Accessibility API におけるパスワード入力欄のロール／サブロール名。
    public static let secureTextFieldIdentifier = "AXSecureTextField"

    private static let chromiumExactBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "org.chromium.Chromium",
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "company.thebrowser.Browser",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
    ]

    private static let chromiumBundleIDPrefixes: [String] = [
        "com.google.Chrome.app.",
        "com.google.Chrome.canary.app.",
        "com.google.Chrome.beta.app.",
        "com.google.Chrome.dev.app.",
        "com.brave.Browser.app.",
        "com.microsoft.edgemac.app.",
    ]

    /// 機密入力欄（`IsSecureEventInputEnabled()` または `AXSecureTextField`）かどうかを判定する。
    public static func isSecureField(
        isSecureEventInputEnabled: Bool,
        inspectedElementRoles: [AXElementRoleInfo]
    ) -> Bool {
        if isSecureEventInputEnabled {
            return true
        }
        return inspectedElementRoles.contains { info in
            info.role == secureTextFieldIdentifier || info.subrole == secureTextFieldIdentifier
        }
    }

    /// `AXManualAccessibility` の有効化対象となる Chromium 系アプリ（Chrome / Gemini PWA 等）かを判定する。
    public static func isChromiumBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            return false
        }
        if chromiumExactBundleIDs.contains(bundleIdentifier) {
            return true
        }
        return chromiumBundleIDPrefixes.contains { bundleIdentifier.hasPrefix($0) }
    }

    /// 優先順位ルールに従って `InputContext` と `ContextCollectionMetrics` を合成する。
    ///
    /// 優先順位:
    /// 1. 機密入力欄（`IsSecureEventInputEnabled()` または `AXSecureTextField`）→ 常に `InputContext.secure`（履歴フォールバック禁止）
    /// 2. 権限 ON かつ AX から非空テキスト取得成功 → AX の前後テキストを採用（履歴を混ぜない）
    /// 3. 権限 OFF / タイムアウト / 取得不可 / 空欄 → `CommittedHistoryBuffer` の直近確定テキストを `precedingText` へフォールバック
    public static func assemble(
        observation: ContextObservation,
        historyFallbackText: String?,
        maxPrecedingLength: Int = ContextTextExtractor.defaultMaxPrecedingLength,
        maxFollowingLength: Int = ContextTextExtractor.defaultMaxFollowingLength,
        maxWindowTitleLength: Int = ContextTextExtractor.defaultMaxWindowTitleLength
    ) -> ContextAssemblyResult {
        let primaryRole = observation.inspectedElementRoles.first

        // 優先順位 1: 機密入力欄は最優先で完全除外する。
        if isSecureField(
            isSecureEventInputEnabled: observation.isSecureEventInputEnabled,
            inspectedElementRoles: observation.inspectedElementRoles
        ) {
            let metrics = ContextCollectionMetrics(
                appName: observation.appName,
                bundleIdentifier: observation.bundleIdentifier,
                isAccessibilityTrusted: observation.isAccessibilityTrusted,
                isSecureField: true,
                textFetchStatus: .secureSkipped,
                isWindowTitleAvailable: false,
                windowTitleLength: 0,
                precedingTextLength: 0,
                followingTextLength: 0,
                usedHistoryFallback: false,
                usedPartialRangeFetch: false,
                manualAccessibilityApplied: observation.manualAccessibilityApplied,
                focusedRole: primaryRole?.role,
                focusedSubrole: primaryRole?.subrole,
                elapsedMilliseconds: observation.elapsedMilliseconds
            )
            return ContextAssemblyResult(context: .secure, metrics: metrics)
        }

        let normalizedHistory = ContextTextExtractor.trimPreceding(
            historyFallbackText,
            maxLength: maxPrecedingLength
        )

        // 優先順位 2: 設定で周囲文脈読み込みが OFF のときは AX 結果を使わず確定履歴フォールバックへ落とす。
        if !observation.isAccessibilityContextEnabled {
            let usedHistoryFallback = (normalizedHistory != nil)
            let context = InputContext(
                appName: observation.appName,
                bundleIdentifier: observation.bundleIdentifier,
                windowTitle: nil,
                precedingText: normalizedHistory,
                followingText: nil,
                isSecureField: false,
                isHistoryFallback: usedHistoryFallback
            )
            let metrics = ContextCollectionMetrics(
                appName: observation.appName,
                bundleIdentifier: observation.bundleIdentifier,
                isAccessibilityTrusted: observation.isAccessibilityTrusted,
                isSecureField: false,
                textFetchStatus: .disabledBySetting,
                isWindowTitleAvailable: false,
                windowTitleLength: 0,
                precedingTextLength: normalizedHistory?.count ?? 0,
                followingTextLength: 0,
                usedHistoryFallback: usedHistoryFallback,
                usedPartialRangeFetch: false,
                manualAccessibilityApplied: false,
                focusedRole: nil,
                focusedSubrole: nil,
                elapsedMilliseconds: observation.elapsedMilliseconds
            )
            return ContextAssemblyResult(context: context, metrics: metrics)
        }

        let windowTitle: String? = observation.isAccessibilityTrusted
            ? ContextTextExtractor.trimWindowTitle(
                observation.rawWindowTitle,
                maxLength: maxWindowTitleLength
            )
            : nil

        let textFetchStatus: ContextTextFetchStatus
        let precedingText: String?
        let followingText: String?
        let usedHistoryFallback: Bool

        if !observation.isAccessibilityTrusted {
            // 優先順位 3: 権限 OFF 時は AX にアクセスせず確定履歴へフォールバックする。
            textFetchStatus = .permissionDenied
            precedingText = normalizedHistory
            followingText = nil
            usedHistoryFallback = (normalizedHistory != nil)
        } else {
            switch observation.textObservation {
            case .permissionDenied:
                textFetchStatus = .permissionDenied
                precedingText = normalizedHistory
                followingText = nil
                usedHistoryFallback = (normalizedHistory != nil)

            case .timedOut:
                textFetchStatus = .timedOut
                precedingText = normalizedHistory
                followingText = nil
                usedHistoryFallback = (normalizedHistory != nil)

            case .unavailable:
                textFetchStatus = .unavailable
                precedingText = normalizedHistory
                followingText = nil
                usedHistoryFallback = (normalizedHistory != nil)

            case .text(let rawText, let selectedRange):
                let slice = ContextTextExtractor.extract(
                    from: rawText,
                    selectedUTF16Range: selectedRange,
                    excludingMarkedText: observation.markedText,
                    maxPrecedingLength: maxPrecedingLength,
                    maxFollowingLength: maxFollowingLength
                )
                if slice.hasAnyText {
                    // 優先順位 2: AX から前後いずれかのテキストを取得できた場合は履歴を混ぜない。
                    textFetchStatus = .extracted
                    precedingText = slice.precedingText
                    followingText = slice.followingText
                    usedHistoryFallback = false
                } else {
                    // 優先順位 4: 入力欄が空の場合は確定履歴へフォールバックする。
                    textFetchStatus = .emptyField
                    precedingText = normalizedHistory
                    followingText = nil
                    usedHistoryFallback = (normalizedHistory != nil)
                }
            }
        }

        let context = InputContext(
            appName: observation.appName,
            bundleIdentifier: observation.bundleIdentifier,
            windowTitle: windowTitle,
            precedingText: precedingText,
            followingText: followingText,
            isSecureField: false,
            isHistoryFallback: usedHistoryFallback
        )

        let metrics = ContextCollectionMetrics(
            appName: observation.appName,
            bundleIdentifier: observation.bundleIdentifier,
            isAccessibilityTrusted: observation.isAccessibilityTrusted,
            isSecureField: false,
            textFetchStatus: textFetchStatus,
            isWindowTitleAvailable: (windowTitle != nil),
            windowTitleLength: windowTitle?.count ?? 0,
            precedingTextLength: precedingText?.count ?? 0,
            followingTextLength: followingText?.count ?? 0,
            usedHistoryFallback: usedHistoryFallback,
            usedPartialRangeFetch: observation.usedPartialRangeFetch,
            manualAccessibilityApplied: observation.manualAccessibilityApplied,
            focusedRole: primaryRole?.role,
            focusedSubrole: primaryRole?.subrole,
            elapsedMilliseconds: observation.elapsedMilliseconds
        )

        return ContextAssemblyResult(context: context, metrics: metrics)
    }
}
