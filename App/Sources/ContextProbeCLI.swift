import AppKit
import Carbon
import Foundation
import IMECore
import KotoTypeStorage

/// 実機検証用の安全な文脈計測 CLI（`KotoType --probe-context` で起動）。
/// - ウィンドウタイトルおよびテキスト本文は1文字も扱わず・出力しない（`ContextCollectionMetrics` のみ使用）。
/// - 出力には `FileHandle.standardOutput` / `FileHandle.standardError` を使用する。
enum ContextProbeCLI {
    private struct Options {
        var showHelp = false
        var delaySeconds: TimeInterval = 0
        var watch = false
        var intervalSeconds: TimeInterval = 1.0
        var count: Int = 1
        var hasExplicitCount = false
        var timeoutMilliseconds: Double = ContextCollector.defaultBudgetSeconds * 1000.0
        var maxPrecedingLength: Int = ContextTextExtractor.defaultMaxPrecedingLength
        var withDummyHistory = false
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ContextCollectionMetrics?

        func set(_ metrics: ContextCollectionMetrics) {
            lock.lock()
            value = metrics
            lock.unlock()
        }

        func get() -> ContextCollectionMetrics? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    static func run(arguments: [String]) -> Int32 {
        let parsed: Options
        switch parseOptions(arguments) {
        case .success(let options):
            parsed = options
        case .failure(let error):
            writeStderr("エラー: \(error.message)\n")
            writeStderr(usageText())
            return 2
        }

        if parsed.showHelp {
            writeStdout(usageText())
            return 0
        }

        // NSWorkspace.shared.frontmostApplication が最新状態を反映するよう AppKit を初期化する。
        _ = NSApplication.shared

        let totalSamples = parsed.watch
            ? (parsed.hasExplicitCount ? parsed.count : 10)
            : parsed.count
        let budgetSeconds = max(0.010, parsed.timeoutMilliseconds / 1000.0)
        let dummyHistory: String? = parsed.withDummyHistory
            ? String(repeating: "あ", count: 30)
            : nil
        let settingsStore = SettingsStore(paths: .default)
        let initialSettings = settingsStore.currentSettings()

        writeStdout(
            "KotoType Context Probe（本文非出力モード）開始: "
                + "delay=\(formatDecimal(parsed.delaySeconds))s "
                + "watch=\(parsed.watch) "
                + "interval=\(formatDecimal(parsed.intervalSeconds))s "
                + "count=\(totalSamples == 0 ? "unlimited" : "\(totalSamples)") "
                + "timeoutMs=\(formatDecimal(parsed.timeoutMilliseconds)) "
                + "maxPreceding=\(parsed.maxPrecedingLength) "
                + "axSetting=\(initialSettings.accessibilityContextEnabled ? "on" : "off") "
                + "dummyHistory=\(parsed.withDummyHistory ? "30chars" : "off")\n"
        )

        if parsed.delaySeconds > 0 {
            writeStdout("\(formatDecimal(parsed.delaySeconds)) 秒後に計測を開始します。対象アプリ（Chrome / Gemini / パスワード欄）へフォーカスを移してください...\n")
            waitPumpingRunLoop(seconds: parsed.delaySeconds)
        }

        var sampleIndex = 0
        while totalSamples == 0 || sampleIndex < totalSamples {
            sampleIndex += 1

            // RunLoop を短く回して frontmostApplication を最新化する。
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))

            _ = settingsStore.reloadIfChanged()
            let currentSettings = settingsStore.currentSettings()
            let appSnapshot = FrontmostAppSnapshot.current()
            let isSecureEventInput = IsSecureEventInputEnabled()
            let metrics = collectMetricsSync(
                appSnapshot: appSnapshot,
                isSecureEventInput: isSecureEventInput,
                isAccessibilityContextEnabled: currentSettings.accessibilityContextEnabled,
                dummyHistory: dummyHistory,
                budgetSeconds: budgetSeconds,
                maxPrecedingLength: parsed.maxPrecedingLength
            )

            writeStdout(formatMetricsLine(index: sampleIndex, metrics: metrics) + "\n")

            if totalSamples == 0 || sampleIndex < totalSamples {
                waitPumpingRunLoop(seconds: parsed.intervalSeconds)
            }
        }

        return 0
    }

    // MARK: - 同期ラップ（CLI 専用・本文は破棄しメトリクスのみ受け取る）

    private static func collectMetricsSync(
        appSnapshot: FrontmostAppSnapshot,
        isSecureEventInput: Bool,
        isAccessibilityContextEnabled: Bool,
        dummyHistory: String?,
        budgetSeconds: TimeInterval,
        maxPrecedingLength: Int
    ) -> ContextCollectionMetrics {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()

        ContextCollector.shared.collectAsync(
            appSnapshot: appSnapshot,
            isSecureEventInput: isSecureEventInput,
            isAccessibilityContextEnabled: isAccessibilityContextEnabled,
            historyFallbackProvider: { dummyHistory },
            budgetSeconds: budgetSeconds,
            maxPrecedingLength: maxPrecedingLength
        ) { assemblyResult in
            // テキスト本文を持つ `assemblyResult.context` は一切参照せず、メトリクスのみ保持する。
            box.set(assemblyResult.metrics)
            semaphore.signal()
        }

        let waitResult = semaphore.wait(timeout: .now() + budgetSeconds + 0.5)
        if waitResult == .success, let metrics = box.get() {
            return metrics
        }

        return ContextCollectionMetrics(
            appName: appSnapshot.appName,
            bundleIdentifier: appSnapshot.bundleIdentifier,
            isAccessibilityTrusted: AXIsProcessTrusted(),
            isSecureField: isSecureEventInput,
            textFetchStatus: .timedOut,
            isWindowTitleAvailable: false,
            windowTitleLength: 0,
            precedingTextLength: 0,
            followingTextLength: 0,
            usedHistoryFallback: false,
            usedPartialRangeFetch: false,
            manualAccessibilityApplied: false,
            focusedRole: nil,
            focusedSubrole: nil,
            elapsedMilliseconds: budgetSeconds * 1000.0
        )
    }

    // MARK: - 引数パース

    private struct ParseError: Error {
        let message: String
    }

    private static func parseOptions(_ arguments: [String]) -> Result<Options, ParseError> {
        var options = Options()
        var index = 0

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--probe-context":
                index += 1
            case "-h", "--help":
                options.showHelp = true
                index += 1
            case "--watch":
                options.watch = true
                index += 1
            case "--with-dummy-history":
                options.withDummyHistory = true
                index += 1
            case "--delay":
                guard index + 1 < arguments.count, let value = Double(arguments[index + 1]), value >= 0 else {
                    return .failure(ParseError(message: "--delay には 0 以上の数値を指定してください。"))
                }
                options.delaySeconds = value
                index += 2
            case "--interval":
                guard index + 1 < arguments.count, let value = Double(arguments[index + 1]), value > 0 else {
                    return .failure(ParseError(message: "--interval には正の数値を指定してください。"))
                }
                options.intervalSeconds = value
                index += 2
            case "--count":
                guard index + 1 < arguments.count, let value = Int(arguments[index + 1]), value >= 0 else {
                    return .failure(ParseError(message: "--count には 0 以上の整数を指定してください（0 は無制限）。"))
                }
                options.count = value
                options.hasExplicitCount = true
                index += 2
            case "--timeout-ms":
                guard index + 1 < arguments.count, let value = Double(arguments[index + 1]), value >= 10 else {
                    return .failure(ParseError(message: "--timeout-ms には 10 以上の数値を指定してください。"))
                }
                options.timeoutMilliseconds = value
                index += 2
            case "--max-preceding":
                guard index + 1 < arguments.count, let value = Int(arguments[index + 1]), value >= 0 else {
                    return .failure(ParseError(message: "--max-preceding には 0 以上の整数を指定してください。"))
                }
                options.maxPrecedingLength = value
                index += 2
            default:
                return .failure(ParseError(message: "不明なオプションです: \(arg)"))
            }
        }

        return .success(options)
    }

    // MARK: - 出力フォーマット（本文0文字）

    private static func formatMetricsLine(index: Int, metrics: ContextCollectionMetrics) -> String {
        let appName = metrics.appName ?? "-"
        let bundleID = metrics.bundleIdentifier ?? "-"
        let succeeded = (metrics.textFetchStatus == .extracted)
        let role = metrics.focusedRole ?? "-"
        let subrole = metrics.focusedSubrole ?? "-"

        return "[\(index)] "
            + "app=\"\(sanitizeMeta(appName))\" "
            + "bundle=\"\(sanitizeMeta(bundleID))\" "
            + "axTrusted=\(metrics.isAccessibilityTrusted) "
            + "ok=\(succeeded) "
            + "status=\(metrics.textFetchStatus.rawValue) "
            + "titleOk=\(metrics.isWindowTitleAvailable) "
            + "titleLen=\(metrics.windowTitleLength) "
            + "precedingLen=\(metrics.precedingTextLength) "
            + "followingLen=\(metrics.followingTextLength) "
            + "fallback=\(metrics.usedHistoryFallback) "
            + "secure=\(metrics.isSecureField) "
            + "manualAX=\(metrics.manualAccessibilityApplied) "
            + "partialRange=\(metrics.usedPartialRangeFetch) "
            + "role=\(sanitizeMeta(role)) "
            + "subrole=\(sanitizeMeta(subrole)) "
            + "elapsedMs=\(formatDecimal(metrics.elapsedMilliseconds))"
    }

    private static func sanitizeMeta(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
    }

    private static func formatDecimal(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private static func waitPumpingRunLoop(seconds: TimeInterval) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while Date() < deadline {
            let step = min(0.05, max(0.005, deadline.timeIntervalSinceNow))
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: step))
        }
    }

    private static func usageText() -> String {
        """
        使い方: KotoType --probe-context [オプション]

        テキスト本文・ウィンドウタイトルを1文字も出力せず、文脈取得の成否・文字数・所要時間(ms)のみを計測します。

        オプション:
          --delay <秒>           初回計測までの待機秒数（デフォルト: 0）
          --watch                連続計測モードを有効化（デフォルト 10 回）
          --interval <秒>        連続計測の間隔秒数（デフォルト: 1.0）
          --count <回数>         計測回数（0 で Ctrl-C まで継続）
          --timeout-ms <ms>      文脈取得タイムアウト上限（デフォルト: 50）
          --max-preceding <文字数> カーソル直前テキストの取得上限文字数（デフォルト: \(ContextTextExtractor.defaultMaxPrecedingLength)）
          --with-dummy-history   30文字のダミー履歴を仮セットしてフォールバック動作を確認
          -h, --help             このヘルプを表示

        """
    }

    private static func writeStdout(_ text: String) {
        guard let data = text.data(using: .utf8) else {
            return
        }
        try? FileHandle.standardOutput.write(contentsOf: data)
    }

    private static func writeStderr(_ text: String) {
        guard let data = text.data(using: .utf8) else {
            return
        }
        try? FileHandle.standardError.write(contentsOf: data)
    }
}
