import Foundation
import Testing
@testable import IMECore

/// 実変換器同士（現行 `AzooKeyConverter` や将来の Zenzai 変換器）で
/// 文脈リランキングの効果を共通比較するためのベンチマーク定義。
struct ContextRerankingBenchmarkCase: Sendable {
    let id: String
    let category: String
    let reading: String
    let context: InputContext
    let expectedTopCandidate: String
}

/// ベンチマーク1件の評価結果。
struct ContextRerankingBenchmarkResult: Sendable {
    let benchmarkCase: ContextRerankingBenchmarkCase
    let baselineTop: String?
    let baselineRankOfExpected: Int?
    let rerankedTop: String?
    let rerankedRankOfExpected: Int?
}

@Suite("AzooKeyConverter + ContextRerankingConverter 比較ベンチマークテスト")
struct ContextRerankingBenchmarkTests {
    /// 辞書ロードを共有する実変換器ベースライン。
    private static let baseConverter = AzooKeyConverter()
    /// リランカーを被せた検証対象変換器。
    private static let rerankingConverter = ContextRerankingConverter(base: baseConverter)

    /// 将来の Zenzai 検証時にもそのまま流用できる日本語文脈リランキング・ベンチマークケース一覧。
    static let standardCases: [ContextRerankingBenchmarkCase] = [
        ContextRerankingBenchmarkCase(
            id: "preceding-shoukai",
            category: "カーソル直前テキスト（業務・API照会）",
            reading: "しょうかい",
            context: InputContext(
                precedingText: "顧客情報の照会エンドポイントを実装した。次に"
            ),
            expectedTopCandidate: "照会"
        ),
        ContextRerankingBenchmarkCase(
            id: "window-title-shiyou",
            category: "ウィンドウタイトル（技術仕様）",
            reading: "しよう",
            context: InputContext(
                appName: "Google Chrome",
                bundleIdentifier: "com.google.Chrome",
                windowTitle: "API仕様書 - Google Chrome"
            ),
            expectedTopCandidate: "仕様"
        ),
        ContextRerankingBenchmarkCase(
            id: "preceding-kaitou",
            category: "カーソル直前テキスト（ファイル操作）",
            reading: "かいとう",
            context: InputContext(
                precedingText: "ZIPファイルの解凍に失敗したため、もう一度"
            ),
            expectedTopCandidate: "解凍"
        ),
        ContextRerankingBenchmarkCase(
            id: "preceding-ikou",
            category: "カーソル直前テキスト（システム移行）",
            reading: "いこう",
            context: InputContext(
                precedingText: "データベースの移行手順を確認する。今回の"
            ),
            expectedTopCandidate: "移行"
        ),
        ContextRerankingBenchmarkCase(
            id: "following-kikai",
            category: "カーソル直後テキスト（機器マニュアル）",
            reading: "きかい",
            context: InputContext(
                followingText: "の操作手順をまとめた機械マニュアルを参照する"
            ),
            expectedTopCandidate: "機械"
        ),
        ContextRerankingBenchmarkCase(
            id: "history-fallback-seisaku",
            category: "確定履歴フォールバック（コンテンツ制作）",
            reading: "せいさく",
            context: InputContext(
                precedingText: "動画制作のスケジュールを調整した。",
                isHistoryFallback: true
            ),
            expectedTopCandidate: "制作"
        ),
    ]

    private static func evaluate(
        cases: [ContextRerankingBenchmarkCase],
        baseline: any ContextAwareConverter,
        target: any ContextAwareConverter
    ) -> [ContextRerankingBenchmarkResult] {
        cases.map { item in
            let baselineCandidates = baseline.convert(reading: item.reading, context: .empty)
            let rerankedCandidates = target.convert(reading: item.reading, context: item.context)

            return ContextRerankingBenchmarkResult(
                benchmarkCase: item,
                baselineTop: baselineCandidates.first?.text,
                baselineRankOfExpected: baselineCandidates.firstIndex { $0.text == item.expectedTopCandidate },
                rerankedTop: rerankedCandidates.first?.text,
                rerankedRankOfExpected: rerankedCandidates.firstIndex { $0.text == item.expectedTopCandidate }
            )
        }
    }

    @Test("文脈なしでは2位以降にある同音異義語が文脈ありで1位へ改善される")
    func improvesTopOneCandidateAcrossBenchmarkCases() {
        let results = Self.evaluate(
            cases: Self.standardCases,
            baseline: Self.baseConverter,
            target: Self.rerankingConverter
        )

        for result in results {
            let item = result.benchmarkCase
            // ベースラインに期待候補が含まれ、かつ文脈なしでは 1 位でない（2 位以降にある）ことを確認。
            #expect(
                result.baselineRankOfExpected != nil,
                "[\(item.id)] ベース変換器の候補に「\(item.expectedTopCandidate)」が含まれるべき"
            )
            #expect(
                result.baselineTop != item.expectedTopCandidate,
                "[\(item.id)] 文脈なしでは「\(item.expectedTopCandidate)」が 1 位以外であるべき（実測: \(result.baselineTop ?? "nil")）"
            )
            // リランキング後は期待候補が 1 位へ昇格することを確認。
            #expect(
                result.rerankedTop == item.expectedTopCandidate,
                "[\(item.id)] 文脈ありでは「\(item.expectedTopCandidate)」が 1 位へ昇格すべき（実測: \(result.rerankedTop ?? "nil")、元順位: \(String(describing: result.baselineRankOfExpected))）"
            )
        }
    }

    @Test("実変換器でも機密コンテキスト時は文脈なしと完全に同一の候補順序を返す")
    func preservesExactBaselineOrderForSecureContextWithRealConverter() {
        for item in Self.standardCases {
            let baseline = Self.baseConverter.convert(reading: item.reading, context: .empty)
            let secureResult = Self.rerankingConverter.convert(reading: item.reading, context: .secure)
            #expect(secureResult == baseline, "[\(item.id)] 機密コンテキスト時は元順序を厳密維持すべき")
        }
    }

    @Test("リランキング単体の平均計算時間が 1ms 未満に収まる")
    func rerankingOverheadStaysWellUnderOneMillisecond() {
        // 実変換器の候補を事前生成し、リランキング処理単体のオーバーヘッドのみを計測する。
        let precomputed = Self.standardCases.map { item in
            (
                reading: item.reading,
                context: item.context,
                candidates: Self.baseConverter.convert(reading: item.reading, context: .empty)
            )
        }

        final class StaticConverter: ContextAwareConverter, @unchecked Sendable {
            let candidates: [ConversionCandidate]
            init(_ candidates: [ConversionCandidate]) { self.candidates = candidates }
            func convert(segments: [CompositionSegment], context: InputContext) -> [ConversionCandidate] {
                _ = segments
                _ = context
                return candidates
            }
        }

        let pairs = precomputed.map { entry in
            (
                reading: entry.reading,
                context: entry.context,
                reranker: ContextRerankingConverter(base: StaticConverter(entry.candidates))
            )
        }

        let iterations = 200
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            for pair in pairs {
                _ = pair.reranker.convert(reading: pair.reading, context: pair.context)
            }
        }
        let elapsedMilliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let totalCalls = Double(iterations * pairs.count)
        let averageMilliseconds = elapsedMilliseconds / totalCalls

        #expect(
            averageMilliseconds < 1.0,
            "1回あたりのリランキング平均処理時間が 1ms 未満であるべき（実測: \(averageMilliseconds) ms）"
        )
    }
}
