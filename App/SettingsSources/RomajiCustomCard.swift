import SumiFujiStorage
import SwiftUI

/// 「ローマ字カスタム」設定カード（「入力・キー操作」タブの 2 段目）。
/// かな入力選択時は保存値を変更せずカード内操作をグレーアウトし、ローマ字入力時に有効である旨を案内する。
struct RomajiCustomCard: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var isShowingClearAllConfirmation = false

    private var isInteractive: Bool {
        viewModel.isRomajiCustomInteractive
    }

    var body: some View {
        SettingsCard(
            title: "ローマ字カスタム",
            subtitle: "既定のローマ字テーブルへ独自の打鍵ルールを追加・上書きできます（最大 1,000 件 / 256 KB）。変更は IME の再起動なしで即時反映されます。"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    enableToggleRow

                    Divider()

                    addRuleForm

                    Divider()

                    actionBar

                    diagnosticsBanner

                    entryListSection
                }
                .disabled(!isInteractive)
                .opacity(isInteractive ? 1.0 : 0.52)

                if !isInteractive {
                    Label(
                        "ローマ字入力のときに有効になります",
                        systemImage: "info.circle"
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .alert(
            "登録済みのローマ字ルールをすべてクリアしますか？",
            isPresented: $isShowingClearAllConfirmation
        ) {
            Button("キャンセル", role: .cancel) {}
            Button("すべてクリア", role: .destructive) {
                viewModel.clearAllRomajiCustomEntries()
            }
        } message: {
            Text("romaji_custom.tsv の登録ルール（\(viewModel.romajiCustomEntries.count) 件）を削除します。「#」で始まるコメント行は保持されます。")
        }
    }

    private var enableToggleRow: some View {
        Toggle(
            isOn: Binding(
                get: { viewModel.romajiCustomEnabled },
                set: { viewModel.setRomajiCustomEnabled($0) }
            )
        ) {
            VStack(alignment: .leading, spacing: 3) {
                Text("ローマ字カスタムを有効にする")
                    .font(.system(size: 14, weight: .medium))
                Text("オフにすると既定のローマ字テーブルのみで動作します（登録済みのルールは保持されます）。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }

    private var addRuleForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("打鍵（ASCII 1〜6 文字）")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    TextField("例: zh", text: $viewModel.romajiCustomInputText)
                        .font(.system(size: 14, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { viewModel.addRomajiCustomEntry() }
                }
                .frame(minWidth: 130, maxWidth: 170)

                VStack(alignment: .leading, spacing: 5) {
                    Text("出力（1〜16 文字）")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    TextField("例: ←", text: $viewModel.romajiCustomOutputText)
                        .font(.system(size: 14))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { viewModel.addRomajiCustomEntry() }
                }
                .frame(minWidth: 150)
            }

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("コメント（任意）")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    TextField("メモや用途など", text: $viewModel.romajiCustomCommentText)
                        .font(.system(size: 14))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { viewModel.addRomajiCustomEntry() }
                }

                HStack(spacing: 8) {
                    Button("クリア") {
                        viewModel.clearRomajiCustomAddForm()
                    }
                    .font(.system(size: 14))
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(!viewModel.canClearRomajiCustomAddForm)

                    Button("追加") {
                        viewModel.addRomajiCustomEntry()
                    }
                    .font(.system(size: 14, weight: .medium))
                    .buttonStyle(.borderedProminent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(
                        viewModel.romajiCustomInputText.isEmpty
                            || viewModel.romajiCustomOutputText.trimmingCharacters(in: .whitespaces).isEmpty
                    )
                }
            }

            if let errorMessage = viewModel.romajiCustomFormErrorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let notice = viewModel.romajiCustomStatusNoticeMessage {
                Text(notice)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            Text("登録済みルール（\(viewModel.romajiCustomEntries.count) 件）")
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(1)

            Spacer(minLength: 8)

            Button("再読み込み") {
                viewModel.reloadRomajiCustomFromDisk()
            }
            .font(.system(size: 13.5))
            .buttonStyle(.bordered)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .help("ディスクからカスタムルールを再読み込み")

            Button("TSV を開く") {
                viewModel.openRomajiCustomFile()
            }
            .font(.system(size: 13.5))
            .buttonStyle(.bordered)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .help("TSV ファイルをエディタで開く")

            Button("すべてクリア", role: .destructive) {
                isShowingClearAllConfirmation = true
            }
            .font(.system(size: 13.5))
            .buttonStyle(.bordered)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(viewModel.romajiCustomEntries.isEmpty)
            .help("登録済みのカスタムルールをすべて削除")
        }
    }

    @ViewBuilder
    private var diagnosticsBanner: some View {
        if viewModel.romajiCustomExceededFileSizeLimit {
            Label(
                "romaji_custom.tsv がサイズ上限（256 KB）を超えているため読み込みを停止し、既定テーブルで動作しています。",
                systemImage: "exclamationmark.octagon.fill"
            )
            .font(.system(size: 13))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        } else if viewModel.romajiCustomDidFailUTF8Decode {
            Label(
                "romaji_custom.tsv を UTF-8 として読み込めなかったため、既定テーブルで動作しています。",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.system(size: 13))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        } else if viewModel.romajiCustomInvalidLineCount > 0
            || viewModel.romajiCustomDuplicateCount > 0
            || viewModel.romajiCustomTruncatedByLimit {
            Text(diagnosticSummaryText)
                .font(.system(size: 13))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var entryListSection: some View {
        if viewModel.romajiCustomEntries.isEmpty {
            VStack(spacing: 6) {
                Text("登録されているカスタムルールはまだありません。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                Text("上のフォームから追加するか、「TSV を開く」から romaji_custom.tsv を直接編集できます。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.primary.opacity(0.07), lineWidth: 1)
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(viewModel.romajiCustomEntries.enumerated()), id: \.element.id) { index, entry in
                        HStack(spacing: 10) {
                            Text(entry.input)
                                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )
                                .frame(minWidth: 74, alignment: .leading)

                            Image(systemName: "arrow.right")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)

                            Text(entry.output)
                                .font(.system(size: 14, weight: .medium))
                                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if !entry.comment.isEmpty {
                                Text(entry.comment)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: 150, alignment: .leading)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }

                            Button(role: .destructive) {
                                viewModel.deleteRomajiCustomEntry(entry)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 13.5))
                            }
                            .buttonStyle(.borderless)
                            .help("このルールを削除")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)

                        if index + 1 < viewModel.romajiCustomEntries.count {
                            Divider()
                                .padding(.leading, 12)
                        }
                    }
                }
            }
            .frame(minHeight: 74, maxHeight: 220)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.primary.opacity(0.1), lineWidth: 1)
            )
        }
    }

    private var diagnosticSummaryText: String {
        var parts: [String] = []
        if viewModel.romajiCustomInvalidLineCount > 0 {
            parts.append("書式不正 \(viewModel.romajiCustomInvalidLineCount) 行をスキップ")
        }
        if viewModel.romajiCustomDuplicateCount > 0 {
            parts.append("重複 \(viewModel.romajiCustomDuplicateCount) 件を除外")
        }
        if viewModel.romajiCustomTruncatedByLimit {
            parts.append("上限 1,000 件超過分を省略")
        }
        return parts.joined(separator: " / ")
    }
}
