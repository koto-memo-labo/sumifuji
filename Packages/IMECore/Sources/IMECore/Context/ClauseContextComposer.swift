import Foundation

/// 注目文節の再変換・伸縮再分割時に、前後文節の表記とセッション基準文脈を合成する純粋ロジック。
/// - 機密入力欄（`baseContext.isSecureField == true`）では前後文節の表記を一切扱わず、
///   即座に `InputContext.secure` を返す。
/// - 履歴フォールバック時（`baseContext.isHistoryFallback == true`）は外部由来の `baseContext.followingText`
///   を完全に無視し、セッション内後続文節のみを `hasSessionFollowingContext = true` 付きで右文脈へ載せる。
public enum ClauseContextComposer {
    /// 注目文節 `focusedIndex` の再変換用 `InputContext` を合成する。
    public static func compose(
        baseContext: InputContext,
        clauses: [ConversionClause],
        focusedIndex: Int
    ) -> InputContext {
        if baseContext.isSecureField {
            return .secure
        }
        guard clauses.indices.contains(focusedIndex) else {
            return baseContext
        }

        let precedingClausesText = clauses[..<focusedIndex].map(\.surface).joined()
        let followingClausesText = clauses[(focusedIndex + 1)...].map(\.surface).joined()

        return compose(
            baseContext: baseContext,
            precedingSessionText: precedingClausesText,
            followingSessionText: followingClausesText
        )
    }

    /// 任意のセッション内前テキスト・後テキストを `baseContext` と合成する。
    /// 文節伸縮時の注目文節再変換および残余かな塊の再分割の双方で利用する。
    public static func compose(
        baseContext: InputContext,
        precedingSessionText: String,
        followingSessionText: String
    ) -> InputContext {
        if baseContext.isSecureField {
            return .secure
        }

        let mergedPreceding: String?
        if precedingSessionText.isEmpty {
            mergedPreceding = baseContext.precedingText
        } else {
            mergedPreceding = (baseContext.precedingText ?? "") + precedingSessionText
        }

        let mergedFollowing: String?
        let hasSessionFollowing: Bool
        if baseContext.isHistoryFallback {
            // 履歴フォールバック時は外部の followingText を一切採用せず、セッション内後続表記のみ使用する。
            if followingSessionText.isEmpty {
                mergedFollowing = nil
                hasSessionFollowing = false
            } else {
                mergedFollowing = followingSessionText
                hasSessionFollowing = true
            }
        } else {
            if followingSessionText.isEmpty {
                mergedFollowing = baseContext.followingText
                hasSessionFollowing = baseContext.hasSessionFollowingContext
            } else {
                mergedFollowing = followingSessionText + (baseContext.followingText ?? "")
                hasSessionFollowing = true
            }
        }

        return InputContext(
            appName: baseContext.appName,
            bundleIdentifier: baseContext.bundleIdentifier,
            windowTitle: baseContext.windowTitle,
            precedingText: mergedPreceding,
            followingText: mergedFollowing,
            isSecureField: false,
            isHistoryFallback: baseContext.isHistoryFallback,
            hasSessionFollowingContext: hasSessionFollowing
        )
    }
}
