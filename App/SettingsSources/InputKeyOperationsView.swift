import SumiFujiStorage
import SwiftUI

/// 「入力・キー操作」カテゴリの右ペインビュー。
struct InputKeyOperationsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("入力・キー操作")
                        .font(.system(size: 23, weight: .semibold))
                    Text("入力方式・数字の入力幅・ローマ字カスタム・ショートカットキーを設定できます。変更は自動的に保存され、IME の再起動なしで即時反映されます。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 1 段目: 入力方式（ローマ字入力 / かな入力）
                inputModeCard

                // 2 段目: 数字の入力幅（半角 / 全角）
                numberWidthCard

                // 3 段目: ローマ字カスタム
                RomajiCustomCard(viewModel: viewModel)

                // 4 段目: 辞書を開くショートカット
                UserDictionaryShortcutCard(viewModel: viewModel)
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var numberWidthCard: some View {
        SettingsCard(
            title: "数字の入力幅",
            subtitle: "日本語入力時の数字（0〜9）を半角または全角のどちらで入力するか選択できます。"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Picker(
                    "数字の入力幅",
                    selection: Binding(
                        get: { viewModel.numberWidthMode },
                        set: { viewModel.setNumberWidthMode($0) }
                    )
                ) {
                    ForEach(NumberWidthMode.allCases) { mode in
                        Text(mode.displayName)
                            .font(.system(size: 14))
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)

                Text(numberWidthDescription)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let errorMessage = viewModel.numberWidthModeErrorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var numberWidthDescription: String {
        switch viewModel.numberWidthMode {
        case .halfWidth:
            return "日本語入力時の数字（0〜9）を半角で入力します。Shift 一時英数モード中も半角で入力されます。"
        case .fullWidth:
            return "日本語入力時の数字（0〜9）を全角（０〜９）で入力します。Shift 一時英数モード中は半角のまま入力され、ローマ字カスタムに数字ルールがある場合はカスタムが優先されます（JIS かな入力時はテンキー等の数字に適用されます）。"
        }
    }

    private var inputModeCard: some View {
        SettingsCard(
            title: "入力方式",
            subtitle: "ローマ字入力と JIS かな配列によるかな入力を切り替えられます。"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Picker(
                    "入力方式",
                    selection: Binding(
                        get: { viewModel.inputMode },
                        set: { viewModel.setInputMode($0) }
                    )
                ) {
                    ForEach(InputMode.allCases) { mode in
                        Text(mode.displayName)
                            .font(.system(size: 14))
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)

                Text(inputModeDescription)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let errorMessage = viewModel.inputModeErrorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if viewModel.didFallbackFromCorruptSettings {
                    Label(
                        "settings.json の読み込みに失敗したため既定値で表示しています。設定を切り替えると正常な形式で再保存されます。",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var inputModeDescription: String {
        switch viewModel.inputMode {
        case .romaji:
            return "ローマ字でかなを入力します。未入力・かな未確定中に Shift + 英字 を押すと一時英数モードへ移行できます。"
        case .kana:
            return "JIS かな標準配列で直接かなを入力します。濁点（゛）・半濁点（゜）は直前のかなへ自動合成され、Shift キーは小書き文字や記号（を・「」・、。・）の入力に使用します（Shift 一時英数モードは無効になります）。"
        }
    }
}
