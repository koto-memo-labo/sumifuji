import Foundation
import Testing
@testable import IMECore

/// 4パターン比較ベンチマークの評価カテゴリ。
enum ZenzaiBenchmarkCategory: String, Sendable {
    /// カテゴリ A: 既出語・ウィンドウタイトル系（語彙一致リランキングが得意な領域）。
    case lexicalContext = "A.既出語・タイトル"
    /// カテゴリ B: 文脈連想・自然な文章の流れ系（文脈に期待語が直接登場しない領域）。
    case semanticContext = "B.文脈連想"
}

/// 4パターン比較ベンチマークの1評価ケース。
struct ZenzaiBenchmarkCase: Sendable {
    let id: String
    let category: ZenzaiBenchmarkCategory
    let description: String
    let reading: String
    let context: InputContext
    let expectedTopCandidate: String
}

/// 1構成（Plain / Reranker / Zenzai / Hybrid）のベンチマーク集計結果。
struct ZenzaiConfigurationMetrics: Sendable {
    let name: String
    let categoryAHits: Int
    let categoryATotal: Int
    let categoryBHits: Int
    let categoryBTotal: Int
    let coldStartMilliseconds: Double?
    let averageMilliseconds: Double
    let p95Milliseconds: Double

    var totalHits: Int { categoryAHits + categoryBHits }
    var totalCount: Int { categoryATotal + categoryBTotal }
}

@Suite("Zenzai 4パターン比較ベンチマーク（Plain / Reranker / Zenzai / Hybrid）")
struct ZenzaiBenchmarkTests {
    /// 実推論ベンチマークを実行できるか（Zenzai Trait 有効かつローカル GGUF モデル存在時のみ）。
    static var canRunRealZenzaiBenchmark: Bool {
        ZenzaiBackendAvailability.isCompiled && ZenzaiModelLocator.resolveModelURL() != nil
    }

    private static let plainConverter = AzooKeyConverter()
    private static let rerankerConverter = ContextRerankingConverter(base: plainConverter)

    /// カテゴリ A: 既存 `ContextRerankingBenchmarkTests.standardCases` の 6 ケースを流用。
    static let categoryACases: [ZenzaiBenchmarkCase] = ContextRerankingBenchmarkTests.standardCases.map { item in
        ZenzaiBenchmarkCase(
            id: "A-\(item.id)",
            category: .lexicalContext,
            description: item.category,
            reading: item.reading,
            context: item.context,
            expectedTopCandidate: item.expectedTopCandidate
        )
    }

    /// カテゴリ B: 文脈に期待候補文字列そのものが登場せず、意味・文脈から同音異義語が定まるケース。
    static let categoryBCases: [ZenzaiBenchmarkCase] = [
        ZenzaiBenchmarkCase(
            id: "B-kikai-ml",
            category: .semanticContext,
            description: "ML推論・ハードウェア文脈（きかい → 機械）",
            reading: "きかい",
            context: InputContext(
                precedingText: "学習モデルの推論を高速化する専用の"
            ),
            expectedTopCandidate: "機械"
        ),
        ZenzaiBenchmarkCase(
            id: "B-kousei-proofread",
            category: .semanticContext,
            description: "編集・原稿チェック文脈（こうせい → 校正）",
            reading: "こうせい",
            context: InputContext(
                precedingText: "編集者が出版前の原稿の誤字脱字を丁寧に"
            ),
            expectedTopCandidate: "校正"
        ),
        ZenzaiBenchmarkCase(
            id: "B-kikan-organ",
            category: .semanticContext,
            description: "医学・人体文脈（きかん → 器官）",
            reading: "きかん",
            context: InputContext(
                precedingText: "心臓や肺は生命維持に不可欠な呼吸の"
            ),
            expectedTopCandidate: "器官"
        ),
        ZenzaiBenchmarkCase(
            id: "B-taishou-symmetry",
            category: .semanticContext,
            description: "幾何・デザイン文脈（たいしょう → 対称）",
            reading: "たいしょう",
            context: InputContext(
                precedingText: "鏡に映したように左右の図形が完全に"
            ),
            expectedTopCandidate: "対称"
        ),
        ZenzaiBenchmarkCase(
            id: "B-hoshou-compensation",
            category: .semanticContext,
            description: "法務・損害対応文脈（ほしょう → 補償）",
            reading: "ほしょう",
            context: InputContext(
                precedingText: "事故で被害を受けた住民に損害額を全額"
            ),
            expectedTopCandidate: "補償"
        ),
        ZenzaiBenchmarkCase(
            id: "B-shuusei-habit",
            category: .semanticContext,
            description: "生物学・動物行動文脈（しゅうせい → 習性）",
            reading: "しゅうせい",
            context: InputContext(
                precedingText: "渡り鳥が冬になると毎年南へ移動する"
            ),
            expectedTopCandidate: "習性"
        ),
        ZenzaiBenchmarkCase(
            id: "B-igi-objection",
            category: .semanticContext,
            description: "法廷・審理文脈（いぎ → 異議）",
            reading: "いぎ",
            context: InputContext(
                precedingText: "検察側の証言に対して弁護人が法廷で"
            ),
            expectedTopCandidate: "異議"
        ),
        ZenzaiBenchmarkCase(
            id: "B-kiji-dough",
            category: .semanticContext,
            description: "料理・製パン文脈（きじ → 生地）",
            reading: "きじ",
            context: InputContext(
                precedingText: "パンをオーブンで焼く前に小麦粉をよくこねて"
            ),
            expectedTopCandidate: "生地"
        ),
    ]

    static var allCases: [ZenzaiBenchmarkCase] {
        categoryACases + categoryBCases
    }

    // MARK: - モデル未配置でも常時実行されるベンチマーク前提検証

    @Test("カテゴリ A / B 全ケースが実辞書で文脈なし 2 位以下であり、カテゴリ B は文脈に期待語を含まない")
    func validatesBenchmarkCasePreconditions() {
        #expect(Self.categoryACases.count == 6)
        #expect((6...8).contains(Self.categoryBCases.count))

        for item in Self.allCases {
            let plainCandidates = Self.plainConverter.convert(reading: item.reading, context: .empty)
            let expectedRank = plainCandidates.firstIndex { $0.text == item.expectedTopCandidate }

            #expect(
                expectedRank != nil,
                "[\(item.id)] Plain 候補に「\(item.expectedTopCandidate)」が含まれるべき（候補: \(plainCandidates.map(\.text))）"
            )
            #expect(
                plainCandidates.first?.text != item.expectedTopCandidate,
                "[\(item.id)] Plain（文脈なし）では「\(item.expectedTopCandidate)」が 2 位以下であるべき（実測 1 位: \(plainCandidates.first?.text ?? "nil")）"
            )

            if item.category == .semanticContext {
                let contextStrings = [
                    item.context.precedingText,
                    item.context.followingText,
                    item.context.windowTitle,
                ].compactMap { $0 }

                for text in contextStrings {
                    #expect(
                        !text.contains(item.expectedTopCandidate),
                        "[\(item.id)] カテゴリ B の文脈に期待語「\(item.expectedTopCandidate)」が直接含まれてはいけない"
                    )
                }

                // カテゴリ B は語彙一致リランカー単体では 1 位昇格しない（意味文脈推論の測定用）。
                let reranked = Self.rerankerConverter.convert(reading: item.reading, context: item.context)
                #expect(
                    reranked.first?.text != item.expectedTopCandidate,
                    "[\(item.id)] カテゴリ B は語彙一致リランカー単体で 1 位になってはいけない（実測: \(reranked.first?.text ?? "nil")）"
                )
            }
        }
    }

    // MARK: - 4パターン実推論比較ベンチマーク（Trait 有効 + モデル配置時のみ実行）

    @Test(
        "4構成（Plain / Reranker / Zenzai / Hybrid）の1位正答率と初回・定常レイテンシを比較計測する",
        .enabled(if: ZenzaiBenchmarkTests.canRunRealZenzaiBenchmark)
    )
    func benchmarksFourConfigurationsWithRealZenzaiModel() throws {
        let modelURL = try #require(ZenzaiModelLocator.resolveModelURL())
        let config = ZenzaiConfiguration(modelURL: modelURL)

        let plain = AzooKeyConverter(preloadDictionary: true)
        let reranker = ContextRerankingConverter(base: plain)
        let zenzai = AzooKeyConverter(preloadDictionary: true, zenzaiConfiguration: config)
        let hybrid = ContextRerankingConverter(base: zenzai)

        // 1. 初回ロード時間（モデルロード＋初回 Zenzai 推論）を計測。
        let coldStartBegin = CFAbsoluteTimeGetCurrent()
        let firstCase = try #require(Self.allCases.first)
        let coldCandidates = zenzai.convert(reading: firstCase.reading, context: firstCase.context)
        let coldStartMilliseconds = (CFAbsoluteTimeGetCurrent() - coldStartBegin) * 1000.0

        #expect(!coldCandidates.isEmpty)
        #expect(
            !zenzai.isZenzaiDisabledForFallback,
            "実推論ベンチマークでは GGUF モデルが正常にロードされているべき（modelURL: \(modelURL.path)）"
        )

        // 2. 実モデル有効状態でも機密入力欄は Plain と完全一致することを検証。
        for item in Self.allCases {
            let plainBase = plain.convert(reading: item.reading, context: .empty)
            let zenzaiSecure = zenzai.convert(reading: item.reading, context: .secure)
            let hybridSecure = hybrid.convert(reading: item.reading, context: .secure)
            #expect(zenzaiSecure == plainBase, "[\(item.id)] 実 Zenzai でも機密入力欄は Plain と一致すべき")
            #expect(hybridSecure == plainBase, "[\(item.id)] 実 Hybrid でも機密入力欄は Plain と一致すべき")
        }

        // 3. 各構成の正答率と定常時レイテンシ（キャッシュクリア後の実推論）を計測。
        let steadyStateRounds = 3
        let plainMetrics = Self.measureConfiguration(
            name: "Plain",
            converter: plain,
            cases: Self.allCases,
            useContext: false,
            rounds: steadyStateRounds,
            coldStartMilliseconds: nil,
            beforeEachCall: nil
        )
        let rerankerMetrics = Self.measureConfiguration(
            name: "Reranker",
            converter: reranker,
            cases: Self.allCases,
            useContext: true,
            rounds: steadyStateRounds,
            coldStartMilliseconds: nil,
            beforeEachCall: nil
        )
        let zenzaiMetrics = Self.measureConfiguration(
            name: "Zenzai",
            converter: zenzai,
            cases: Self.allCases,
            useContext: true,
            rounds: steadyStateRounds,
            coldStartMilliseconds: coldStartMilliseconds,
            beforeEachCall: { zenzai.purgeZenzaiMemoizationCache() }
        )
        let hybridMetrics = Self.measureConfiguration(
            name: "Hybrid",
            converter: hybrid,
            cases: Self.allCases,
            useContext: true,
            rounds: steadyStateRounds,
            coldStartMilliseconds: coldStartMilliseconds,
            beforeEachCall: { zenzai.purgeZenzaiMemoizationCache() }
        )

        let allMetrics = [plainMetrics, rerankerMetrics, zenzaiMetrics, hybridMetrics]
        for metrics in allMetrics {
            #expect(metrics.totalCount == Self.allCases.count)
            #expect(metrics.averageMilliseconds >= 0)
            #expect(metrics.p95Milliseconds >= 0)
        }
        #expect(rerankerMetrics.categoryAHits == Self.categoryACases.count)

        // 4. 固定ベンチマークケースのみの集計表をテストログへ出力（実ユーザー文脈は含まない）。
        let report = Self.formatReport(
            modelFileName: modelURL.lastPathComponent,
            isCPUOnly: ZenzaiBackendAvailability.isCPUOnly,
            metrics: allMetrics,
            cases: Self.allCases,
            plain: plain,
            reranker: reranker,
            zenzai: zenzai,
            hybrid: hybrid
        )
        print(report)
    }

    // MARK: - 計測ヘルパー

    private static func measureConfiguration(
        name: String,
        converter: any ContextAwareConverter,
        cases: [ZenzaiBenchmarkCase],
        useContext: Bool,
        rounds: Int,
        coldStartMilliseconds: Double?,
        beforeEachCall: (() -> Void)?
    ) -> ZenzaiConfigurationMetrics {
        var categoryAHits = 0
        var categoryATotal = 0
        var categoryBHits = 0
        var categoryBTotal = 0

        // 1位正答率の計測（メモ化キャッシュをクリアした実推論状態で評価）。
        for item in cases {
            beforeEachCall?()
            let context = useContext ? item.context : .empty
            let candidates = converter.convert(reading: item.reading, context: context)
            let isTopHit = (candidates.first?.text == item.expectedTopCandidate)
            switch item.category {
            case .lexicalContext:
                categoryATotal += 1
                if isTopHit { categoryAHits += 1 }
            case .semanticContext:
                categoryBTotal += 1
                if isTopHit { categoryBHits += 1 }
            }
        }

        // 定常時レイテンシ計測（各呼び出し前にキャッシュ破棄して実推論コストを測る）。
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(cases.count * rounds)

        for _ in 0..<max(1, rounds) {
            for item in cases {
                beforeEachCall?()
                let context = useContext ? item.context : .empty
                let start = CFAbsoluteTimeGetCurrent()
                _ = converter.convert(reading: item.reading, context: context)
                let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                latenciesMs.append(elapsedMs)
            }
        }

        let averageMs = latenciesMs.reduce(0.0, +) / Double(max(1, latenciesMs.count))
        let p95Ms = percentile95(of: latenciesMs)

        return ZenzaiConfigurationMetrics(
            name: name,
            categoryAHits: categoryAHits,
            categoryATotal: categoryATotal,
            categoryBHits: categoryBHits,
            categoryBTotal: categoryBTotal,
            coldStartMilliseconds: coldStartMilliseconds,
            averageMilliseconds: averageMs,
            p95Milliseconds: p95Ms
        )
    }

    private static func percentile95(of samples: [Double]) -> Double {
        guard !samples.isEmpty else {
            return 0.0
        }
        let sorted = samples.sorted()
        let rawIndex = Int(ceil(0.95 * Double(sorted.count))) - 1
        let clampedIndex = min(max(0, rawIndex), sorted.count - 1)
        return sorted[clampedIndex]
    }

    private static func formatReport(
        modelFileName: String,
        isCPUOnly: Bool,
        metrics: [ZenzaiConfigurationMetrics],
        cases: [ZenzaiBenchmarkCase],
        plain: AzooKeyConverter,
        reranker: ContextRerankingConverter,
        zenzai: AzooKeyConverter,
        hybrid: ContextRerankingConverter
    ) -> String {
        var lines: [String] = []
        let backendLabel = isCPUOnly ? "ZenzaiCPU (CPU-only)" : "Zenzai (Metal/GPU)"
        lines.append("=== Zenzai 4パターン比較ベンチマーク結果 ===")
        lines.append("Model: \(modelFileName) | Backend: \(backendLabel)")
        lines.append("| 構成 | A.既出語・タイトル | B.文脈連想 | 合計 Top-1 | 初回ロード(ms) | 定常平均(ms) | 定常p95(ms) |")
        lines.append("|---|---:|---:|---:|---:|---:|---:|")

        for item in metrics {
            let aRate = formatHitRate(hits: item.categoryAHits, total: item.categoryATotal)
            let bRate = formatHitRate(hits: item.categoryBHits, total: item.categoryBTotal)
            let totalRate = formatHitRate(hits: item.totalHits, total: item.totalCount)
            let coldText = item.coldStartMilliseconds.map { String(format: "%.1f", $0) } ?? "-"
            let avgText = String(format: "%.2f", item.averageMilliseconds)
            let p95Text = String(format: "%.2f", item.p95Milliseconds)
            lines.append("| \(item.name) | \(aRate) | \(bRate) | \(totalRate) | \(coldText) | \(avgText) | \(p95Text) |")
        }

        lines.append("")
        lines.append("ケース別 Top-1 内訳:")
        for item in cases {
            let pTop = plain.convert(reading: item.reading, context: .empty).first?.text ?? "-"
            let rTop = reranker.convert(reading: item.reading, context: item.context).first?.text ?? "-"
            zenzai.purgeZenzaiMemoizationCache()
            let zTop = zenzai.convert(reading: item.reading, context: item.context).first?.text ?? "-"
            zenzai.purgeZenzaiMemoizationCache()
            let hTop = hybrid.convert(reading: item.reading, context: item.context).first?.text ?? "-"
            lines.append("  [\(item.id)] 期待=\(item.expectedTopCandidate) | Plain=\(pTop) | Reranker=\(rTop) | Zenzai=\(zTop) | Hybrid=\(hTop)")
        }

        return lines.joined(separator: "\n")
    }

    private static func formatHitRate(hits: Int, total: Int) -> String {
        let pct = total > 0 ? (Double(hits) / Double(total)) * 100.0 : 0.0
        return String(format: "%d/%d (%.1f%%)", hits, total, pct)
    }
}
