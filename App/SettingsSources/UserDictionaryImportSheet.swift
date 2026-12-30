import SumiFujiStorage
import SwiftUI

/// 他 IME 辞書のインポート確認・プレビューシート。
/// 書き込み前に検出フォーマット・件数内訳・先頭サンプルを表示し、明示承認時のみ非破壊マージを実行する。
struct UserDictionaryImportSheet: View {
    @ObservedObject var viewModel: SettingsViewModel
    let preview: UserDictionaryImportPreview

    private var plan: UserDictionaryImportPlan {
        preview.plan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection

            summarySection

            if plan.canImport {
                samplePreviewSection
            } else {
                zeroImportReasonSection
            }

            if let errorMessage = viewModel.importSheetErrorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Label(
                "既存の「#」コメント行・登録済み単語はそのまま保持され、新規分のみ追記されます。元のファイルは変更されません。",
                systemImage: "checkmark.shield"
            )
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            footerSection
        }
        .padding(20)
        .frame(width: 580)
        .interactiveDismissDisabled(viewModel.isExecutingImport)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("辞書のインポート確認")
                .font(.system(size: 18, weight: .semibold))

            HStack(spacing: 8) {
                Label(plan.sourceFileName, systemImage: "doc.text")
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Text(plan.format.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(Color.accentColor.opacity(0.14))
                    )

                Text(plan.encoding.displayName)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(Color.secondary.opacity(0.12))
                    )
            }
        }
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            summaryRow(
                title: "取り込み予定（新規追加）",
                value: "\(plan.entriesToAdd.count) 件",
                detail: nil,
                valueColor: plan.canImport ? .accentColor : .secondary,
                isEmphasized: true
            )

            Divider()

            summaryRow(
                title: "重複によりスキップ",
                value: "\(plan.duplicateCount) 件",
                detail: duplicateDetailText,
                valueColor: .primary,
                isEmphasized: false
            )

            summaryRow(
                title: "書式対象外によりスキップ",
                value: "\(plan.invalidCount) 件",
                detail: invalidDetailText,
                valueColor: .primary,
                isEmphasized: false
            )

            if plan.truncatedByLimitCount > 0 {
                summaryRow(
                    title: "上限超過により切り捨て",
                    value: "\(plan.truncatedByLimitCount) 件",
                    detail: truncatedDetailText,
                    valueColor: .orange,
                    isEmphasized: true
                )
            }

            if plan.fallbackPartOfSpeechCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Text("未知の品詞 \(plan.fallbackPartOfSpeechCount) 件は既定の「固有名詞」として取り込みます。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func summaryRow(
        title: String,
        value: String,
        detail: String?,
        valueColor: Color,
        isEmphasized: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 13.5, weight: isEmphasized ? .medium : .regular))
                Spacer()
                Text(value)
                    .font(.system(size: isEmphasized ? 15 : 13.5, weight: isEmphasized ? .semibold : .medium))
                    .foregroundStyle(valueColor)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var duplicateDetailText: String? {
        guard plan.duplicateCount > 0 else {
            return nil
        }
        var parts: [String] = []
        if plan.existingDuplicateCount > 0 {
            parts.append("既存辞書と重複 \(plan.existingDuplicateCount) 件")
        }
        if plan.inFileDuplicateCount > 0 {
            parts.append("ファイル内重複 \(plan.inFileDuplicateCount) 件")
        }
        return parts.joined(separator: " / ")
    }

    private var invalidDetailText: String? {
        guard plan.invalidCount > 0 else {
            return nil
        }
        var parts: [String] = []
        if plan.format == .macOSUserDictionaryPlist {
            parts.append("英字ショートカット・文字数超過・制御文字など")
        } else {
            parts.append("読み・単語の書式規約外や列不足など")
        }
        if plan.suppressedWordCount > 0 {
            parts.append("うち変換抑止の「抑制単語」 \(plan.suppressedWordCount) 件")
        }
        return parts.joined(separator: " / ")
    }

    private var truncatedDetailText: String? {
        var parts: [String] = []
        if plan.truncatedByEntryLimitCount > 0 {
            parts.append("件数上限 10,000 件超過 \(plan.truncatedByEntryLimitCount) 件")
        }
        if plan.truncatedByFileSizeLimitCount > 0 {
            parts.append("ファイルサイズ上限 2 MB 超過 \(plan.truncatedByFileSizeLimitCount) 件")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    private var samplePreviewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("先頭サンプルプレビュー（\(plan.sampleEntries.count) / \(plan.entriesToAdd.count) 件）")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("読み")
                        .frame(width: 140, alignment: .leading)
                    Text("単語")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("品詞")
                        .frame(width: 84, alignment: .center)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.04))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(plan.sampleEntries.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 12) {
                                Text(entry.reading)
                                    .font(.system(size: 13.5))
                                    .frame(width: 140, alignment: .leading)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Text(entry.word)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Text(entry.partOfSpeech.displayName)
                                    .font(.system(size: 12))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule()
                                            .fill(Color.secondary.opacity(0.14))
                                    )
                                    .frame(width: 84, alignment: .center)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)

                            if index + 1 < plan.sampleEntries.count {
                                Divider()
                                    .padding(.leading, 12)
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)

                if plan.entriesToAdd.count > plan.sampleEntries.count {
                    Divider()
                    HStack {
                        Spacer()
                        Text("ほか \(plan.entriesToAdd.count - plan.sampleEntries.count) 件…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.02))
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.1), lineWidth: 1)
            )
        }
    }

    private var zeroImportReasonSection: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text("取り込める新規エントリがありません")
                    .font(.system(size: 13.5, weight: .semibold))
                if let reason = plan.zeroImportReason {
                    Text(reason)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var footerSection: some View {
        HStack {
            if viewModel.isExecutingImport {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("取り込み中…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("キャンセル") {
                viewModel.cancelImportPreview()
            }
            .font(.system(size: 14))
            .keyboardShortcut(.cancelAction)
            .disabled(viewModel.isExecutingImport)

            Button(plan.canImport ? "\(plan.entriesToAdd.count) 件を取り込む" : "取り込む") {
                viewModel.confirmActiveImport()
            }
            .font(.system(size: 14, weight: .medium))
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!plan.canImport || viewModel.isExecutingImport)
        }
    }
}
