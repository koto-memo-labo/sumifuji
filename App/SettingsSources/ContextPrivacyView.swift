import SwiftUI

/// 「文脈・プライバシー」カテゴリの右ペインビュー。
struct ContextPrivacyView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("文脈・プライバシー")
                        .font(.system(size: 23, weight: .semibold))
                    Text("アクセシビリティ権限の状態確認と、周囲テキスト読み込みの有効・無効を管理できます。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 1 段目: 前提条件となるアクセシビリティ権限
                accessibilityPermissionCard

                // 2 段目: 権限許可時に操作可能となる周囲文脈読み込みトグル
                contextToggleCard

                // 3 段目: プライバシー保護仕様
                privacySpecificationCard
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var accessibilityPermissionCard: some View {
        SettingsCard(
            title: "アクセシビリティ権限（KotoType 本体）",
            subtitle: "設定アプリ自身ではなく、KotoType 本体の権限状態を表示します。"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    statusBadge
                    Spacer(minLength: 8)
                    Button("状態を更新") {
                        viewModel.refreshMainAppAccessibilityStatus()
                    }
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("KotoType 本体のアクセシビリティ権限状態を再確認")

                    Button("システム設定を開く") {
                        viewModel.openAccessibilitySystemSettings()
                    }
                    .font(.system(size: 14, weight: .medium))
                    .buttonStyle(.borderedProminent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("システム設定のアクセシビリティ画面を開く")
                }

                Text("権限を許可すると、Chrome やメモ等の周囲テキスト（最大 2,000 文字）を活用した文脈変換が有効になります。未許可のままでも通常の変換・ユーザー辞書・確定履歴フォールバックはすべて利用できます。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var contextToggleCard: some View {
        let isToggleEnabled = viewModel.canToggleAccessibilityContext

        return SettingsCard(
            title: "周囲文脈の読み込み",
            subtitle: "変更は自動的に保存され、IME の再起動なしで即時反映されます。"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(
                    isOn: Binding(
                        get: { viewModel.accessibilityContextEnabled },
                        set: { viewModel.setAccessibilityContextEnabled($0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("周囲のテキストを読み込む（最大 2,000 文字）")
                            .font(.system(size: 14, weight: .medium))
                        Text("オンのとき、アクセシビリティ権限が許可されていればカーソル前後の文章とウィンドウタイトルを変換精度向上に利用します。オフのときは Accessibility API に一切アクセスせず、変換中の確定履歴フォールバックのみで動作します。")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!isToggleEnabled)
                .opacity(isToggleEnabled ? 1.0 : 0.52)

                if !isToggleEnabled {
                    Label(
                        "アクセシビリティ権限を許可すると変更できます。",
                        systemImage: "info.circle"
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                }

                if viewModel.didFallbackFromCorruptSettings {
                    Label(
                        "settings.json の読み込みに失敗したため既定値で表示しています。設定を切り替えると正常な形式で再保存されます。",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                }
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch viewModel.mainAppAccessibilityStatus {
        case .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("KotoType 本体の状態を確認中…")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
        case .trusted:
            Label("許可済み（KotoType 本体）", systemImage: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.green)
        case .notTrusted:
            Label("未許可（KotoType 本体）", systemImage: "exclamationmark.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.orange)
        case .imeNotRunning:
            Label("KotoType 本体が未起動のため確認できません", systemImage: "info.circle")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
    }

    private var privacySpecificationCard: some View {
        SettingsCard(title: "プライバシーと安全設計") {
            VStack(alignment: .leading, spacing: 10) {
                privacyBullet(
                    icon: "wifi.slash",
                    text: "完全ローカル・無通信で動作し、入力内容や辞書データを外部へ送信することはありません。"
                )
                privacyBullet(
                    icon: "memorychip",
                    text: "取得した周囲テキスト・ウィンドウタイトル・確定履歴はメモリ上のみで扱い、ディスク保存やログ出力を行いません。"
                )
                privacyBullet(
                    icon: "lock.shield",
                    text: "パスワード欄などの機密入力欄では、文脈読み込み・ユーザー辞書・Zenzai・確定履歴記録をすべて自動的にバイパスします。"
                )
                privacyBullet(
                    icon: "folder",
                    text: "ディスクへ保存されるのは ~/Library/Application Support/KotoType/ 配下の user_dictionary.tsv・romaji_custom.tsv・settings.json のみです。"
                )
            }
        }
    }

    private func privacyBullet(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
