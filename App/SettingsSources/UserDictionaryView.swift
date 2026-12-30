import KotoTypeStorage
import SwiftUI

/// 「ユーザー辞書」カテゴリの右ペインビュー。
struct UserDictionaryView: View {
    private enum FocusField: Hashable {
        case reading
        case word
        case comment
        case search
    }

    @ObservedObject var viewModel: SettingsViewModel
    @FocusState private var focusedField: FocusField?
    @State private var lastHandledFocusRequestID: UInt64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            addEntryCard

            entryListCard
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            applyPendingReadingFocusIfNeeded()
        }
        .onChange(of: viewModel.readingFocusRequestID) { _, _ in
            applyPendingReadingFocusIfNeeded()
        }
        .sheet(item: $viewModel.activeImportPreview) { preview in
            UserDictionaryImportSheet(viewModel: viewModel, preview: preview)
        }
    }

    private func applyPendingReadingFocusIfNeeded() {
        let targetID = viewModel.readingFocusRequestID
        guard targetID > 0, targetID != lastHandledFocusRequestID else {
            return
        }
        lastHandledFocusRequestID = targetID

        Task { @MainActor in
            // 既に「読み」欄にフォーカスがある状態からの再前面化でも確実に適用するため一度解除を挟む。
            if focusedField == .reading {
                focusedField = nil
            }
            await Task.yield()
            focusedField = .reading

            // 初回表示直後やタブ切替直後にサイドバー List が First Responder を奪う挙動への 1 回限りの補完。
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard viewModel.selectedCategory == .userDictionary,
                  viewModel.readingFocusRequestID == targetID,
                  focusedField == nil else {
                return
            }
            focusedField = .reading
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("ユーザー辞書")
                    .font(.system(size: 23, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    Button(viewModel.isAnalyzingImportFile ? "解析中…" : "インポート…") {
                        viewModel.presentImportFilePicker()
                    }
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(viewModel.isAnalyzingImportFile || viewModel.isExecutingImport)
                    .help("他 IME 辞書からのインポート")

                    Button("再読み込み") {
                        viewModel.reloadAllFromDisk()
                        viewModel.statusNoticeMessage = "ユーザー辞書を再読み込みしました。"
                    }
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ディスクから再読み込み")

                    Button("TSV を開く") {
                        viewModel.openUserDictionaryFile()
                    }
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("TSV ファイルをエディタで開く")

                    Button("設定フォルダ") {
                        viewModel.openSettingsFolder()
                    }
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("設定フォルダを Finder で開く")
                }
            }

            Text("追加・削除した単語は IME の再起動なしで自動反映されます。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var addEntryCard: some View {
        SettingsCard(
            title: "単語を追加",
            subtitle: "読みはひらがな・全角カタカナ・「ー」「・」（1〜20 文字）、単語は 1〜128 文字で登録できます。"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("読み")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        TextField("例: やまだ", text: $viewModel.readingInput)
                            .font(.system(size: 14))
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .reading)
                            .onSubmit { viewModel.addEntry() }
                    }
                    .frame(minWidth: 140, maxWidth: 185)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("単語")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        TextField("例: 山田太郎", text: $viewModel.wordInput)
                            .font(.system(size: 14))
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .word)
                            .onSubmit { viewModel.addEntry() }
                    }
                    .frame(minWidth: 160)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("品詞")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Picker("品詞", selection: $viewModel.selectedPartOfSpeech) {
                            ForEach(UserDictionaryPartOfSpeech.allCases) { pos in
                                Text(pos.displayName)
                                    .font(.system(size: 14))
                                    .tag(pos)
                            }
                        }
                        .font(.system(size: 14))
                        .labelsHidden()
                        .frame(width: 126)
                    }
                }

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("コメント（任意）")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        TextField("メモや用途など", text: $viewModel.commentInput)
                            .font(.system(size: 14))
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .comment)
                            .onSubmit { viewModel.addEntry() }
                    }

                    HStack(spacing: 8) {
                        Button("クリア") {
                            viewModel.clearAddForm()
                        }
                        .font(.system(size: 14))
                        .buttonStyle(.bordered)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(!viewModel.canClearAddForm)

                        Button("追加") {
                            viewModel.addEntry()
                        }
                        .font(.system(size: 14, weight: .medium))
                        .buttonStyle(.borderedProminent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(
                            viewModel.readingInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || viewModel.wordInput.trimmingCharacters(in: .whitespaces).isEmpty
                        )
                    }
                }

                if let errorMessage = viewModel.formErrorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                } else if let notice = viewModel.statusNoticeMessage {
                    Text(notice)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var entryListCard: some View {
        SettingsCard(
            title: "登録済みの単語（\(viewModel.entries.count) 件）"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    TextField("読み・単語・品詞・コメントで検索", text: $viewModel.searchQuery)
                        .font(.system(size: 14))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .search)
                    if !viewModel.searchQuery.isEmpty {
                        Button("クリア") {
                            viewModel.searchQuery = ""
                        }
                        .font(.system(size: 13))
                        .buttonStyle(.borderless)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if viewModel.exceededFileSizeLimit {
                    Label(
                        "user_dictionary.tsv がサイズ上限（2 MB）を超えているため読み込みを停止しています。",
                        systemImage: "exclamationmark.octagon.fill"
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                } else if viewModel.invalidLineCount > 0 || viewModel.duplicateCount > 0 || viewModel.truncatedByLimit {
                    Text(diagnosticSummaryText)
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                }

                if viewModel.filteredEntries.isEmpty {
                    VStack(spacing: 8) {
                        Text(viewModel.entries.isEmpty ? "登録されている単語はまだありません。" : "検索条件に一致する単語がありません。")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        if viewModel.entries.isEmpty {
                            Text("上のフォームから追加するか、「インポート…」または「TSV を開く」から取り込めます。")
                                .font(.system(size: 13))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 130)
                } else {
                    List {
                        ForEach(viewModel.filteredEntries) { entry in
                            HStack(spacing: 12) {
                                Text(entry.reading)
                                    .font(.system(size: 14))
                                    .frame(width: 140, alignment: .leading)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Text(entry.word)
                                    .font(.system(size: 14, weight: .medium))
                                    .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Text(entry.partOfSpeech.displayName)
                                    .font(.system(size: 12.5))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule()
                                            .fill(Color.secondary.opacity(0.14))
                                    )
                                    .frame(width: 92, alignment: .center)

                                if !entry.comment.isEmpty {
                                    Text(entry.comment)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 120, alignment: .leading)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }

                                Button(role: .destructive) {
                                    viewModel.deleteEntry(entry)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 14))
                                }
                                .buttonStyle(.borderless)
                                .help("この単語を削除")
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.inset)
                    .frame(minHeight: 130, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var diagnosticSummaryText: String {
        var parts: [String] = []
        if viewModel.invalidLineCount > 0 {
            parts.append("書式不正 \(viewModel.invalidLineCount) 行をスキップ")
        }
        if viewModel.duplicateCount > 0 {
            parts.append("重複 \(viewModel.duplicateCount) 件を除外")
        }
        if viewModel.truncatedByLimit {
            parts.append("上限 10,000 件超過分を省略")
        }
        return parts.joined(separator: " / ")
    }
}
