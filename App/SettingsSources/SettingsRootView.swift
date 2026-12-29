import SwiftUI

/// 設定アプリ右ペインで共通利用するカードコンテナ。
struct SettingsCard<Content: View>: View {
    private let title: String
    private let subtitle: String?
    private let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// 左サイドバー＋右ペインのルートビュー。
struct SettingsRootView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 224)
                .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
        }
        .frame(minWidth: 780, minHeight: 560)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("KotoType")
                    .font(.system(size: 19, weight: .semibold))
                Text("完全ローカル日本語 IME")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 14)

            List(SettingsCategory.allCases, selection: $viewModel.selectedCategory) { category in
                Label(category.title, systemImage: category.symbolName)
                    .font(.system(size: 14))
                    .padding(.vertical, 5)
                    .tag(category)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch viewModel.selectedCategory {
        case .userDictionary:
            UserDictionaryView(viewModel: viewModel)
        case .inputAndKeyOperations:
            InputKeyOperationsView(viewModel: viewModel)
        case .contextAndPrivacy:
            ContextPrivacyView(viewModel: viewModel)
        }
    }
}
