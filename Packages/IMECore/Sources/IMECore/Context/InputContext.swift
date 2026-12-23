import Foundation

/// 変換時に参照する入力文脈（メモリ上のみで扱う揮発性データ）。
/// ディスクへの保存およびログ出力は行わない。
public struct InputContext: Equatable, Hashable, Sendable {
    /// アクティブアプリの表示名。
    public let appName: String?
    /// アクティブアプリの Bundle ID。
    public let bundleIdentifier: String?
    /// アクティブウィンドウまたはページのタイトル。
    public let windowTitle: String?
    /// カーソル直前のテキスト。
    public let precedingText: String?
    /// カーソル直後のテキスト。
    public let followingText: String?
    /// 機密入力欄（パスワード欄や SecureEventInput 有効時）かどうか。
    public let isSecureField: Bool

    /// 文脈情報なしの空コンテキスト。
    public static let empty = InputContext()

    /// 機密入力欄用のコンテキスト（タイトル・前後テキストを保持しない）。
    public static let secure = InputContext(isSecureField: true)

    public init(
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        windowTitle: String? = nil,
        precedingText: String? = nil,
        followingText: String? = nil,
        isSecureField: Bool = false
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.isSecureField = isSecureField

        // 機密入力欄では安全のためウィンドウタイトルと周囲テキストを一切保持しない。
        if isSecureField {
            self.windowTitle = nil
            self.precedingText = nil
            self.followingText = nil
        } else {
            self.windowTitle = windowTitle
            self.precedingText = precedingText
            self.followingText = followingText
        }
    }
}
